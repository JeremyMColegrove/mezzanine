import DesignSystem
import Foundation
import MediaCore

/// Turns errors into words for the UI. One table, used by both inline messages and alerts.
enum UserMessage {
    /// A sentence for inline display (e.g. the sign-in screen). `service` names who we were talking to.
    static func `for`(_ error: Error, service: String = "the server") -> String {
        alert(for: error, service: service).message
    }

    /// - Parameters:
    ///   - serverName: personalises server-specific messages.
    ///   - service: who we were talking to, for account-level failures (e.g. "Plex").
    static func alert(for error: Error, serverName: String? = nil, service: String = "the server") -> AlertContent {
        let server = serverName.map { "“\($0)”" } ?? "This server"
        if let rejection = error as? PlaylistRejection { return alert(for: rejection) }
        guard let error = error as? MediaError else {
            return AlertContent(title: "Something Went Wrong", message: "Something went wrong. Please try again.", retryTitle: "Try Again")
        }
        switch error {
        case .remoteStreamingNotAllowed:
            return AlertContent(
                title: "Can't Stream Away from Home",
                message: "\(server) only allows playback on its own network. To watch remotely, the server owner needs Plex Pass, or you need a Remote Watch Pass. Music and playback at home still work."
            )
        case .serverUnreachable:
            return AlertContent(title: "Server Unavailable",
                                message: "Couldn't reach \(serverName.map { "“\($0)”" } ?? service). Check your internet connection and try again.",
                                retryTitle: "Try Again")
        case .unauthorized:
            return AlertContent(title: "Signed Out", message: "Your sign-in is no longer accepted. Sign in again to continue.")
        case .serverAccessDenied:
            return AlertContent(title: "No Access",
                                message: "\(server) no longer accepts your account. Its owner may have stopped sharing it. Your other servers still work.")
        case .notFound:
            return AlertContent(title: "Not Found", message: "This item is no longer on the server.")
        case .decoding:
            // Retrying gets the same response.
            return AlertContent(title: "Unexpected Response",
                                message: "The server sent a response this version of Mezzanine doesn't understand.")
        case .wrongPIN:
            return AlertContent(title: "Wrong PIN", message: "That PIN isn't right. Try again.")
        case .unsupported:
            return AlertContent(title: "Not Available", message: "\(service) doesn't support this.")
        case let .http(status):
            return AlertContent(title: "Something Went Wrong", message: "The server returned an error (\(status)). Please try again.",
                                retryTitle: "Try Again")
        }
    }

    /// Playlist edits refused before reaching the server. The UI should mostly not offer these.
    static func alert(for rejection: PlaylistRejection) -> AlertContent {
        switch rejection {
        case .smartPlaylist:
            AlertContent(title: "Smart Playlist", message: "This playlist fills itself from your library, so its songs can't be added, moved or removed here.")
        case let .wrongKind(type):
            AlertContent(title: "Can't Add This",
                         message: [.track, .album, .artist].contains(type)
                             ? "Music can only go in a music playlist."
                             : "Movies and episodes can only go in a video playlist.")
        case .otherServer:
            AlertContent(title: "Can't Add This", message: "A playlist can only hold items from its own server.")
        case .emptyTitle:
            AlertContent(title: "Name Needed", message: "Give the playlist a name.")
        case .noItems:
            AlertContent(title: "Nothing to Add", message: "There's nothing here to add to the playlist.")
        }
    }
}

public extension AlertContent {
    /// The standard alert for an error from a backend or elsewhere.
    static func forError(_ error: Error, serverName: String? = nil) -> AlertContent {
        UserMessage.alert(for: error, serverName: serverName)
    }
}
