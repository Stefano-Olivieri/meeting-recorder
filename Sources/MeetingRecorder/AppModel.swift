import AVFoundation
import Combine
import CoreAudio

@MainActor
final class AppModel: ObservableObject {
    enum MicState { case recording, mutedInTeams, mutedOnMac, unknown }

    let store: MeetingStore
    let api = TeamsAPI()
    let monitor: CallMonitor

    @Published private(set) var recordingID: UUID?
    @Published private(set) var startedAt: Date?
    @Published private(set) var micState: MicState = .unknown
    @Published private(set) var askToRecord = false
    @Published private(set) var progress: [UUID: (String, Double?)] = [:]
    @Published var alert: String?

    private var recorder: Recorder?
    private var jobs: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []

    init(store: MeetingStore? = nil) {
        self.store = store ?? MeetingStore()
        monitor = CallMonitor(api: api)
        monitor.$inCall.removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] inCall in
            MainActor.assumeIsolated { self?.callChanged(inCall) }
        }.store(in: &bag)
        // @Published avvisa prima di cambiare: rileggo i valori al giro successivo.
        Publishers.Merge(api.$isMuted.map { _ in () }, monitor.$audio.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.sync() } }
            .store(in: &bag)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }.store(in: &bag)
    }

    func start() {
        // L'API locale di Teams è stata ritirata da Microsoft il 30/6/2026: non la avvio più.
        monitor.start()
    }

    private func callChanged(_ inCall: Bool) {
        if inCall {
            if recordingID == nil { askToRecord = true }
        } else {
            askToRecord = false
            if recordingID != nil { stopRecording() }
        }
    }

    func ignoreCall() { askToRecord = false }

    func startRecording() async {
        askToRecord = false
        guard recordingID == nil else { return }
        if !(await AVCaptureDevice.requestAccess(for: .audio)) {
            alert = "Il microfono non è autorizzato: registro solo gli altri. "
                + "Puoi cambiarlo in Impostazioni di Sistema > Privacy e sicurezza > Microfono."
        }
        guard recordingID == nil else { return }
        do {
            let m = try store.create()
            guard let folder = store.folder(m.id) else { return }
            recorder = try Recorder(folder: folder)
            recordingID = m.id
            startedAt = Date()
            sync()
        } catch {
            alert = "Registrazione non avviata: \(error.localizedDescription)"
        }
    }

    /// Allinea la registrazione allo stato di Teams. Nel dubbio il microfono resta chiuso.
    private func sync() {
        guard let recorder, let id = recordingID else { return }
        let audio = monitor.audio
        let device = audio.inputDevice ?? AudioSystem.defaultInputDevice
        let state: MicState
        if let device, AudioSystem.isInputMuted(device) {
            state = .mutedOnMac
        } else {
            switch api.isMuted {
            case true?: state = .mutedInTeams
            case false?: state = .recording
            case nil: state = .unknown
            }
        }
        if state != micState { micState = state }
        if state == .unknown, store.meeting(id)?.micUnverified != true { store.update(id) { $0.micUnverified = true } }
        do { try recorder.sync(audio: audio, micAllowed: state == .recording) } catch {
            if alert == nil { alert = error.localizedDescription }
        }
    }

    func stopRecording() {
        guard let recorder, let id = recordingID else { return }
        recorder.stop()
        let silent = recorder.othersPeak == 0
        self.recorder = nil
        recordingID = nil
        let length = Date().timeIntervalSince(startedAt ?? Date())
        startedAt = nil
        store.update(id) { $0.duration = length }
        if silent {
            alert = "Non ho ricevuto audio da Teams. Controlla Impostazioni di Sistema > Privacy e sicurezza > "
                + "Registrazione schermo e audio di sistema, e attiva Meeting Recorder."
        }
        transcribe(id)
    }

    /// Una trascrizione alla volta, in ordine.
    func transcribe(_ id: UUID) {
        guard let folder = store.folder(id) else { return }
        store.update(id) { $0.state = .processing; $0.error = nil }
        progress[id] = ("In attesa…", nil)
        let previous = jobs
        jobs = Task {
            await previous?.value
            do {
                let out = try await Transcriber.shared.process(folder: folder) { text, value in
                    Task { @MainActor [weak self] in
                        if self?.progress[id] != nil { self?.progress[id] = (text, value) }
                    }
                }
                store.update(id) {
                    $0.utterances = out.utterances
                    $0.language = out.language
                    $0.duration = out.duration
                    $0.state = .done
                }
                // Le tracce grezze servono solo a riprovare: ora c'è l'audio compresso.
                for f in ["io.caf", "altri.caf"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) }
            } catch {
                store.update(id) { $0.state = .failed; $0.error = error.localizedDescription }
            }
            progress[id] = nil
        }
    }

    func splitVoices(_ id: UUID, people: Int?) {
        guard let folder = store.folder(id), progress[id] == nil else { return }
        progress[id] = ("Distinguo le voci…", nil)
        let previous = jobs
        jobs = Task {
            await previous?.value
            do {
                let u = try await Transcriber.shared.splitVoices(folder: folder, people: people)
                // Le persone cambiano numero: i nomi assegnati prima non valgono più.
                store.update(id) { $0.utterances = u; $0.people = people; $0.names = $0.names.filter { $0.key == "io" } }
            } catch { alert = "Divisione delle voci non riuscita: \(error.localizedDescription)" }
            progress[id] = nil
        }
    }
}
