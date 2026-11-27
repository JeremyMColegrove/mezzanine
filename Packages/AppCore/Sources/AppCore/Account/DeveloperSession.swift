import Foundation
import MediaCore
import os

/// Shares the signed-in account with the integration tests, in Debug builds on macOS only.
///
/// Tests can't read the app's Keychain item without a permission prompt (repeated after every
/// rebuild), so after sign-in the Debug app also writes the token to
/// `~/Library/Application Support/StreamarrDev/session.json` with owner-only permissions.
/// Release builds never write it. The Debug entitlements grant the sandbox access to that folder only.
///
/// File format (read by the backends' integration tests):
/// `{"token": "...", "clientIdentifier": "...", "username": "..."}`
public struct DeveloperSession: Codable, Equatable, Sendable {
    public let token: String
    public let clientIdentifier: String
    public let username: String

    static let folderName = "StreamarrDev"
    static let fileName = "session.json"
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore.DeveloperSession")

    /// The folder in the user's real home, even inside the app sandbox (where `homeDirectory` points
    /// into the container).
    static var defaultDirectory: URL? {
        guard let entry = getpwuid(getuid()), let home = entry.pointee.pw_dir else { return nil }
        return URL(fileURLWithPath: String(cString: home))
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Writes the session file, replacing any previous one.
    static func write(_ session: DeveloperSession, to directory: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Also tighten a folder that already existed: the token file is briefly at default
        // permissions while it is written atomically, so the folder is what protects it.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let file = directory.appendingPathComponent(fileName)
        let data = try JSONEncoder().encode(session)
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func remove(from directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
    }

    /// The exporter the live app uses: active only in Debug builds on macOS.
    static var liveDirectory: URL? {
        #if DEBUG && os(macOS)
        defaultDirectory
        #else
        nil
        #endif
    }

    /// Best effort: a failure only affects the integration tests, never the app.
    static func export(_ session: DeveloperSession, to directory: URL?) {
        guard let directory else { return }
        do {
            try write(session, to: directory)
        } catch {
            logger.error("Couldn't write the developer session: \(String(describing: error), privacy: .public)")
        }
    }
}
