import CoreAudio
import Foundation

/// Piccoli wrapper sulle proprietà di Core Audio.
enum AudioSystem {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, default def: T) -> T? {
        var addr = addr
        var out = def
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(object, &addr) else { return nil }
        let status = withUnsafeMutablePointer(to: &out) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? out : nil
    }

    static func objects(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var addr = addr
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &ref) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }

    static var defaultInputDevice: AudioObjectID? {
        let id = value(system, address(kAudioHardwarePropertyDefaultInputDevice), default: AudioObjectID(0))
        return id == 0 ? nil : id
    }

    /// Vero se il microfono è silenziato a livello di sistema o dal tasto fisico.
    static func isInputMuted(_ device: AudioObjectID) -> Bool {
        value(device, address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput), default: UInt32(0)) == 1
    }
}

/// Fotografia dell'uso dell'audio da parte di Teams.
struct TeamsAudio: Equatable {
    static let bundlePrefix = "com.microsoft.teams2"

    var processes: [AudioObjectID] = []
    var isCapturing = false
    var isPlaying = false
    var inputDevice: AudioObjectID?

    static func current() -> TeamsAudio {
        var out = TeamsAudio()
        for p in AudioSystem.objects(AudioSystem.system, AudioSystem.address(kAudioHardwarePropertyProcessObjectList)) {
            guard AudioSystem.string(p, kAudioProcessPropertyBundleID)?.hasPrefix(bundlePrefix) == true else { continue }
            out.processes.append(p)
            if AudioSystem.value(p, AudioSystem.address(kAudioProcessPropertyIsRunningOutput), default: UInt32(0)) == 1 {
                out.isPlaying = true
            }
            if AudioSystem.value(p, AudioSystem.address(kAudioProcessPropertyIsRunningInput), default: UInt32(0)) == 1 {
                out.isCapturing = true
                out.inputDevice = AudioSystem.objects(
                    p, AudioSystem.address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)).first
            }
        }
        out.processes.sort()
        return out
    }
}
