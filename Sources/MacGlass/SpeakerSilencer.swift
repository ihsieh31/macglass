import AudioToolbox
import CoreAudio
import Foundation

/// Keeps the Mac's own speakers silent while its sound plays on the iPad, and gives them back afterwards.
///
/// The sound for the iPad is taken before it reaches the speakers, so silencing them does not affect it.
final class SpeakerSilencer: @unchecked Sendable {
    /// What a device was like before, by its permanent name. `volume` is only used for devices without a mute switch.
    private struct Before: Codable { var muted: Bool?; var volume: Float? }

    private let queue = DispatchQueue(label: "speakers")
    private var silenced: [String: Before] = [:]
    private var active = false
    private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        guard let self, self.active else { return }
        self.silenceCurrent()
    }
    private static let file = Paths.support.appendingPathComponent("speakers-to-restore.json")
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    func begin() {
        queue.sync {
            guard !active else { return }
            active = true
            silenceCurrent()
            // Headphones that connect during the session become the new output and must be silent too.
            var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
            AudioObjectAddPropertyListenerBlock(Self.system, &a, queue, changed)
        }
    }

    func end() {
        queue.sync {
            guard active else { return }
            active = false
            var a = Self.address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
            AudioObjectRemovePropertyListenerBlock(Self.system, &a, queue, changed)
            restore()
        }
    }

    /// If an earlier run died during a session, the Mac would otherwise stay silent.
    func recoverFromCrash() {
        queue.sync {
            guard let d = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([String: Before].self, from: d) else { return }
            silenced = saved
            restore()
            Log.info("speakers restored after an unclean exit")
        }
    }

    private func silenceCurrent() {
        guard let id = Self.currentOutput(), let name = Self.name(id), silenced[name] == nil else { return }
        var before = Before()
        if let muted = Self.read(id, kAudioDevicePropertyMute, UInt32(0)), Self.canWrite(id, kAudioDevicePropertyMute) {
            before.muted = muted != 0
        } else if let volume = Self.read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float(0)), Self.canWrite(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            before.volume = volume
        } else {
            Log.info("speakers: this output cannot be silenced")
            return
        }
        silenced[name] = before
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(silenced).write(to: Self.file, options: .atomic)
        let done = before.muted != nil ? Self.write(id, kAudioDevicePropertyMute, UInt32(1)) : Self.write(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float(0))
        Log.info("speakers silent: \(done), before: \(before.muted.map { $0 ? "muted" : "on" } ?? "volume \(before.volume ?? 0)")")
    }

    /// Only undoes what is still the way we left it, so a change made by hand is kept.
    private func restore() {
        for id in Self.devices() {
            guard let name = Self.name(id), let before = silenced[name] else { continue }
            if before.muted == false, Self.read(id, kAudioDevicePropertyMute, UInt32(0)) == 1 { _ = Self.write(id, kAudioDevicePropertyMute, UInt32(0)) }
            if let volume = before.volume, Self.read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float(1)) == 0 {
                _ = Self.write(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, volume)
            }
        }
        silenced = [:]
        try? FileManager.default.removeItem(at: Self.file)
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func currentOutput() -> AudioDeviceID? {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal), id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(system, &a, 0, nil, &size, &id) == noErr && id != 0 ? id : nil
    }

    /// Whether anything is using this output at the moment.
    static func isPlaying(_ id: AudioDeviceID) -> Bool {
        var a = address(kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal), v = UInt32(0), size = UInt32(4)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr && v != 0
    }

    static func isMuted(_ id: AudioDeviceID) -> Bool? { read(id, kAudioDevicePropertyMute, UInt32(0)).map { $0 != 0 } }

    private static func devices() -> [AudioDeviceID] {
        var a = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr ? ids : []
    }

    private static func name(_ id: AudioDeviceID) -> String? {
        var a = address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal), size = UInt32(MemoryLayout<CFString?>.size), uid: Unmanaged<CFString>?
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &uid) == noErr ? uid?.takeRetainedValue() as String? : nil
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ empty: T) -> T? {
        var a = address(selector, kAudioDevicePropertyScopeOutput), v = empty, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    private static func canWrite(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> Bool {
        var a = address(selector, kAudioDevicePropertyScopeOutput), yes = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(id, &a, &yes) == noErr && yes.boolValue
    }

    private static func write<T: BitwiseCopyable>(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector, _ value: T) -> Bool {
        var a = address(selector, kAudioDevicePropertyScopeOutput), v = value
        return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v) == noErr
    }
}
