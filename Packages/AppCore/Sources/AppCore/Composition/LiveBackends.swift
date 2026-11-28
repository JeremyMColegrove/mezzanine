import Foundation
import LibraryStore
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
        let settings = AppSettings(store: UserDefaultsSettingsStore())
        return AppModel(
            provider: PlexAccountProvider(client: client, allowInsecureConnections: settings.allowInsecureConnections),
            accounts: accounts,
            developerSessionDirectory: DeveloperSession.liveDirectory,
            settings: settings,
            makeStore: {
                // Caches: disposable (tvOS may purge it); a lost cache costs one full sync.
                guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
                do {
                    return try LibraryStore.open(at: caches.appendingPathComponent("LibraryCache/library.sqlite"))
                } catch {
                    logger.error("Couldn't open the library cache: \(String(describing: error), privacy: .public)")
                    return nil
                }
            }
        )
    }
}
