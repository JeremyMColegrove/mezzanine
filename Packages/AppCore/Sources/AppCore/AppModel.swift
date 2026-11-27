import DesignSystem
import Foundation
import MediaCore
import Observation
import os

/// Root state shared by the macOS and tvOS apps.
@MainActor
@Observable
public final class AppModel {
    public enum Phase: Equatable {
        case launching
        case signedOut
        case signedIn(Account)
    }

    public private(set) var phase: Phase = .launching
    /// Present while the sign-in screen is showing.
    public private(set) var signIn: SignInModel?
    /// An error to show as an alert; set to nil to dismiss.
    public var alert: AlertContent?

    /// The signed-in session. Work that awaits (e.g. re-checking the token on launch) compares
    /// against it afterwards, so a sign-out in the meantime is never undone.
    private var session: AccountSession?

    private let provider: any AccountProvider
    private let accounts: AccountStore
    /// Where to share the session with integration tests (Debug macOS builds only); nil disables it.
    private let developerSessionDirectory: URL?

    static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore")

    public init(provider: any AccountProvider, accounts: AccountStore, developerSessionDirectory: URL? = nil) {
        self.provider = provider
        self.accounts = accounts
        self.developerSessionDirectory = developerSessionDirectory
    }

    /// Restores the saved account, then re-checks it with the service in the background.
    public func start() async {
        guard phase == .launching else { return }  // one restore, even with several windows
        let saved: AccountSession?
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
        session = saved
        phase = .signedIn(saved.account)
        do {
            let account = try await provider.refresh(saved)
            // The user may have signed out, or in as someone else, while we waited.
            guard session == saved else { return }
            let refreshed = AccountSession(account: account, token: saved.token)
            session = refreshed
            try? accounts.save(refreshed)
            exportDeveloperSession(refreshed)
            phase = .signedIn(account)
        } catch MediaError.unauthorized {
            guard session == saved else { return }
            Self.logger.info("Saved sign-in was rejected; signing out")
            signOut()
        } catch {
            // Offline or the service is unavailable: keep the saved account and carry on.
            Self.logger.info("Couldn't verify the saved account: \(String(describing: error), privacy: .public)")
        }
    }

    public func beginSignIn() {
        let model = SignInModel(provider: provider) { [weak self] session in
            self?.completeSignIn(session)
        }
        signIn = model
        model.start()
    }

    public func signOut() {
        session = nil
        signIn?.cancel()
        signIn = nil
        if let developerSessionDirectory { DeveloperSession.remove(from: developerSessionDirectory) }
        do {
            try accounts.clear()
        } catch {
            alert = AlertContent(title: "Keychain Problem", message: "Couldn't remove your sign-in from the Keychain.")
        }
        phase = .signedOut
    }

    private func completeSignIn(_ session: AccountSession) {
        self.session = session
        do {
            try accounts.save(session)
        } catch {
            // Still signed in for this session; it just won't survive a relaunch.
            alert = AlertContent(title: "Keychain Problem",
                                 message: "Signed in, but couldn't save your sign-in to the Keychain. You'll need to sign in again next time.")
        }
        exportDeveloperSession(session)
        signIn = nil
        phase = .signedIn(session.account)
    }

    private func exportDeveloperSession(_ session: AccountSession) {
        guard let developerSessionDirectory, let identifier = try? accounts.clientIdentifier() else { return }
        DeveloperSession.export(
            DeveloperSession(token: session.token, clientIdentifier: identifier, username: session.account.username),
            to: developerSessionDirectory
        )
    }
}
