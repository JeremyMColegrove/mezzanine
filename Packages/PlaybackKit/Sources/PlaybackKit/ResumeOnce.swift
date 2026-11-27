import Foundation

/// A continuation that is resumed exactly once, by whichever comes first: the engine's answer or
/// a deadline. Engines never wait forever on a player that stopped talking.
@MainActor
final class ResumeOnce<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?

    var isPending: Bool { continuation != nil }

    /// Suspends until `resume` is called, or throws `timeoutError` after `timeout`.
    static func wait(timeout: Duration, timeoutError: PlaybackError,
                     _ start: (ResumeOnce<Value>) -> Void) async throws -> Value {
        let once = ResumeOnce<Value>()
        return try await withCheckedThrowingContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(throwing: timeoutError)
            }
            start(once)
        }
    }

    func resume(returning value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }

    func resume(throwing error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

extension ResumeOnce where Value == Void {
    func resume() { resume(returning: ()) }
}

enum Timeouts {
    /// Opening a file: covers a slow server answering the first request.
    static let load: Duration = .seconds(30)
    static let seek: Duration = .seconds(10)
    static let command: Duration = .seconds(30)
}
