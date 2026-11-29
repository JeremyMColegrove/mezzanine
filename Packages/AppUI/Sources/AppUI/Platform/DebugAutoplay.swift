import AppCore
import MediaCore
import SwiftUI
#if os(macOS) && DEBUG
import AppKit
#endif

/// Debug Mac builds only: plays an item on launch and saves the player diagnostics, so playback can
/// be checked in the real app without clicking through it. Set in the launch environment:
/// - `STREAMARR_AUTOPLAY=<ratingKey>@<seconds>`: plays that item (on the first owned server) from there.
/// - `STREAMARR_AUTOPLAY_SECONDS=<n>` (default 12): saves diagnostics after n seconds, then quits.
/// - `STREAMARR_AUTOPLAY_FULLSCREEN=1`: full screen first.
/// - `STREAMARR_AUTOPLAY_FULLSCREEN_AFTER=<n>`: toggles full screen n seconds into playback instead.
/// - `STREAMARR_AUTOPLAY_DETAIL=1`: opens the item's page first and plays from there (as a person would).
/// The player reports progress to the server as usual.
enum DebugAutoplay {
    @MainActor
    static func run(_ library: LibraryModel, openItem: (ItemID) -> Void) async {
        #if os(macOS) && DEBUG
        let env = ProcessInfo.processInfo.environment
        guard let spec = env["STREAMARR_AUTOPLAY"] else { return }
        let parts = spec.split(separator: "@")
        let key = String(parts[0])
        let start = parts.count > 1 ? TimeInterval(parts[1]) : nil
        let seconds = env["STREAMARR_AUTOPLAY_SECONDS"].flatMap(Double.init) ?? 12

        // Wait for a server to connect.
        var server: LibraryModel.Server?
        for _ in 0..<300 {
            server = library.servers.first { server in
                if case .online = server.status { server.owned } else { false }
            }
            if server != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let server else { return }
        if env["STREAMARR_AUTOPLAY_FULLSCREEN"] != nil, let window = NSApp.windows.first(where: { $0.isVisible }) {
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            try? await Task.sleep(for: .seconds(2))
        }
        let item = ItemID(serverID: server.id, key: key)
        if env["STREAMARR_AUTOPLAY_DETAIL"] != nil {
            openItem(item)
            try? await Task.sleep(for: .seconds(3))
        }
        library.play(PlayRequest(item: item, startAt: start))
        if let after = env["STREAMARR_AUTOPLAY_FULLSCREEN_AFTER"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(after))
            NSApp.windows.first(where: { $0.isVisible })?.toggleFullScreen(nil)
        }
        try? await Task.sleep(for: .seconds(seconds))
        _ = try? library.nowPlaying?.saveDiagnostics()
        NSApp.terminate(nil)
        #endif
    }
}
