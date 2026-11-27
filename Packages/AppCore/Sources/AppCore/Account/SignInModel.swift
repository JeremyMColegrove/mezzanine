import Foundation
import MediaCore
import Observation

/// Drives the link-code sign-in screen.
@MainActor
@Observable
public final class SignInModel {
    public enum State: Equatable {
        case requestingCode
        /// Show `code.code`; the user enters it at `code.displayText`.
        case waiting(LinkCode)
        case failed(message: String)
        case finished
    }

    public private(set) var state: State = .requestingCode
    /// The service's name, e.g. "Plex" in "Sign in with Plex".
    public let serviceName: String

    private let provider: any AccountProvider
    private let onSignedIn: @MainActor (AccountSession) -> Void
    private var task: Task<Void, Never>?

    public init(provider: any AccountProvider, onSignedIn: @escaping @MainActor (AccountSession) -> Void) {
        self.provider = provider
        self.serviceName = provider.displayName
        self.onSignedIn = onSignedIn
    }

    /// Starts, or restarts after a failure.
    public func start() {
        task?.cancel()
        state = .requestingCode
        task = Task { [weak self] in await self?.run() }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        do {
            for try await event in provider.signIn() {
                // A restart cancels this run; never let a stale event overwrite the new one.
                if Task.isCancelled { return }
                switch event {
                case let .code(code):
                    state = .waiting(code)
                case let .signedIn(session):
                    state = .finished
                    onSignedIn(session)
                }
            }
        } catch is CancellationError {
            // Cancelled by the user or by leaving the screen.
        } catch {
            if Task.isCancelled { return }
            state = .failed(message: UserMessage.for(error, service: serviceName))
        }
    }
}
