import Foundation
import MediaCore
import os
import PlexKit

// The composition root: the only AppCore file that names a concrete backend. Adding a backend
// (e.g. Jellyfin) means adding its provider here; everything else in AppCore uses MediaCore's
// `AccountProvider` and `MediaServerBackend`.

public extension AppModel {
    /// Builds the live model for an app target.
    static func live(deviceName: String, version: String) -> AppModel {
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
            provider: PlexAccountProvider(client: client),
            accounts: accounts,
            developerSessionDirectory: DeveloperSession.liveDirectory
        )
    }
}
