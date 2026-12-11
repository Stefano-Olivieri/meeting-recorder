import Foundation

struct Utterance: Codable, Identifiable, Equatable {
    var id = UUID()
    var speaker: String  // "io", "p1", "p2", …
    var start: Double
    var end: Double
    var text: String
}

struct Meeting: Codable, Identifiable, Equatable {
    enum State: String, Codable { case recording, processing, done, failed }

    var id = UUID()
    var title: String
    var date: Date
    var duration: Double = 0
    var language: String?
    var state: State = .recording
    var error: String?
    /// Vero se in qualche momento non era possibile sapere se il microfono fosse spento.
    var micUnverified: Bool?
    /// Numero di persone indicato a mano; nil = automatico.
    var people: Int?
    var names: [String: String] = [:]
    var utterances: [Utterance] = []

    func name(_ speaker: String) -> String {
        if let n = names[speaker], !n.isEmpty { return n }
        return speaker == "io" ? "Io" : "Persona \(speaker.dropFirst())"
    }

    var speakers: [String] {
        Set(utterances.map(\.speaker)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
            : String(format: "%02d:%02d", t / 60, t % 60)
    }

    var markdown: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMMM yyyy, HH:mm"
        var out = "# \(title)\n\n\(f.string(from: date)) · durata \(Self.clock(duration))\n"
        for u in utterances { out += "\n**\(name(u.speaker))** [\(Self.clock(u.start))]\n\(u.text)\n" }
        return out
    }
}

/// Ogni call è una cartella in ~/MeetingRecorder con `call.json`, `trascrizione.md` e `audio.m4a`.
@MainActor
final class MeetingStore: ObservableObject {
    @Published private(set) var meetings: [Meeting] = []
    private var folders: [UUID: URL] = [:]
    let root: URL

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MeetingRecorder")) {
        self.root = root
        load()
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for d in dirs {
            guard let data = try? Data(contentsOf: d.appendingPathComponent("call.json")),
                var m = try? Self.decoder.decode(Meeting.self, from: data)
            else { continue }
            // L'app si è chiusa a metà: la registrazione su disco è ancora buona.
            if m.state == .recording || m.state == .processing {
                m.state = .failed
                m.error = "Trascrizione interrotta. Premi Riprova."
            }
            folders[m.id] = d
            meetings.append(m)
        }
        meetings.sort { $0.date > $1.date }
    }

    func folder(_ id: UUID) -> URL? { folders[id] }
    func meeting(_ id: UUID?) -> Meeting? { meetings.first { $0.id == id } }

    func create(date: Date = Date()) throws -> Meeting {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        f.dateFormat = "d MMM, HH:mm"
        let m = Meeting(title: "Call Teams \(f.string(from: date))", date: date)
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = root.appendingPathComponent(f.string(from: date))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folders[m.id] = dir
        meetings.insert(m, at: 0)
        try save(m)
        return m
    }

    func update(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&meetings[i])
        try? save(meetings[i])
    }

    private func save(_ m: Meeting) throws {
        guard let dir = folders[m.id] else { return }
        try Self.encoder.encode(m).write(to: dir.appendingPathComponent("call.json"), options: .atomic)
        if m.state == .done {
            try Data(m.markdown.utf8).write(to: dir.appendingPathComponent("trascrizione.md"), options: .atomic)
        }
    }

    /// Sposta la call nel Cestino (recuperabile).
    func trash(_ id: UUID) {
        guard let dir = folders[id] else { return }
        do {
            try FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            folders[id] = nil
            meetings.removeAll { $0.id == id }
        } catch {
            update(id) { $0.error = "Impossibile spostare nel Cestino: \(error.localizedDescription)" }
        }
    }
}
