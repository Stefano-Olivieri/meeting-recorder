import SwiftUI

/// Prove da riga di comando, senza microfono né Teams.
enum SelfTest {
    /// Uso: --test-echo vicino.wav lontano.wav uscita.wav
    /// Simula una stanza (ritardo + riverbero) e misura quanto eco resta e quanto si conserva la voce.
    static func echo(near: URL, far: URL) throws {
        var near = try AudioFiles.read(near), far = try AudioFiles.read(far)
        EchoCanceller.verbose = true
        // lontano: suona tutto il tempo; vicino: parla solo nella seconda metà
        let half = far.count
        far += far
        near = [Float](repeating: 0, count: half) + near
        near += [Float](repeating: 0, count: max(0, far.count - near.count))
        near = Array(near.prefix(far.count))

        srand48(1)
        let delay = 1200, len = 2400
        var ir = [Float](repeating: 0, count: len)
        ir[0] = 0.5
        for i in 1..<len { ir[i] = Float(drand48() - 0.5) * 0.12 * exp(-Float(i) / 450) }
        var echo = [Float](repeating: 0, count: far.count)
        for i in 0..<len where ir[i] != 0 {
            for j in 0..<(far.count - i - delay) { echo[j + i + delay] += ir[i] * far[j] }
        }
        let mic = (0..<far.count).map { near[$0] + echo[$0] + Float(drand48() - 0.5) * 0.0006 }

        func db(_ x: ArraySlice<Float>) -> Float { 10 * log10(x.reduce(0) { $0 + $1 * $1 } / Float(x.count) + 1e-12) }
        print("ritardo stimato:", EchoCanceller.estimateDelay(mic: mic, reference: far) ?? -1, "atteso ~", delay)
        let t = Date()
        let out = EchoCanceller.process(mic: mic, reference: far)
        print(String(format: "tempo: %.2fs per %.0fs di audio", Date().timeIntervalSince(t), Double(mic.count) / 16000))
        let only = (half / 2)..<half
        print(String(format: "solo eco: prima %.1f dB, dopo %.1f dB", db(mic[only]), db(out[only])))
        let talk = half..<(far.count - 1024)
        let err = talk.map { out[$0] - near[$0] }
        print(String(format: "voce vicina %.1f dB, uscita %.1f dB, errore %.1f dB (eco era %.1f dB)",
                     db(near[talk]), db(out[talk]), db(err[...]), db(echo[talk])))
        let clean = EchoCanceller.process(mic: near, reference: far)
        print("senza eco (cuffie) lascia intatto il microfono:", clean == near)
        // Eco debole: casse basse, 26 dB in meno
        let faint = (0..<far.count).map { near[$0] + echo[$0] * 0.05 + Float(drand48() - 0.5) * 0.0006 }
        let f = EchoCanceller.process(mic: faint, reference: far)
        print(String(format: "eco debole: prima %.1f dB, dopo %.1f dB", db(faint[only]), db(f[only])))
    }

    @MainActor static func monitor(seconds: Double) async {
        let api = TeamsAPI(), monitor = CallMonitor(api: api)
        api.start()
        monitor.start()
        var last = ""
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
            let a = monitor.audio
            let now = "inCall=\(monitor.inCall) api=\(api.link) inMeeting=\(api.isInMeeting.map(String.init) ?? "?") "
                + "muted=\(api.isMuted.map(String.init) ?? "?") processi=\(a.processes.count) mic=\(a.isCapturing) audio=\(a.isPlaying)"
            if now != last { print(String(format: "%5.1fs", Date().timeIntervalSince(start)), now); fflush(stdout); last = now }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor static func snapshot(to dir: URL) async throws {
        _ = NSApplication.shared
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let model = AppModel(store: MeetingStore(root: tmp))
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 10, minute: 30))!
        for (i, title) in ["Retrospettiva", "Call con il fornitore", "Allineamento progetto"].enumerated() {
            let m = try model.store.create(date: day.addingTimeInterval(Double(i) * 86_400))
            model.store.update(m.id) {
                $0.title = title
                $0.duration = 1845 + Double(i) * 300
                $0.state = .done
                $0.names = ["p1": "Giulia"]
                $0.utterances = [
                    .init(speaker: "p1", start: 4, end: 14, text: "Buongiorno a tutti, iniziamo con l'aggiornamento. La prima fase è completata e il cliente è soddisfatto."),
                    .init(speaker: "p2", start: 15, end: 22, text: "Secondo me la consegna va spostata a metà gennaio, perché a Natale il cliente è chiuso."),
                    .init(speaker: "io", start: 23, end: 32, text: "Io posso occuparmi della documentazione entro venerdì, però mi serve una mano per la parte tecnica."),
                    .init(speaker: "p1", start: 33, end: 39, text: "Va bene, allora confermiamo il 15 gennaio. Grazie a tutti."),
                ]
            }
        }
        func save(_ w: NSWindow, _ name: String) async throws {
            w.title = "Meeting Recorder"
            w.appearance = NSAppearance(named: .aqua)
            w.setFrameOrigin(NSPoint(x: -5000, y: -5000))
            w.orderFrontRegardless()
            try await Task.sleep(for: .seconds(2))
            let frame = w.contentView!.superview!
            print(name, w.frame.size)
            let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
            w.orderOut(nil)
        }
        func window(_ selection: UUID?) -> NSWindow {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = MainView.host(model, selection: selection)
            w.setContentSize(NSSize(width: 960, height: 600))
            return w
        }
        let popup = NSWindow(contentViewController: NSHostingController(
            rootView: PopupView().environmentObject(model).environmentObject(model.api)))
        try await save(popup, "popup.png")
        try await save(window(nil), "vuota.png")
        try await save(window(model.store.meetings.first?.id), "finestra.png")
    }
}
