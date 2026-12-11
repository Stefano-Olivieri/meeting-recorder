import FluidAudio
import Foundation
import WhisperKit

/// Trascrizione e distinzione delle voci, tutto in locale.
actor Transcriber {
    struct Output: Sendable {
        var utterances: [Utterance]
        var language: String
        var duration: Double
    }
    typealias Progress = @Sendable (String, Double?) -> Void

    static let shared = Transcriber()
    private static let whisperModel = "openai_whisper-large-v3-v20240930_626MB"
    private static let rate = 16_000

    private static let models: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MeetingRecorder/Models")
    }()

    private struct Word: Codable { var text: String; var start: Double; var end: Double; var sentenceEnd: Bool }

    /// `folder` contiene io.caf e altri.caf; alla fine contiene anche audio.m4a.
    func process(folder: URL, progress: @escaping Progress) async throws -> Output {
        progress("Preparo l'audio…", nil)
        let others = try AudioFiles.read(folder.appendingPathComponent("altri.caf"))
        let rawMic = try AudioFiles.read(folder.appendingPathComponent("io.caf"))
        guard !others.isEmpty || !rawMic.isEmpty else { throw RecorderError("La registrazione è vuota.") }
        let mic = EchoCanceller.process(mic: rawMic, reference: others)
        try AudioFiles.writeAAC(AudioFiles.mix(mic, others), to: folder.appendingPathComponent("audio.m4a"))

        progress("Carico i modelli (la prima volta li scarico)…", nil)
        let vad = try await VadManager(modelDirectory: Self.models)
        let micChunks = Self.chunks(try await Self.speech(vad, mic), total: mic.count)
        let otherChunks = Self.chunks(try await Self.speech(vad, others), total: others.count)
        let duration = Double(max(mic.count, others.count)) / Double(Self.rate)
        guard !micChunks.isEmpty || !otherChunks.isEmpty else {
            return Output(utterances: [], language: "it", duration: duration)
        }

        let whisper = try await loadWhisper(progress)
        progress("Riconosco la lingua…", nil)
        let language = await Self.language(
            whisper, micChunks.map { Self.cut(mic, $0) } + otherChunks.map { Self.cut(others, $0) })

        let total = Double(micChunks.count + otherChunks.count)
        var done = 0.0
        func words(_ audio: [Float], _ ranges: [Range<Int>]) async throws -> [Word] {
            var out: [Word] = []
            for r in ranges {
                try Task.checkCancellation()
                out += try await Self.transcribe(whisper, Self.cut(audio, r), Double(r.lowerBound) / Double(Self.rate), language)
                done += 1
                progress("Trascrivo…", done / total)
            }
            return out
        }
        let myWords = try await words(mic, micChunks)
        let otherWords = try await words(others, otherChunks)
        await whisper.unloadModels()

        let mine = Self.group(myWords, speakers: myWords.map { _ in "io" })
            .filter { !Self.wasCancelled($0, raw: rawMic, clean: mic) }
        // Conservo quel che serve per ridividere le voci senza ritrascrivere.
        try AudioFiles.writeAAC(others, to: folder.appendingPathComponent("altri.m4a"))
        try JSONEncoder().encode(Saved(mine: mine, words: otherWords))
            .write(to: folder.appendingPathComponent("parole.json"), options: .atomic)

        progress("Distinguo le voci…", nil)
        let utterances = await Self.merge(mine, otherWords, audio: others, people: nil)
        return Output(utterances: utterances, language: language, duration: duration)
    }

    private struct Saved: Codable { var mine: [Utterance]; var words: [Word] }

    /// Rifà solo la divisione delle voci; `people` nil = numero automatico.
    func splitVoices(folder: URL, people: Int?) async throws -> [Utterance] {
        let saved = try JSONDecoder().decode(
            Saved.self, from: Data(contentsOf: folder.appendingPathComponent("parole.json")))
        let audio = try AudioFiles.read(folder.appendingPathComponent("altri.m4a"))
        return await Self.merge(saved.mine, saved.words, audio: audio, people: people)
    }

    private static func merge(_ mine: [Utterance], _ words: [Word], audio: [Float], people: Int?) async -> [Utterance] {
        var turns: [TimedSpeakerSegment] = []
        if !words.isEmpty, people != 1 {
            // Se fallisce, meglio una trascrizione con una sola "Persona 1" che nessuna trascrizione.
            do { turns = try await diarize(audio, people: people) } catch {
                NSLog("Distinzione delle voci non riuscita: \(error)")
            }
        }
        let theirs = group(words, speakers: assign(words, turns))
        return (mine.filter { !isEcho($0, of: theirs) } + theirs).sorted { $0.start < $1.start }
    }

    private func loadWhisper(_ progress: @escaping Progress) async throws -> WhisperKit {
        let folder = try await WhisperKit.download(variant: Self.whisperModel, downloadBase: Self.models) {
            progress("Scarico il modello di trascrizione…", $0.fractionCompleted)
        }
        progress("Carico il modello (la prima volta può volerci qualche minuto)…", nil)
        return try await WhisperKit(WhisperKitConfig(
            downloadBase: Self.models, modelFolder: folder.path, tokenizerFolder: Self.models,
            verbose: false, logLevel: .error, load: true, download: false))
    }

    static func diarizerConfig(people: Int?) -> OfflineDiarizerConfig {
        var c = OfflineDiarizerConfig()
        c.clustering.numSpeakers = people
        return c
    }

    /// Chi parla e quando.
    static func diarize(_ audio: [Float], people: Int?) async throws -> [TimedSpeakerSegment] {
        let d = OfflineDiarizerManager(config: diarizerConfig(people: people))
        try await d.prepareModels(directory: models)
        return try await d.process(audio: audio).segments
    }

    // MARK: - Passaggi

    private static func speech(_ vad: VadManager, _ audio: [Float]) async throws -> [Range<Int>] {
        guard audio.count > rate / 2 else { return [] }
        return try await vad.segmentSpeech(
            audio, config: VadSegmentationConfig(minSilenceDuration: 0.5, maxSpeechDuration: 26, speechPadding: 0.2)
        ).compactMap {
            let a = max(0, $0.startSample(sampleRate: rate)), b = min(audio.count, $0.endSample(sampleRate: rate))
            return b > a ? a..<b : nil
        }
    }

    /// Unisce i tratti vicini in blocchi di al massimo 28 s, la finestra di Whisper.
    static func chunks(_ speech: [Range<Int>], total: Int) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for r in speech {
            if let last = out.last, r.lowerBound - last.upperBound < rate * 3 / 2,
                r.upperBound - last.lowerBound <= rate * 28
            {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }

    private static func cut(_ audio: [Float], _ r: Range<Int>) -> [Float] {
        let pad = [Float](repeating: 0, count: rate / 2)
        return Array(audio[r]) + pad
    }

    /// Voto a maggioranza, solo fra italiano e inglese, sui blocchi più lunghi.
    private static func language(_ whisper: WhisperKit, _ chunks: [[Float]]) async -> String {
        var votes = ["it": 0, "en": 0]
        for c in chunks.sorted(by: { $0.count > $1.count }).prefix(7) {
            if let l = try? await whisper.detectLangauge(audioArray: c).language, votes[l] != nil { votes[l]! += c.count }
        }
        return votes["en"]! > votes["it"]! ? "en" : "it"
    }

    private static func transcribe(
        _ whisper: WhisperKit, _ audio: [Float], _ offset: Double, _ language: String
    ) async throws -> [Word] {
        let results = try await whisper.transcribe(
            audioArray: audio,
            decodeOptions: DecodingOptions(
                language: language, detectLanguage: false, skipSpecialTokens: true,
                wordTimestamps: true, windowClipTime: 0))
        // Oltre la fine del parlato (mezzo secondo di silenzio aggiunto) ogni parola è inventata.
        let limit = offset + Double(audio.count) / Double(rate) - 0.5
        var out: [Word] = []
        for s in results.flatMap(\.segments) where !isHallucination(s) {
            if let ws = s.words, !ws.isEmpty {
                for w in ws {
                    out.append(Word(
                        text: w.word, start: offset + Double(w.start), end: offset + Double(w.end),
                        sentenceEnd: w.word.last.map { ".?!".contains($0) } ?? false))
                }
            } else {
                out.append(Word(text: s.text, start: offset + Double(s.start), end: offset + Double(s.end), sentenceEnd: true))
            }
        }
        return out.filter { $0.start < limit }.map { var w = $0; w.end = min(w.end, limit); return w }
    }

    /// Frasi che Whisper inventa su silenzi e rumori.
    static func isHallucination(_ s: TranscriptionSegment) -> Bool {
        let t = s.text.lowercased()
        if ["amara.org", "qtss", "sottotitoli creati", "sottotitoli e revisione", "thanks for watching"]
            .contains(where: t.contains) { return true }
        return s.noSpeechProb > 0.8 && s.avgLogprob < -0.8
    }

    /// A ogni frase la persona che ne ha detto la maggior parte, numerate in ordine di intervento.
    private static func assign(_ words: [Word], _ turns: [TimedSpeakerSegment]) -> [String] {
        let raw = words.map { w -> String in
            let mid = Float((w.start + w.end) / 2)
            return turns.min { distance(mid, $0) < distance(mid, $1) }?.speakerId ?? ""
        }
        var out: [String] = [], order: [String: String] = [:], first = 0
        for i in words.indices {
            let pause = i + 1 < words.count && words[i + 1].start - words[i].end > 1
            guard words[i].sentenceEnd || pause || i == words.count - 1 else { continue }
            var seconds: [String: Double] = [:]
            for j in first...i { seconds[raw[j], default: 0] += max(0.01, words[j].end - words[j].start) }
            let who = seconds.max { $0.value < $1.value }!.key
            if order[who] == nil { order[who] = "p\(order.count + 1)" }
            out += Array(repeating: order[who]!, count: i - first + 1)
            first = i + 1
        }
        return out
    }

    private static func distance(_ t: Float, _ s: TimedSpeakerSegment) -> Float {
        if t < s.startTimeSeconds { return s.startTimeSeconds - t }
        if t > s.endTimeSeconds { return t - s.endTimeSeconds }
        return 0
    }

    private static func group(_ words: [Word], speakers: [String]) -> [Utterance] {
        var out: [Utterance] = []
        var previous: Word?
        for (w, s) in zip(words, speakers) {
            let gap = previous.map { w.start - $0.end } ?? 0
            let long = (out.last.map { $0.end - $0.start } ?? 0) > 40 && previous?.sentenceEnd == true
            if let last = out.last, last.speaker == s, gap < 1.5, !long {
                out[out.count - 1].text += w.text
                out[out.count - 1].end = w.end
            } else {
                out.append(Utterance(speaker: s, start: w.start, end: w.end, text: w.text))
            }
            previous = w
        }
        return out.compactMap {
            var u = $0
            u.text = u.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return u.text.contains(where: \.isLetter) || u.text.contains(where: \.isNumber) ? u : nil
        }
    }

    /// Vero se in quel tratto il filtro ha tolto quasi tutto: era eco, non la tua voce.
    private static func wasCancelled(_ u: Utterance, raw: [Float], clean: [Float]) -> Bool {
        let a = max(0, Int(u.start * Double(rate))), b = min(raw.count, clean.count, Int(u.end * Double(rate)))
        guard b > a else { return false }
        func energy(_ x: [Float]) -> Float { x[a..<b].reduce(0) { $0 + $1 * $1 } }
        return energy(clean) < 0.02 * energy(raw)
    }

    /// Ultima rete contro l'eco delle casse: stesse parole, nello stesso momento, già dette da altri.
    static func isEcho(_ u: Utterance, of others: [Utterance]) -> Bool {
        func tokens(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let mine = tokens(u.text)
        guard mine.count >= 4 else { return false }
        let near = others.filter { $0.start < u.end + 1.5 && $0.end > u.start - 1.5 }
        let theirs = Set(near.flatMap { tokens($0.text) })
        return Double(mine.filter(theirs.contains).count) / Double(mine.count) >= 0.8
    }
}
