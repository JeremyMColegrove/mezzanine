import Foundation
import Observation
import PlexKit

/// Drives the link-code sign-in screen.
@MainActor
@Observable
public final class SignInModel {
    public enum State: Equatable {
        case requestingCode
        /// Show `code`; the user enters it at `SignInModel.linkDisplayText`.
        case waiting(code: String, expiresAt: Date)
        case failed(message: String)
        case finished
    }

    public static let linkURL = PlexAccountAPI.linkURL
    public static let linkDisplayText = PlexAccountAPI.linkDisplayText

    public private(set) var state: State = .requestingCode

    private let service: any AccountService
    private let onSignedIn: @MainActor (AuthSession) -> Void
    private var task: Task<Void, Never>?

    public init(service: any AccountService, onSignedIn: @escaping @MainActor (AuthSession) -> Void) {
        self.service = service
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
            for try await event in service.signIn() {
                switch event {
                case let .code(pin):
                    state = .waiting(code: pin.code, expiresAt: pin.expiresAt)
                case let .signedIn(session):
                    state = .finished
                    onSignedIn(session)
                }
            }
        } catch is CancellationError {
            // Cancelled by the user or by leaving the screen.
        } catch {
            state = .failed(message: UserMessage.for(error))
        }
    }
}
