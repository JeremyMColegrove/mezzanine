import Foundation

/// Every failure PlexKit reports. Other modules switch on these; they never see URLError or HTTP codes.
public enum PlexError: Error, Equatable, Sendable {
    /// The token is missing, invalid or revoked (HTTP 401).
    case unauthorized
    /// No connection could be made: offline, wrong address, timeout, TLS failure.
    case serverUnreachable
    /// The server refused remote playback because neither side has the required Plex subscription.
    case remoteStreamingNotAllowed
    /// The resource does not exist, or (for sign-in PINs) it has expired (HTTP 404).
    case notFound
    /// The response did not have the shape we expected.
    case decoding(underlying: String)
    /// Any other unsuccessful HTTP status.
    case http(status: Int)
}

extension PlexError {
    static func from(status: Int) -> PlexError? {
        switch status {
        case 200..<300: nil
        case 401: .unauthorized
        case 404: .notFound
        default: .http(status: status)
        }
    }

    static func from(_ error: Error) -> Error {
        if error is PlexError || error is CancellationError { return error }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? CancellationError() : PlexError.serverUnreachable
        }
        if error is DecodingError { return PlexError.decoding(underlying: String(describing: error)) }
        return error
    }
}
