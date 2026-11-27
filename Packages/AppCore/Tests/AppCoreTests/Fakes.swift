import Foundation
import PlexKit
import Synchronization
@testable import AppCore

/// An AccountService whose sign-in events the test pushes by hand.
final class FakeAccountService: AccountService, @unchecked Sendable {
    let stream: AsyncThrowingStream<SignInEvent, Error>
    let continuation: AsyncThrowingStream<SignInEvent, Error>.Continuation
    let currentUserResult: Mutex<Result<PlexUser, PlexError>>

    init(currentUser: Result<PlexUser, PlexError> = .success(.sample)) {
        (stream, continuation) = AsyncThrowingStream.makeStream()
        currentUserResult = Mutex(currentUser)
    }

    func signIn() -> AsyncThrowingStream<SignInEvent, Error> { stream }

    func currentUser(token: String) async throws -> PlexUser {
        try currentUserResult.withLock { $0 }.get()
    }
}

extension PlexUser {
    static let sample = PlexUser(id: 1, uuid: "u1", username: "tester", title: "Tester", thumb: nil)
    static let renamed = PlexUser(id: 1, uuid: "u1", username: "tester", title: "New Name", thumb: nil)
}

extension PlexPin {
    static func sample(code: String = "ABCD") -> PlexPin {
        PlexPin(id: 1, code: code, expiresAt: Date(timeIntervalSince1970: 4_000_000_000), authToken: nil)
    }
}

/// Polls a main-actor condition; the models update from tasks we don't await directly.
@MainActor
func eventually(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(2)) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
