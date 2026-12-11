import AVFoundation
import CoreAudio

struct RecorderError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Scrive una traccia mono a 16 kHz, posizionando i campioni sull'orologio comune
/// del Mac: le due tracce restano allineate anche se un dispositivo cambia o si ferma.
final class TrackWriter {
    static let rate = 16_000.0
    private let file: AVAudioFile
    private let outFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    private let startHost: UInt64
    private var converter: AVAudioConverter?
    private var inFormat: AVAudioFormat?
    private var written: Int64 = 0
    private(set) var peak: Float = 0

    init(url: URL, startHost: UInt64) throws {
        self.startHost = startHost
        file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func reset() { converter = nil; inFormat = nil }

    func append(_ mono: [Float], rate: Double, host: UInt64) {
        guard !mono.isEmpty else { return }
        if inFormat?.sampleRate != rate {
            inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)
            converter = AVAudioConverter(from: inFormat!, to: outFormat)
            converter?.primeMethod = .none
        }
        guard let inFormat, let converter,
            let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(mono.count))
        else { return }
        input.frameLength = AVAudioFrameCount(mono.count)
        mono.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: mono.count) }

        let capacity = AVAudioFrameCount(Double(mono.count) * Self.rate / rate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        converter.convert(to: output, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }

        let seconds = host >= startHost ? Double(AudioConvertHostTimeToNanos(host - startHost)) / 1e9 : 0
        let gap = Int64(seconds * Self.rate) - written
        if gap > 1600 { silence(gap) }       // buco di oltre 0,1 s: lo riempio
        if gap < -1600 { return }            // in anticipo di oltre 0,1 s: scarto
        for i in 0..<Int(output.frameLength) { peak = max(peak, abs(output.floatChannelData![0][i])) }
        write(output)
    }

    private func silence(_ count: Int64) {
        var left = count
        while left > 0 {
            let n = AVAudioFrameCount(min(left, 16_000))
            guard let b = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: n) else { return }
            b.frameLength = n
            b.floatChannelData![0].update(repeating: 0, count: Int(n))
            write(b)
            left -= Int64(n)
        }
    }

    private func write(_ b: AVAudioPCMBuffer) {
        guard b.frameLength > 0 else { return }
        try? file.write(from: b)
        written += Int64(b.frameLength)
    }
}

/// Legge l'ingresso di un dispositivo Core Audio (microfono o dispositivo virtuale col tap).
final class DeviceStream {
    private let device: AudioObjectID
    private var proc: AudioDeviceIOProcID?

    init(device: AudioObjectID, queue: DispatchQueue, onAudio: @escaping ([Float], Double, UInt64) -> Void) throws {
        self.device = device
        guard let rate = AudioSystem.value(device, AudioSystem.address(kAudioDevicePropertyNominalSampleRate), default: 0.0),
            rate > 0
        else { throw RecorderError("Dispositivo audio non disponibile.") }

        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, time, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let b = list.first, let data = b.mData, b.mNumberChannels > 0 else { return }
            let ch = Int(b.mNumberChannels)
            let frames = Int(b.mDataByteSize) / MemoryLayout<Float>.size / ch
            let p = data.assumingMemoryBound(to: Float.self)
            // Con 1-2 canali faccio la media; con i microfoni ad array uso il primo.
            let used = ch <= 2 ? ch : 1
            var mono = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                var s: Float = 0
                for c in 0..<used { s += p[i * ch + c] }
                mono[i] = s / Float(used)
            }
            onAudio(mono, rate, time.pointee.mHostTime)
        }
        guard status == noErr, let proc else { throw RecorderError("Impossibile aprire l'audio (\(status)).") }
        let started = AudioDeviceStart(device, proc)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(device, proc)
            self.proc = nil
            throw RecorderError("Impossibile avviare l'audio (\(started)).")
        }
    }

    func stop() {
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }

    deinit { stop() }
}

/// Cattura solo l'audio riprodotto dai processi indicati, senza toccare ciò che senti.
final class ProcessTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var stream: DeviceStream?

    init(processes: [AudioObjectID], queue: DispatchQueue, onAudio: @escaping ([Float], Double, UInt64) -> Void) throws {
        let desc = CATapDescription(monoMixdownOfProcesses: processes)
        desc.name = "Meeting Recorder"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(desc, &tap)
        guard status == noErr else { throw RecorderError("Impossibile catturare l'audio di Teams (\(status)).") }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting Recorder",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            ],
        ]
        status = AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate)
        guard status == noErr else {
            stop()
            throw RecorderError("Impossibile creare il dispositivo di cattura (\(status)).")
        }
        do { stream = try DeviceStream(device: aggregate, queue: queue, onAudio: onAudio) } catch {
            stop()
            throw error
        }
    }

    func stop() {
        stream?.stop()
        stream = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}

/// Registra due tracce separate: `io.caf` (microfono) e `altri.caf` (Teams).
final class Recorder {
    private let queue = DispatchQueue(label: "recorder.audio", qos: .userInitiated)
    private let mic: TrackWriter
    private let others: TrackWriter
    private var micStream: DeviceStream?
    private var tap: ProcessTap?
    private var micDevice: AudioObjectID?
    private var processes: [AudioObjectID] = []
    private var micOpen = false  // toccato solo sulla coda

    init(folder: URL) throws {
        let start = AudioGetCurrentHostTime()
        mic = try TrackWriter(url: folder.appendingPathComponent("io.caf"), startHost: start)
        others = try TrackWriter(url: folder.appendingPathComponent("altri.caf"), startHost: start)
    }

    /// Da richiamare all'inizio e ogni volta che cambia qualcosa.
    /// Con `micAllowed` falso il microfono viene proprio chiuso, non solo azzerato.
    func sync(audio: TeamsAudio, micAllowed: Bool) throws {
        queue.sync { micOpen = micAllowed }
        let wanted = micAllowed ? (audio.inputDevice ?? AudioSystem.defaultInputDevice) : nil
        if wanted != micDevice {
            micStream?.stop()
            micStream = nil
            micDevice = nil
            queue.sync { mic.reset() }
            if let wanted {
                micStream = try DeviceStream(device: wanted, queue: queue) { [unowned self] s, rate, host in
                    guard micOpen else { return }
                    mic.append(s, rate: rate, host: host)
                }
                micDevice = wanted
            }
        }
        if audio.processes != processes {
            tap?.stop()
            tap = nil
            processes = []
            queue.sync { others.reset() }
            if !audio.processes.isEmpty {
                tap = try ProcessTap(processes: audio.processes, queue: queue) { [unowned self] s, rate, host in
                    others.append(s, rate: rate, host: host)
                }
                processes = audio.processes
            }
        }
    }

    var othersPeak: Float { queue.sync { others.peak } }

    func stop() {
        micStream?.stop()
        tap?.stop()
        micStream = nil
        tap = nil
        queue.sync {}
    }
}
