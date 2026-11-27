import Foundation
import PlexKit

/// The account operations the UI needs. `LiveAccountService` talks to plex.tv; tests use fakes.
public protocol AccountService: Sendable {
    func signIn() -> AsyncThrowingStream<SignInEvent, Error>
    func currentUser(token: String) async throws -> PlexUser
}

public struct LiveAccountService: AccountService {
    let api: PlexAccountAPI

    public init(client: PlexClientInfo) {
        self.api = PlexAccountAPI(client: client)
    }

    public func signIn() -> AsyncThrowingStream<SignInEvent, Error> {
        PinSignIn(api: api).events()
    }

    public func currentUser(token: String) async throws -> PlexUser {
        try await api.user(token: token)
    }
}

/// Builds the `X-Plex-*` identity for this device.
public enum ClientIdentity {
    /// - Parameters:
    ///   - deviceName: the user-visible device name (from the app target, which can ask the OS).
    ///   - version: the app's marketing version.
    public static func make(clientIdentifier: String, deviceName: String, version: String) -> PlexClientInfo {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return PlexClientInfo(
            version: version,
            clientIdentifier: clientIdentifier,
            platform: platform,
            platformVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            device: device,
            deviceName: deviceName
        )
    }

    static var platform: String {
        #if os(macOS)
        "macOS"
        #elseif os(tvOS)
        "tvOS"
        #else
        "iOS"
        #endif
    }

    static var device: String {
        #if os(macOS)
        "Mac"
        #elseif os(tvOS)
        "Apple TV"
        #else
        "iPhone"
        #endif
    }
}
