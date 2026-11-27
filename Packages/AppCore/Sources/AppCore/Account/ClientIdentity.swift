import Foundation
import MediaCore

/// Builds this device's identity, which every backend sends with its requests.
public enum ClientIdentity {
    /// - Parameters:
    ///   - deviceName: the user-visible device name (from the app target, which can ask the OS).
    ///   - version: the app's marketing version.
    public static func make(clientIdentifier: String, deviceName: String, version: String) -> ClientInfo {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return ClientInfo(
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
