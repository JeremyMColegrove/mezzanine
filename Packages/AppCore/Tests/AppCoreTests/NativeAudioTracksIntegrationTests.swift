#if os(macOS)
import AppKit
import AVFoundation
import Foundation
import MediaCore
@testable import PlaybackKit
import PlexKit
import Testing
@testable import AppCore

/// Every audio track of a Dolby demo with several (TrueHD 7.1 Atmos, AC3 5.1 ×n) plays sound on
/// the native engine: switching to each one, the audio renderer keeps going. Read-only.
@MainActor
@Suite(.serialized, .enabled(if: LiveSync.playback, "Streams from the server: set PLEX_TEST_PLAYBACK=1 with the Debug Mac app signed in"))
struct NativeAudioTracksIntegrationTests {
    @Test(arguments: ["Leviathan"])
    func everyAudioTrackPlays(_ title: String) async throws {
        let backend = try await NativePlaybackIntegrationTests.backend()
        var found: MediaItem?
        for library in try await backend.libraries() where found == nil {
            for try await page in backend.items(in: library) {
                if let item = page.first(where: { $0.title.localizedCaseInsensitiveContains(title) }) { found = item; break }
            }
        }
        let item = try #require(found, "no item titled \(title)")
        let detail = try await backend.item(item.id)
        let version = try #require(detail.item.media.first)
        let part = try #require(version.parts.first)
        print("\(item.title) key \(item.id.key) container \(version.container ?? "?")")
        let plexAudio = part.streams.filter { $0.kind == .audio }
        for stream in plexAudio {
            print("  plex audio index \(stream.index.map(String.init) ?? "-") \(stream.codec ?? "?") \(stream.channels ?? 0)ch \(stream.displayTitle ?? "")")
        }
        let plan = PlaybackPlanner.plan(MediaFacts(version: version, part: part), environment: NativePlaybackIntegrationTests.environment)
        #expect(plan.engine == .native)

        let source = try await backend.playbackSource(for: part)
        let engine = NativeEngine(muted: true)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 960, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.wantsLayer = true
        engine.displayLayer.frame = window.contentView?.bounds ?? .zero
        window.contentView?.layer?.addSublayer(engine.displayLayer)
        window.orderFrontRegardless()
        defer {
            engine.stop()
            window.close()
        }
        try await engine.load(PlayerSource(source: source, plan: plan), startAt: 5)
        for track in engine.availableAudioTracks {
            print("  engine track \(track.id.rawValue) \(track.codec ?? "?") \(track.title ?? "")")
        }
        engine.play()
        for track in engine.availableAudioTracks {
            engine.selectAudioTrack(track.id)
            let start = engine.currentTime
            try await waitUntil("plays 3 s on \(track.id.rawValue)", timeout: 40) { engine.currentTime >= start + 3 }
            let renderer = engine.audioRenderer
            let queued = engine.diagnostics.first { $0.label == "Queued" }?.value ?? "?"
            print("  \(track.id.rawValue) \(track.codec ?? "?"): renderer status \(renderer.status.rawValue) error \(renderer.error.map { "\($0)" } ?? "none") | \(queued)")
            #expect(renderer.status != .failed, "\(track.id.rawValue): \(renderer.error.map { "\($0)" } ?? "")")
        }
    }
}
#endif
