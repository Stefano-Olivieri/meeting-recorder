import AppKit

func command(_ args: [String]) async throws {
    let url = URL(fileURLWithPath: args[2])
    switch args[1] {
    case "--test-echo":
        try SelfTest.echo(near: url, far: URL(fileURLWithPath: args[3]))
    case "--transcribe":  // cartella con io.caf e altri.caf (mono, 16 kHz)
        let out = try await Transcriber.shared.process(folder: url) { s, p in
            FileHandle.standardError.write(Data("\(s) \(p.map { "\(Int($0 * 100))%" } ?? "")\n".utf8))
        }
        var m = Meeting(title: "Prova", date: Date())
        m.utterances = out.utterances
        m.duration = out.duration
        print("lingua:", out.language)
        print(m.markdown)
    case "--voices":  // cartella già trascritta, numero di persone
        for u in try await Transcriber.shared.splitVoices(folder: url, people: args.count > 3 ? Int(args[3]) : nil) {
            print(u.speaker, Meeting.clock(u.start), u.text.prefix(60))
        }
    case "--test-record":  // cartella: registra 5 s come in una call e scrive il risultato in risultato.txt
        let r = try Recorder(folder: url)
        try r.sync(audio: TeamsAudio.current(), micAllowed: true)
        try await Task.sleep(for: .seconds(5))
        r.stop()
        let mic = try AudioFiles.read(url.appendingPathComponent("io.caf"))
        let rms = mic.isEmpty ? 0 : sqrt(mic.reduce(0) { $0 + $1 * $1 } / Float(mic.count))
        try Data(String(format: "microfono: %.1f s, livello medio %.5f, massimo %.3f\n",
                        Double(mic.count) / 16_000, rms, mic.map(abs).max() ?? 0).utf8)
            .write(to: url.appendingPathComponent("risultato.txt"))
    case "--monitor":  // secondi: stampa cosa vede l'app di Teams
        await SelfTest.monitor(seconds: Double(args[2]) ?? 10)
    case "--snapshot":  // cartella in cui salvare le immagini dell'interfaccia con dati finti
        try await SelfTest.snapshot(to: url)
    default:
        print("Comando sconosciuto")
    }
}

let args = CommandLine.arguments
if args.count >= 3, args[1].hasPrefix("--") {
    Task.detached {
        do { try await command(args); exit(0) } catch { print("Errore:", error.localizedDescription); exit(1) }
    }
    RunLoop.main.run()
}

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { NSApplication.shared.run() }
}
