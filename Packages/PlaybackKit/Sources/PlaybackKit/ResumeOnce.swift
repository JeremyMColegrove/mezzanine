import Foundation

/// A continuation that is resumed exactly once, by whichever comes first: the engine's answer or
/// a deadline. Engines never wait forever on a player that stopped talking.
@MainActor
final class ResumeOnce<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Error>?

    var isPending: Bool { continuation != nil }

    /// Suspends until `resume` is called, or throws `timeoutError` after `timeout`. With no
    /// `timeout` it waits as long as it takes (a server conversion that is slow to start): only an
    /// answer, or the task's cancellation (`CancellationError`), ends it.
    static func wait(timeout: Duration?, timeoutError: PlaybackError,
                     _ start: (ResumeOnce<Value>) -> Void) async throws -> Value {
        let once = ResumeOnce<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                once.continuation = continuation
                if let timeout {
                    Task { @MainActor in
                        try? await Task.sleep(for: timeout)
                        once.resume(throwing: timeoutError)
                    }
                }
                start(once)
            }
        } onCancel: {
            // With a deadline the wait ends by itself, as it always has; without one, cancelling is
            // the way out (a closed player or a dropped switch must not wait forever).
            guard timeout == nil else { return }
            Task { @MainActor in once.resume(throwing: CancellationError()) }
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

    /// The deadline for opening `source`: none for a server conversion, which can take a long
    /// time to start; it fails only on an error the engine reports.
    static func load(for source: PlayerSource) -> Duration? {
        source.isServerConversion ? nil : load
    }
    static let seek: Duration = .seconds(10)
    static let command: Duration = .seconds(30)
}
