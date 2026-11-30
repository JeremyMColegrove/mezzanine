import DesignSystem
import Foundation
import MediaCore
import Testing
@testable import AppCore

@MainActor
@Suite struct AppModelTests {
    func model(saved: Bool, refresh: Result<Account, MediaError> = .success(.sample)) throws -> (AppModel, FakeAccountProvider, AccountStore) {
        let accounts = AccountStore(store: InMemorySecureStore())
        if saved { try accounts.save(AccountSession(account: .sample, token: "saved-token")) }
        let service = FakeAccountProvider(refresh: refresh)
        return (AppModel(provider: service, accounts: accounts), service, accounts)
    }

    @Test func startsLaunching() throws {
        #expect(try model(saved: false).0.phase == .launching)
    }

    @Test func noSavedAccountMeansSignedOut() async throws {
        let (app, _, _) = try model(saved: false)
        await app.start()
        #expect(app.phase == .signedOut)
    }

    @Test func savedAccountIsRestoredAndRefreshed() async throws {
        let (app, _, accounts) = try model(saved: true, refresh: .success(.renamed))
        await app.start()
        #expect(app.phase == .signedIn(.renamed))
        #expect(try accounts.load()?.account == .renamed)
    }

    @Test func rejectedTokenSignsOut() async throws {
        let (app, _, accounts) = try model(saved: true, refresh: .failure(.unauthorized))
        await app.start()
        #expect(app.phase == .signedOut)
        #expect(try accounts.load() == nil)
    }

    @Test func offlineKeepsSavedAccount() async throws {
        let (app, _, accounts) = try model(saved: true, refresh: .failure(.serverUnreachable))
        await app.start()
        #expect(app.phase == .signedIn(.sample))
        #expect(try accounts.load() != nil)
    }

    @Test func signInShowsCodeThenSavesAccount() async throws {
        let (app, service, accounts) = try model(saved: false)
        await app.start()
        app.beginSignIn()
        let signIn = try #require(app.signIn)

        service.continuation.yield(.code(.sample(code: "V8XB")))
        #expect(await eventually { if case let .waiting(code) = signIn.state, code.code == "V8XB" { true } else { false } })

        service.continuation.yield(.signedIn(AccountSession(account: .sample, token: "new-token")))
        #expect(await eventually { app.phase == .signedIn(.sample) })
        #expect(app.signIn == nil)
        #expect(try accounts.load()?.token == "new-token")
    }

    /// Signing out while the launch check is still waiting must not bring the old sign-in back.
    @Test func signOutDuringLaunchCheckStaysSignedOut() async throws {
        let accounts = AccountStore(store: InMemorySecureStore())
        try accounts.save(AccountSession(account: .sample, token: "saved-token"))
        let provider = FakeAccountProvider(refresh: .success(.renamed), holdRefresh: true)
        let app = AppModel(provider: provider, accounts: accounts)
        let launch = Task { await app.start() }
        #expect(await eventually { app.phase == .signedIn(.sample) })

        app.signOut()
        provider.releaseRefresh()
        await launch.value

        #expect(app.phase == .signedOut)
        #expect(try accounts.load() == nil, "the old token must not be saved again")
    }

    /// Signing in as someone else while the launch check waits keeps the new account.
    @Test func newSignInDuringLaunchCheckIsKept() async throws {
        let accounts = AccountStore(store: InMemorySecureStore())
        try accounts.save(AccountSession(account: .sample, token: "old-token"))
        let provider = FakeAccountProvider(refresh: .failure(.unauthorized), holdRefresh: true)
        let app = AppModel(provider: provider, accounts: accounts)
        let launch = Task { await app.start() }
        #expect(await eventually { app.phase == .signedIn(.sample) })

        app.signOut()
        app.beginSignIn()
        provider.continuation.yield(.signedIn(AccountSession(account: .other, token: "new-token")))
        #expect(await eventually { app.phase == .signedIn(.other) })
        provider.releaseRefresh()  // the old token's rejection arrives late
        await launch.value

        #expect(app.phase == .signedIn(.other))
        #expect(try accounts.load()?.token == "new-token")
    }

    @Test func signOutClearsAccount() async throws {
        let (app, _, accounts) = try model(saved: true)
        await app.start()
        app.signOut()
        #expect(app.phase == .signedOut)
        #expect(try accounts.load() == nil)
    }
}

