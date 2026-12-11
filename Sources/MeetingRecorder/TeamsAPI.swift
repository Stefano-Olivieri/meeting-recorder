import Foundation

/// Client dell'API locale di Teams (Impostazioni > Privacy > API app di terze parti).
/// È l'unica fonte dello stato del muto: finché non risponde, `isMuted` è nil
/// e il microfono NON viene registrato.
@MainActor
final class TeamsAPI: ObservableObject {
    enum Link: Equatable { case unavailable, waitingForPairing, linked }

    @Published private(set) var link: Link = .unavailable
    @Published private(set) var isMuted: Bool?
    @Published private(set) var isInMeeting: Bool?

    private let tokenKey = "teamsAPIToken"
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private var askedToPair = false

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.session()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func session() async {
        var c = URLComponents(string: "ws://127.0.0.1:8124")!
        c.queryItems = [
            .init(name: "protocol-version", value: "2.0.0"),
            .init(name: "manufacturer", value: "MeetingRecorder"),
            .init(name: "device", value: "Mac"),
            .init(name: "app", value: "MeetingRecorder"),
            .init(name: "app-version", value: "1.0"),
        ]
        if let token = UserDefaults.standard.string(forKey: tokenKey) {
            c.queryItems?.append(.init(name: "token", value: token))
        }
        let task = URLSession.shared.webSocketTask(with: c.url!)
        socket = task
        task.resume()
        do {
            while true {
                let text: String
                switch try await task.receive() {
                case .string(let s): text = s
                case .data(let d): text = String(decoding: d, as: UTF8.self)
                @unknown default: continue
                }
                handle(text)
            }
        } catch {
            task.cancel()
            socket = nil
            link = .unavailable
            isMuted = nil
            isInMeeting = nil
            askedToPair = false
        }
    }

    func handle(_ text: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        if let token = json["tokenRefresh"] as? String {
            UserDefaults.standard.set(token, forKey: tokenKey)
        }
        guard let update = json["meetingUpdate"] as? [String: Any] else { return }
        if let state = update["meetingState"] as? [String: Any] {
            link = .linked
            let inMeeting = state["isInMeeting"] as? Bool
            isInMeeting = inMeeting
            isMuted = inMeeting == false ? nil : state["isMuted"] as? Bool
        }
        if let perms = update["meetingPermissions"] as? [String: Any], perms["canPair"] as? Bool == true {
            if link != .linked { link = .waitingForPairing }
            if !askedToPair {
                askedToPair = true
                // Teams mostra all'utente la richiesta "Consenti / Blocca".
                socket?.send(.string(#"{"requestId":1,"apiVersion":"2.0.0","action":"pair"}"#)) { _ in }
            }
        }
    }
}
