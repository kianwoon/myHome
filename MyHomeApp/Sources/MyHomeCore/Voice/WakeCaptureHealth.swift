// Liveness of the wake-word mic capture. An AVAudioEngine tap delivers
// buffers even in silence, so a gap with NO buffers means the capture is
// dead (e.g. coreaudiod restarted under it). The audio thread calls
// `noteBuffer`; a main-thread timer asks `isStalled`. The clock is injected
// so the rule is unit tested offline.
import CoreAudio
import Foundation

final class WakeStallMonitor: @unchecked Sendable {
    private let limit: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var lastBuffer: TimeInterval

    init(limit: TimeInterval,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.limit = limit
        self.now = now
        self.lastBuffer = now()
    }

    /// Audio thread: a buffer arrived.
    func noteBuffer() {
        let stamp = now()
        lock.lock(); lastBuffer = stamp; lock.unlock()
    }

    /// Seconds since the last buffer.
    var silentFor: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return now() - lastBuffer
    }

    var isStalled: Bool { silentFor >= limit }

    /// How often the watchdog should look: often enough to act within ~1.5× the limit.
    var checkInterval: TimeInterval { limit / 2 }
}

/// Digital silence: buffers arrive but every peak is at or below `floor`.
/// The audio thread calls `note(_:)`; the watchdog asks `isDead`.
final class DeadSilenceMonitor: @unchecked Sendable {
    private let limit: TimeInterval
    private let floor: Float
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var lastSound: TimeInterval

    init(limit: TimeInterval, floor: Float,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.limit = limit
        self.floor = floor
        self.now = now
        self.lastSound = now()
    }

    static func peak(_ samples: [Float]) -> Float {
        samples.reduce(Float(0)) { max($0, abs($1)) }
    }

    /// Audio thread.
    func note(_ samples: [Float]) {
        guard Self.peak(samples) > floor else { return }
        let stamp = now()
        lock.lock(); lastSound = stamp; lock.unlock()
    }

    var silentFor: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return now() - lastSound
    }

    var isDead: Bool { silentFor >= limit }
}

/// Calls `handler` on the main queue whenever the macOS audio server
/// (coreaudiod) restarts. Every AVAudioEngine opened before that is dead.
final class AudioServiceRestartObserver {
    private var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyServiceRestarted,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
    private var block: AudioObjectPropertyListenerBlock?

    init(handler: @escaping () -> Void) {
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) == noErr {
            self.block = block
        }
    }

    func cancel() {
        guard let block else { return }
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        self.block = nil
    }

    deinit { cancel() }
}
