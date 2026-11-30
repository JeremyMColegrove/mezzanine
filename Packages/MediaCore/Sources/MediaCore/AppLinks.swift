import Foundation

/// A link into the app (`mezzanine://…`): what Top Shelf items open. The app and its Top Shelf
/// extension both use this type, so the two can't disagree on the format.
public enum AppLink: Equatable, Sendable {
    /// Plays the item straight away (resuming where it was left).
    case play(ItemID)
    /// Opens the item's page.
    case show(ItemID)

    public static let scheme = "mezzanine"

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        let id: ItemID
        switch self {
        case let .play(item): components.host = "play"; id = item
        case let .show(item): components.host = "item"; id = item
        }
        components.queryItems = [URLQueryItem(name: "server", value: id.serverID), URLQueryItem(name: "key", value: id.key)]
        // URLComponents always yields a URL for a scheme, host and query.
        return components.url ?? URL(fileURLWithPath: "/")
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let server = components.queryItems?.first(where: { $0.name == "server" })?.value, !server.isEmpty,
              let key = components.queryItems?.first(where: { $0.name == "key" })?.value, !key.isEmpty else { return nil }
        let id = ItemID(serverID: server, key: key)
        switch components.host?.lowercased() {
        case "play": self = .play(id)
        case "item": self = .show(id)
        default: return nil
        }
    }
}

/// What the Apple TV Top Shelf shows when Mezzanine is in the top row: the Home screen's Continue
/// Watching and Up Next, written by the app into the shared app-group container and read by the
/// Top Shelf extension (which has no network access to the servers of its own). Artwork is saved
/// beside it as files, so no server address or token is ever written there.
public struct TopShelfSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let id: ItemID
        public let title: String
        /// The JPEG's file name in the snapshot's folder.
        public let image: String?
        /// 0…1 for an item in progress.
        public let progress: Double?

        public init(id: ItemID, title: String, image: String?, progress: Double?) {
            self.id = id
            self.title = title
            self.image = image
            self.progress = progress
        }
    }

    public struct Section: Codable, Equatable, Sendable {
        public let title: String
        public let items: [Item]

        public init(title: String, items: [Item]) {
            self.title = title
            self.items = items
        }
    }

    public let sections: [Section]

    public init(sections: [Section]) {
        self.sections = sections
    }

    /// The Info.plist key both targets carry with the app group's identifier.
    public static let appGroupInfoKey = "MezzanineAppGroup"
    public static let fileName = "TopShelf.json"
    public static let folderName = "TopShelf"

    /// The shared folder, when this build is signed into the app group (Apple TV builds only).
    public static func folder(bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String, !group.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return container.appendingPathComponent("Library/Caches/\(folderName)", isDirectory: true)
    }

    public static func read(from folder: URL) -> TopShelfSnapshot? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }
}
