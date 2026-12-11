import AVFoundation
import SwiftUI

struct PopupView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var api: TeamsAPI

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Call su Teams in corso", systemImage: "waveform").font(.headline)
            Text("Vuoi registrarla e trascriverla?").foregroundStyle(.secondary)
            if api.link != .linked {
                Text("Teams non è ancora collegato: verranno registrati solo gli altri.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Ignora") { model.ignoreCall() }
                Button("Registra") { Task { await model.startRecording() } }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
        }
        .padding(18)
        .frame(width: 320)
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: MeetingStore
    @StateObject private var ui: UI

    init(selection: UUID? = nil) {
        _ui = StateObject(wrappedValue: { let u = UI(); u.selection = selection; return u }())
    }

    // Niente @State: nell'SDK 27 è una macro disponibile solo con Xcode completo.
    final class UI: ObservableObject {
        @Published var selection: UUID?
        @Published var query = ""
    }
    private var query: String { ui.query }

    /// Vista pronta per una finestra AppKit, con barra degli strumenti e senza imporre la propria altezza.
    static func host(_ model: AppModel, selection: UUID? = nil) -> NSView {
        let v = NSHostingView(rootView: MainView(selection: selection)
            .environmentObject(model).environmentObject(model.store).environmentObject(model.api))
        v.sizingOptions = []
        v.sceneBridgingOptions = .all
        return v
    }

    private var results: [Meeting] {
        guard !query.isEmpty else { return store.meetings }
        return store.meetings.filter { m in
            m.title.localizedStandardContains(query)
                || m.utterances.contains { $0.text.localizedStandardContains(query) || m.name($0.speaker).localizedStandardContains(query) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(results, selection: $ui.selection) { m in
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.title).lineLimit(1)
                    Text(subtitle(m)).font(.caption).foregroundStyle(m.state == .failed ? .red : .secondary)
                }.padding(.vertical, 3)
            }
            .searchable(text: $ui.query, placement: .sidebar, prompt: "Cerca nelle call")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            .overlay {
                if !query.isEmpty, results.isEmpty { Text("Nessun risultato").foregroundStyle(.secondary) }
            }
        } detail: {
            VStack(spacing: 0) {
                TeamsLinkBanner()
                if let m = store.meeting(ui.selection) {
                    MeetingView(meeting: m).id(m.id)
                } else {
                    ContentUnavailableView(
                        store.meetings.isEmpty ? "Nessuna call registrata" : "Scegli una call",
                        systemImage: "waveform",
                        description: Text("Quando inizi una call su Teams ti chiederò se registrarla."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .toolbar {
            if model.recordingID != nil {
                Button("Ferma", systemImage: "stop.circle.fill") { model.stopRecording() }.tint(.red)
            } else {
                Button("Registra", systemImage: "record.circle") { Task { await model.startRecording() } }
            }
        }
    }

    private func subtitle(_ m: Meeting) -> String {
        switch m.state {
        case .recording: "In registrazione…"
        case .processing: model.progress[m.id]?.0 ?? "Trascrizione…"
        case .failed: "Da riprovare"
        case .done: "\(m.date.formatted(date: .abbreviated, time: .shortened)) · \(Meeting.clock(m.duration))"
        }
    }
}

/// Spiega come collegare Teams finché non è collegato.
struct TeamsLinkBanner: View {
    @EnvironmentObject var api: TeamsAPI
    @AppStorage("teamsAPIToken") private var token = ""

    var body: some View {
        if api.link != .linked, token.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mic.slash").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Collega Teams per registrare anche la tua voce").bold()
                    Text(api.link == .waitingForPairing
                        ? "Teams sta chiedendo di autorizzare MeetingRecorder: premi Consenti."
                        : "In Teams apri Impostazioni > Privacy > API app di terze parti, e abilita l'API. "
                            + "Alla prima call Teams ti chiederà di consentire MeetingRecorder. "
                            + "Serve a sapere quando sei in muto: fino ad allora il tuo microfono non viene registrato.")
                        .font(.callout).foregroundStyle(.secondary)
                        // Larghezza minima: misurato a larghezza zero, il testo chiederebbe migliaia di punti in altezza.
                        .frame(minWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding(12)
        }
    }
}

struct MeetingView: View {
    let meeting: Meeting
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: MeetingStore
    @StateObject private var player = Player()
    @StateObject private var ui = UI()

    final class UI: ObservableObject {
        @Published var title = ""
        @Published var renaming: String?
        @Published var newName = ""
    }

    private static let palette: [Color] = [.orange, .green, .purple, .pink, .teal, .brown, .indigo, .mint]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding([.horizontal, .top], 18).padding(.bottom, 10)
            Divider()
            content
        }
        .onAppear {
            ui.title = meeting.title
            loadAudio()
        }
        .onChange(of: meeting.state) { loadAudio() }
        .onDisappear { saveTitle(); player.stop() }
        .alert("Come si chiama?", isPresented: Binding(get: { ui.renaming != nil }, set: { if !$0 { ui.renaming = nil } })) {
            TextField("Nome", text: $ui.newName)
            Button("Salva") {
                if let s = ui.renaming { store.update(meeting.id) { $0.names[s] = ui.newName.trimmingCharacters(in: .whitespaces) } }
            }
            Button("Annulla", role: .cancel) {}
        }
    }

    private func loadAudio() {
        if meeting.state == .done, let f = store.folder(meeting.id) { player.load(f.appendingPathComponent("audio.m4a")) }
    }

    private func saveTitle() {
        let t = ui.title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, t != meeting.title { store.update(meeting.id) { $0.title = t } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Titolo", text: $ui.title).textFieldStyle(.plain).font(.title2.bold()).onSubmit(saveTitle)
                Menu {
                    Button("Copia trascrizione") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(meeting.markdown, forType: .string)
                    }.disabled(meeting.state != .done)
                    Button("Mostra nel Finder") { if let f = store.folder(meeting.id) { NSWorkspace.shared.open(f) } }
                    Divider()
                    Button("Sposta nel Cestino", role: .destructive) { player.stop(); store.trash(meeting.id) }
                        .disabled(meeting.state == .recording || model.progress[meeting.id] != nil)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Azioni")
            }
            if meeting.state == .done {
                HStack(spacing: 12) {
                    Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(player.playing ? "Pausa" : "Riproduci")
                    Slider(value: Binding(get: { player.time }, set: { player.seek($0) }), in: 0...max(player.length, 1))
                        .accessibilityLabel("Posizione")
                    Text("\(Meeting.clock(player.time)) / \(Meeting.clock(player.length))").monospacedDigit().font(.caption)
                    Picker("Persone", selection: Binding(
                        get: { meeting.people ?? 0 },
                        set: { model.splitVoices(meeting.id, people: $0 == 0 ? nil : $0) })
                    ) {
                        Text("Automatico").tag(0)
                        ForEach(1...10, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .fixedSize().disabled(model.progress[meeting.id] != nil)
                    .help("Quante persone parlano oltre a te")
                }
                if meeting.micUnverified == true {
                    Label("In alcuni momenti Teams non era collegato: lì la tua voce non è stata registrata.", systemImage: "mic.slash")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch meeting.state {
        case .recording:
            VStack(spacing: 12) {
                Image(systemName: "record.circle.fill").font(.largeTitle).foregroundStyle(.red)
                if let start = model.startedAt { Text(start, style: .timer).font(.title3).monospacedDigit() }
                Text(model.micState.label).foregroundStyle(.secondary)
                Button("Ferma registrazione") { model.stopRecording() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .processing:
            VStack(spacing: 12) {
                let p = model.progress[meeting.id]
                if let v = p?.1 { ProgressView(value: v).frame(width: 240) } else { ProgressView() }
                Text(p?.0 ?? "Trascrizione…").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            VStack(spacing: 12) {
                Text("Trascrizione non riuscita").font(.headline)
                Text(meeting.error ?? "").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Riprova") { model.transcribe(meeting.id) }
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            if meeting.utterances.isEmpty {
                ContentUnavailableView("Nessuno ha parlato", systemImage: "waveform.slash")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(meeting.utterances) { row($0) }
                    }.padding(18)
                }
            }
        }
    }

    private func color(_ s: String) -> Color {
        s == "io" ? .blue : Self.palette[((Int(s.dropFirst()) ?? 1) - 1) % Self.palette.count]
    }

    private func row(_ u: Utterance) -> some View {
        let active = player.playing && player.time >= u.start && player.time < u.end
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(meeting.name(u.speaker)) { ui.newName = meeting.names[u.speaker] ?? ""; ui.renaming = u.speaker }
                    .buttonStyle(.plain).bold().foregroundStyle(color(u.speaker)).help("Clicca per rinominare")
                Button(Meeting.clock(u.start)) { player.seek(u.start); player.play() }
                    .buttonStyle(.plain).font(.caption).monospacedDigit().foregroundStyle(.secondary).help("Ascolta da qui")
            }
            Text(u.text).textSelection(.enabled).lineSpacing(3)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(active ? color(u.speaker).opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

@MainActor
final class Player: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var time = 0.0
    @Published private(set) var length = 0.0
    private var audio: AVAudioPlayer?
    private var timer: Timer?

    func load(_ url: URL) {
        guard audio == nil, let a = try? AVAudioPlayer(contentsOf: url) else { return }
        audio = a
        length = a.duration
    }
    func toggle() { playing ? pause() : play() }
    func play() {
        guard audio?.play() == true else { return }
        playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let a = self.audio else { return }
                self.time = a.currentTime
                if !a.isPlaying { self.pause() }
            }
        }
    }
    func pause() { audio?.pause(); playing = false; timer?.invalidate() }
    func seek(_ t: Double) { audio?.currentTime = t; time = t }
    func stop() { pause(); audio = nil }
}
