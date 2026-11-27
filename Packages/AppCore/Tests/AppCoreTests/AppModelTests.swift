import Foundation
import PlexKit
import Testing
@testable import AppCore

@MainActor
@Suite struct AppModelTests {
    func model(saved: Bool, currentUser: Result<PlexUser, PlexError> = .success(.sample)) throws -> (AppModel, FakeAccountService, AccountStore) {
        let accounts = AccountStore(store: InMemorySecureStore())
        if saved { try accounts.save(AuthSession(token: "saved-token", user: .sample)) }
        let service = FakeAccountService(currentUser: currentUser)
        return (AppModel(service: service, accounts: accounts), service, accounts)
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
        let (app, _, accounts) = try model(saved: true, currentUser: .success(.renamed))
        await app.start()
        #expect(app.phase == .signedIn(.renamed))
        #expect(try accounts.load()?.user == .renamed)
    }

    @Test func rejectedTokenSignsOut() async throws {
        let (app, _, accounts) = try model(saved: true, currentUser: .failure(.unauthorized))
        await app.start()
        #expect(app.phase == .signedOut)
        #expect(try accounts.load() == nil)
    }

    @Test func offlineKeepsSavedAccount() async throws {
        let (app, _, accounts) = try model(saved: true, currentUser: .failure(.serverUnreachable))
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
        #expect(await eventually { if case .waiting(code: "V8XB", _) = signIn.state { true } else { false } })

        service.continuation.yield(.signedIn(AuthSession(token: "new-token", user: .sample)))
        #expect(await eventually { app.phase == .signedIn(.sample) })
        #expect(app.signIn == nil)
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
        let service = FakeAccountService()
        let signIn = SignInModel(service: service) { _ in }
        signIn.start()
        service.continuation.finish(throwing: PlexError.serverUnreachable)
        #expect(await eventually { if case .failed = signIn.state { true } else { false } })
        if case let .failed(message) = signIn.state {
            #expect(message.contains("internet"))
        }
    }

    @Test func linkConstantsComeFromPlexKit() {
        #expect(SignInModel.linkDisplayText == "plex.tv/link")
    }
}

@Suite struct ClientIdentityTests {
    @Test func identityDescribesThisPlatform() {
        let info = ClientIdentity.make(clientIdentifier: "id", deviceName: "Den Mac", version: "0.1.0")
        #expect(info.product == "Streamarr")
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
        FileManager.default.temporaryDirectory.appendingPathComponent("streamarr-devsession-\(UUID().uuidString)")
    }

    @Test func signInWritesSessionAndSignOutRemovesIt() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = AccountStore(store: InMemorySecureStore())
        let service = FakeAccountService()
        let app = AppModel(service: service, accounts: accounts, developerSessionDirectory: directory)
        await app.start()
        app.beginSignIn()
        service.continuation.yield(.signedIn(AuthSession(token: "dev-token", user: .sample)))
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
        try accounts.save(AuthSession(token: "saved-token", user: .sample))
        let app = AppModel(service: FakeAccountService(), accounts: accounts, developerSessionDirectory: directory)
        await app.start()
        let data = try Data(contentsOf: directory.appendingPathComponent("session.json"))
        #expect(try JSONDecoder().decode(DeveloperSession.self, from: data).token == "saved-token")
    }

    @Test func disabledByDefault() async throws {
        // AppModel without a directory (tests, previews, Release) never writes a file.
        let app = AppModel(service: FakeAccountService(), accounts: AccountStore(store: InMemorySecureStore()))
        await app.start()
        #expect(app.phase == .signedOut)
    }

    @Test func defaultDirectoryIsInRealHome() throws {
        let directory = try #require(DeveloperSession.defaultDirectory)
        #expect(directory.path.hasSuffix("Library/Application Support/StreamarrDev"))
        #expect(!directory.path.contains("/Containers/"))
    }
}
