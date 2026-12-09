import Foundation
import NativeBackend

public enum BridgeError: LocalizedError {
    case timeout
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return "The bridge did not reply in time."
        case .badResponse(let message):
            return "Bad bridge response: \(message)"
        }
    }
}

/// The command seam between the app and its backend, the Swift one
/// (`NativeBridgeAdapter`). `BridgeSending` is the request half the store
/// already tests against; this adds the lifecycle the app needs on quit.
public protocol HomeBridge: BridgeSending {
    /// Releases what the backend holds; a no-op when it holds nothing.
    func stop()
}

/// `NativeBridge` behind the seam. The native bridge has no per-request
/// timeout of its own, so this adds the caller's: a request that outlives it
/// fails with `BridgeError.timeout` for that request only, while the work it
/// started finishes on its own.
public final class NativeBridgeAdapter: HomeBridge, @unchecked Sendable {
    private let backend: NativeBridge

    public init(backend: NativeBridge) {
        self.backend = backend
    }

    public func request(_ payload: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let backend = self.backend
        return try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task {
                do {
                    once.resume(.success(try await backend.request(payload)))
                } catch {
                    once.resume(.failure(error))
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 0) * 1_000_000_000))
                once.resume(.failure(BridgeError.timeout))
            }
        }
    }

    public func stop() { backend.stop() }
}

/// Resumes a continuation exactly once, whichever of two racers gets there first.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<[String: Any], Error>?

    init(_ continuation: CheckedContinuation<[String: Any], Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<[String: Any], Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
