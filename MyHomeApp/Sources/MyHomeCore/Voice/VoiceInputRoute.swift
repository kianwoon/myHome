// Which microphone MyHome's voice input uses. Normally the system default
// input. When that input goes digitally silent (a virtual mic whose feeding
// app stopped), the wake capture picks a REAL input device here and both the
// wake word and the utterance recogniser bind their own AVAudioEngine to it.
// The system default input is never changed: the choice lives in this
// process only. Devices are chosen by CoreAudio transport type, never name.
import AVFoundation
import CoreAudio
import Foundation

public final class VoiceInputRoute: @unchecked Sendable {
    public static let shared = VoiceInputRoute()

    private let lock = NSLock()
    private var device: AudioDeviceID?

    public init() {}

    /// The real input in use instead of the default, or nil for the default.
    public var fallbackDevice: AudioDeviceID? {
        get { lock.lock(); defer { lock.unlock() }; return device }
        set { lock.lock(); device = newValue; lock.unlock() }
    }

    /// Point `engine`'s input at the fallback device (no-op without one).
    /// Call before reading the input format or preparing the engine. A
    /// fallback that is gone (unplugged, ids renumbered after an audio
    /// server restart) is dropped and the default is used.
    public func bind(_ engine: AVAudioEngine) {
        guard var id = fallbackDevice else { return }
        guard Self.isAlive(id), let unit = engine.inputNode.audioUnit else {
            AppLog.assistant.notice("voice input: fallback device \(id) is gone; using the default input")
            fallbackDevice = nil
            return
        }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if status != noErr {
            AppLog.assistant.error("voice input: could not bind \(Self.name(of: id), privacy: .public) (\(status)); using the default input")
            fallbackDevice = nil
        }
    }

    /// The device `bind` would use, for logs.
    public var currentDescription: String {
        if let id = fallbackDevice { return "\(Self.name(of: id)) (fallback)" }
        return Self.defaultInputDevice().map(Self.name(of:)) ?? "?"
    }

    // MARK: Choosing a fallback

    public struct Candidate: Equatable {
        public let id: AudioDeviceID
        public let transport: UInt32
        public let inputChannels: Int
        public let alive: Bool
    }

    /// A real input to fall back to: alive, has input channels, not virtual or
    /// aggregate (those are fed by software and can die the same way), not
    /// already tried. External devices before built-in (a closed lid mutes the
    /// built-in mic). Otherwise system order.
    public static func pickFallback(_ candidates: [Candidate], excluding: Set<AudioDeviceID>) -> AudioDeviceID? {
        let real = candidates.filter {
            $0.alive && $0.inputChannels > 0 && !excluding.contains($0.id)
                && $0.transport != kAudioDeviceTransportTypeVirtual
                && $0.transport != kAudioDeviceTransportTypeAggregate
        }
        return (real.first { $0.transport != kAudioDeviceTransportTypeBuiltIn } ?? real.first)?.id
    }

    public static func systemCandidates() -> [Candidate] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.map { id in
            Candidate(id: id, transport: uint32(id, kAudioDevicePropertyTransportType) ?? 0,
                      inputChannels: inputChannels(id), alive: isAlive(id))
        }
    }

    // MARK: CoreAudio helpers

    public static func defaultInputDevice() -> AudioDeviceID? {
        guard let id = uint32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice),
              id != 0 else { return nil }
        return id
    }

    public static func name(of id: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue() else { return "device \(id)" }
        return "\(value as String) (id \(id))"
    }

    static func isAlive(_ id: AudioDeviceID) -> Bool {
        (uint32(id, kAudioDevicePropertyDeviceIsAlive) ?? 0) != 0
    }

    static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}

/// Listens to the system default input on its own short-lived engine and
/// reports whether it carried any sound — how a capture on a fallback mic
/// learns the default input came back, without going deaf to find out.
final class DefaultInputProbe {
    private var engine: AVAudioEngine?

    /// Main thread. `done(true)` when a peak above `floor` arrived within `seconds`.
    func run(seconds: TimeInterval, floor: Float, done: @escaping (Bool) -> Void) {
        cancel()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { done(false); return }
        let heard = SoundFlag()
        input.installTap(onBus: 0, bufferSize: SpeechCommandRecognizer.tapBufferSize, format: format) { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = Array(UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength)))
                if DeadSilenceMonitor.peak(samples) > floor { heard.set() }
            }
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); done(false); return }
        self.engine = engine
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.engine === engine else { return }
            self.cancel()
            done(heard.value)
        }
    }

    private final class SoundFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var heard = false
        func set() { lock.lock(); heard = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return heard }
    }

    func cancel() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }
}
