import Foundation

/// Identifies this app to Plex. Sent as `X-Plex-*` headers on every request.
public struct PlexClientInfo: Sendable, Equatable {
    public var product: String
    public var version: String
    /// Generated once per installation and stored. Plex ties PINs to it: a PIN can only be
    /// polled with the client identifier that created it.
    public var clientIdentifier: String
    public var platform: String
    public var platformVersion: String
    public var device: String
    public var deviceName: String

    public init(
        product: String = "Streamarr",
        version: String,
        clientIdentifier: String,
        platform: String,
        platformVersion: String,
        device: String,
        deviceName: String
    ) {
        self.product = product
        self.version = version
        self.clientIdentifier = clientIdentifier
        self.platform = platform
        self.platformVersion = platformVersion
        self.device = device
        self.deviceName = deviceName
    }

    func headers(token: String?) -> [String: String] {
        var headers = [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Platform": platform,
            "X-Plex-Platform-Version": platformVersion,
            "X-Plex-Device": device,
            "X-Plex-Device-Name": deviceName,
        ]
        if let token { headers["X-Plex-Token"] = token }
        return headers
    }
}