@MainActor
@Suite struct SignInModelTests {
    @Test func failureShowsMessageAndCanRetry() async throws {
        let service = FakeAccountProvider()
        let signIn = SignInModel(provider: service) { _ in }
        signIn.start()
        service.continuation.finish(throwing: MediaError.serverUnreachable)
        #expect(await eventually { if case .failed = signIn.state { true } else { false } })
        if case let .failed(message) = signIn.state {
            #expect(message.contains("internet"))
        }
    }

    @Test func serviceNameComesFromTheProvider() {
        #expect(SignInModel(provider: FakeAccountProvider()) { _ in }.serviceName == "Fake")
    }
}

@Suite struct ClientIdentityTests {
    @Test func identityDescribesThisPlatform() {
        let info = ClientIdentity.make(clientIdentifier: "id", deviceName: "Den Mac", version: "0.1.0")
        #expect(info.product == "Mezzanine")
        #expect(info.clientIdentifier == "id")
        #expect(info.deviceName == "Den Mac")
        #if os(macOS)
        #expect(info.platform == "macOS")
        #expect(info.device == "Mac")
        #endif
        #expect(info.platformVersion.split(separator: ".").count == 3)
    }
}

@MainActor
@Suite struct DeveloperSessionTests {
    func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mezzanine-devsession-\(UUID().uuidString)")
    }

    @Test func signInWritesSessionAndSignOutRemovesIt() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = AccountStore(store: InMemorySecureStore())
        let service = FakeAccountProvider()
        let app = AppModel(provider: service, accounts: accounts, developerSessionDirectory: directory)
        await app.start()
        app.beginSignIn()
        service.continuation.yield(.signedIn(AccountSession(account: .sample, token: "dev-token")))
        #expect(await eventually { app.phase == .signedIn(.sample) })

        let file = directory.appendingPathComponent("session.json")
        let session = try JSONDecoder().decode(DeveloperSession.self, from: Data(contentsOf: file))
        #expect(session.token == "dev-token")
        #expect(session.clientIdentifier == (try accounts.clientIdentifier()))
        #expect(session.username == "tester")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600, "token file must be readable by the owner only")

        app.signOut()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func restoredAccountRefreshesSession() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = AccountStore(store: InMemorySecureStore())
        try accounts.save(AccountSession(account: .sample, token: "saved-token"))
        let app = AppModel(provider: FakeAccountProvider(), accounts: accounts, developerSessionDirectory: directory)
        await app.start()
        let data = try Data(contentsOf: directory.appendingPathComponent("session.json"))
        #expect(try JSONDecoder().decode(DeveloperSession.self, from: data).token == "saved-token")
    }

    @Test func disabledByDefault() async throws {
        // AppModel without a directory (tests, previews, Release) never writes a file.
        let app = AppModel(provider: FakeAccountProvider(), accounts: AccountStore(store: InMemorySecureStore()))
        await app.start()
        #expect(app.phase == .signedOut)
    }

    @Test func defaultDirectoryIsInRealHome() throws {
        let directory = try #require(DeveloperSession.defaultDirectory)
        #expect(directory.path.hasSuffix("Library/Application Support/MezzanineDev"))
        #expect(!directory.path.contains("/Containers/"))
    }
}

@Suite struct ErrorAlertTests {
    @Test func remoteStreamingRefusalExplainsTheFix() {
        let alert = AlertContent.forError(MediaError.remoteStreamingNotAllowed, serverName: "Den")
        #expect(alert.title == "Can't Stream Away from Home")
        #expect(alert.message.contains("“Den”"))
        #expect(alert.message.contains("Plex Pass"))
        #expect(alert.retryTitle == nil, "retrying won't help; no retry button")
    }

    @Test func unreachableOffersRetry() {
        #expect(AlertContent.forError(MediaError.serverUnreachable).retryTitle == "Try Again")
    }

    /// One server refusing us is not a sign-out.
    @Test func serverAccessDeniedIsNotSignedOut() {
        let alert = AlertContent.forError(MediaError.serverAccessDenied, serverName: "Den")
        #expect(alert.title == "No Access")
        #expect(alert.message.contains("“Den”"))
        #expect(alert.retryTitle == nil)
    }

    @Test func undecodableResponseOffersNoRetry() {
        #expect(AlertContent.forError(MediaError.decoding(underlying: "x")).retryTitle == nil)
    }

}
