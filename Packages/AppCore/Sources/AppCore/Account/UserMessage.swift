import Foundation
import PlexKit

/// Turns errors into sentences for the UI.
enum UserMessage {
    static func `for`(_ error: Error) -> String {
        guard let plexError = error as? PlexError else {
            return "Something went wrong. Please try again."
        }
        switch plexError {
        case .serverUnreachable:
            return "Couldn't reach Plex. Check your internet connection and try again."
        case .unauthorized:
            return "Plex didn't accept the sign-in. Please try again."
        case .remoteStreamingNotAllowed:
            return "This server doesn't allow streaming outside its home network without a Plex Pass."
        case .notFound:
            return "Plex couldn't find what we asked for. Please try again."
        case .decoding:
            return "Plex sent a response this version of Streamarr doesn't understand."
        case let .http(status):
            return "Plex returned an error (\(status)). Please try again."
        }
    }
}
