import Combine
import Foundation

/// Capisce quando inizia e quando finisce una call su Teams.
@MainActor
final class CallMonitor: ObservableObject {
    @Published private(set) var inCall = false
    @Published private(set) var audio = TeamsAudio()

    let api: TeamsAPI
    private var timer: Timer?
    private var activeSince: Date?
    private var idleSince: Date?

    init(api: TeamsAPI) { self.api = api }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(now: Date()) }
        }
    }

    private func tick(now: Date) {
        let a = TeamsAudio.current()
        if a != audio { audio = a }
        update(active: a.isCapturing || api.isInMeeting == true,
               stillOpen: a.isPlaying, now: now)
    }

    /// Attiva dopo 2 s di microfono in uso; chiusa dopo 6 s senza né microfono né audio.
    func update(active: Bool, stillOpen: Bool, now: Date) {
        if active || (inCall && stillOpen && api.isInMeeting != false) {
            idleSince = nil
            if activeSince == nil { activeSince = now }
            if !inCall, now.timeIntervalSince(activeSince!) >= 2 { inCall = true }
        } else {
            activeSince = nil
            if idleSince == nil { idleSince = now }
            if inCall, now.timeIntervalSince(idleSince!) >= 6 { inCall = false }
        }
    }
}
