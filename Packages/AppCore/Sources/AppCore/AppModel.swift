import Foundation
import Observation
import os
import PlexKit

/// Root state shared by the macOS and tvOS apps.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable {
        case launching
        case signedOut
        case signedIn(PlexUser)
    }

    public private(set) var phase: Phase = .launching
    /// Present while the sign-in screen is showing.
    public private(set) var signIn: SignInModel?
    /// Set when saving or reading the account failed; shown as an alert.
    public var storageError: String?

    private let service: any AccountService
    private let accounts: AccountStore
    /// Where to share the session with integration tests (Debug macOS builds only); nil disables it.
    private let developerSessionDirectory: URL?

    static let logger = Logger(subsystem: PlexKit.subsystem, category: "AppCore")

    public init(service: any AccountService, accounts: AccountStore, developerSessionDirectory: URL? = nil) {
        self.service = service
        self.accounts = accounts
        self.developerSessionDirectory = developerSessionDirectory
    }

    /// Builds the live model for an app target.
    public static func live(deviceName: String, version: String) -> AppModel {
        let accounts = AccountStore(store: KeychainStore())
        let identifier: String
        do {
            identifier = try accounts.clientIdentifier()
        } catch {
            // Without a stored identifier sign-in still works for this launch.
            logger.error("Couldn't read the client identifier: \(String(describing: error), privacy: .public)")
            identifier = UUID().uuidString
        }
        let client = ClientIdentity.make(clientIdentifier: identifier, deviceName: deviceName, version: version)
        return AppModel(
            service: LiveAccountService(client: client),
            accounts: accounts,
            developerSessionDirectory: DeveloperSession.liveDirectory
        )
    }

    /// Restores the saved account, then re-checks the token with plex.tv in the background.
    public func start() async {
        guard phase == .launching else { return }  // one restore, even with several windows
        let saved: SavedAccount?
        do {
            saved = try accounts.load()
        } catch {
            Self.logger.error("Couldn't read the saved account: \(String(describing: error), privacy: .public)")
            saved = nil
        }
        guard let saved else {
            phase = .signedOut
            return
        }
        phase = .signedIn(saved.user)
        do {
            let user = try await service.currentUser(token: saved.token)
            try? accounts.save(token: saved.token, user: user)
            exportDeveloperSession(token: saved.token, user: user)
            if case .signedIn = phase { phase = .signedIn(user) }
        } catch PlexError.unauthorized {
            Self.logger.info("Saved token was rejected; signing out")
            signOut()
        } catch {
            // Offline or plex.tv unavailable: keep the saved account and carry on.
            Self.logger.info("Couldn't verify the saved account: \(String(describing: error), privacy: .public)")
        }
    }

    public func beginSignIn() {
        let model = SignInModel(service: service) { [weak self] session in
            self?.completeSignIn(session)
        }
        signIn = model
        model.start()
    }

    public func signOut() {
        signIn?.cancel()
        signIn = nil
        if let developerSessionDirectory { DeveloperSession.remove(from: developerSessionDirectory) }
        do {
            try accounts.clear()
        } catch {
            storageError = "Couldn't remove your sign-in from the Keychain."
        }
        phase = .signedOut
    }

    private func completeSignIn(_ session: AuthSession) {
        do {
            try accounts.save(session)
        } catch {
            // Still signed in for this session; it just won't survive a relaunch.
            storageError = "Signed in, but couldn't save your sign-in to the Keychain. You'll need to sign in again next time."
        }
        exportDeveloperSession(token: session.token, user: session.user)
        signIn = nil
        phase = .signedIn(session.user)
    }

    private func exportDeveloperSession(token: String, user: PlexUser) {
        guard let developerSessionDirectory, let identifier = try? accounts.clientIdentifier() else { return }
        DeveloperSession.export(
            DeveloperSession(token: token, clientIdentifier: identifier, username: user.username),
            to: developerSessionDirectory
        )
    }
}
