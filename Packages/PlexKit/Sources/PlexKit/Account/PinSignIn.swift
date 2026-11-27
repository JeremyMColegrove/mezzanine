import Foundation

/// Progress of a link-code sign-in.
public enum SignInEvent: Sendable, Equatable {
    /// Show this code until `pin.expiresAt`. A new event arrives with a fresh code when it expires.
    case code(PlexPin)
    /// Finished. The stream ends after this.
    case signedIn(AuthSession)
}

/// Runs the plex.tv/link flow: create a PIN, show its code, poll until the user links it,
/// replace the code when it expires, then fetch the account.
public struct PinSignIn: Sendable {
    let api: PlexAccountAPI
    let pollInterval: Duration
    let now: @Sendable () -> Date

    public init(api: PlexAccountAPI, pollInterval: Duration = .seconds(2), now: @escaping @Sendable () -> Date = Date.init) {
        self.api = api
        self.pollInterval = pollInterval
        self.now = now
    }

    /// Cancel by dropping the stream (or cancelling the task iterating it).
    public func events() -> AsyncThrowingStream<SignInEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = try await run { continuation.yield(.code($0)) }
                    continuation.yield(.signedIn(session))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(showCode: (PlexPin) -> Void) async throws -> AuthSession {
        while true {
            var pin = try await api.createPin()
            showCode(pin)
            while pin.authToken == nil, pin.expiresAt > now() {
                try await Task.sleep(for: pollInterval)
                do {
                    pin = try await api.pin(id: pin.id)
                } catch PlexError.notFound {
                    break // expired early: get a new code
                } catch PlexError.serverUnreachable {
                    continue // brief network loss: keep polling until the code expires
                }
            }
            if let token = pin.authToken {
                return AuthSession(token: token, user: try await api.user(token: token))
            }
        }
    }
}
