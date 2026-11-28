/// Every failure a backend reports. Other modules switch on these; they never see URLError,
/// HTTP status codes or a backend's own error types.
public enum MediaError: Error, Equatable, Sendable {
    /// The account sign-in is missing, invalid or revoked. The user must sign in again.
    case unauthorized
    /// One server refused our credential (for example, its owner stopped sharing it). The account
    /// itself may still be fine, and other servers keep working.
    case serverAccessDenied
    /// No connection could be made: offline, wrong address, timeout, TLS failure.
    case serverUnreachable
    /// The server refused playback away from its own network (a subscription requirement).
    case remoteStreamingNotAllowed
    /// The resource does not exist, or (for sign-in codes) it has expired.
    case notFound
    /// The response did not have the shape we expected.
    case decoding(underlying: String)
    /// A household member's PIN was wrong (switching users).
    case wrongPIN
    /// The backend doesn't offer this (e.g. household users on a backend without them).
    case unsupported
    /// Any other unsuccessful HTTP status.
    case http(status: Int)
}
