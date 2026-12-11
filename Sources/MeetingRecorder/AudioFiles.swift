import AVFoundation

enum AudioFiles {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// Legge un file mono a 16 kHz; vuoto se manca.
    static func read(_ url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard f.length > 0 else { return [] }
        guard f.processingFormat.sampleRate == 16_000, f.processingFormat.channelCount == 1 else {
            throw RecorderError("Formato audio inatteso: \(url.lastPathComponent)")
        }
        var out: [Float] = []
        out.reserveCapacity(Int(f.length))
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 160_000)!
        while f.framePosition < f.length {
            try f.read(into: b)
            guard b.frameLength > 0 else { break }
            out.append(contentsOf: UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        }
        return out
    }

    /// Salva la versione da riascoltare, compressa in AAC.
    static func writeAAC(_ samples: [Float], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let f = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
                       AVEncoderBitRateKey: 48_000],
            commonFormat: .pcmFormatFloat32, interleaved: false)
        var i = 0
        while i < samples.count {
            let n = min(160_000, samples.count - i)
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            b.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + i, count: n) }
            try f.write(from: b)
            i += n
        }
    }

    static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        (0..<max(a.count, b.count)).map { i in
            max(-1, min(1, (i < a.count ? a[i] : 0) + (i < b.count ? b[i] : 0)))
        }
    }
}
