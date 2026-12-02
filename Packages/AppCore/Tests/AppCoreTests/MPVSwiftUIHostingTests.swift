#if os(macOS)
import AppKit
import Foundation
import MediaCore
import Observation
import PlaybackKit
import SwiftUI
import Testing
@testable import AppCore

/// MPV's layer hosted the way the Mac app's player screen hosts it (an NSViewRepresentable inside
/// a SwiftUI overlay with a fade-in, a clock ticking every 100 ms), checked by the pixels the
/// window server shows. Gifted played black in the app while a plain window showed it.
@MainActor
@Suite(.serialized, .enabled(if: LiveSync.playback, "Streams from the server: set PLEX_TEST_PLAYBACK=1 with the Debug Mac app signed in"))
struct MPVSwiftUIHostingTests {
    @Observable @MainActor final class Model {
        var layer: CALayer?
        var time = 0.0
        var showsPlayer = false
    }

    struct Screen: View {
        let model: Model
        var body: some View {
            Color.gray
                .overlay {
                    if model.showsPlayer {
                        ZStack {
                            Color.black.ignoresSafeArea()
                            Surface(layer: model.layer).ignoresSafeArea()
                            VStack {
                                Spacer()
                                Text(String(format: "%.1f", model.time)).foregroundStyle(.white)
                                    .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: model.showsPlayer)
        }
    }

    /// A copy of the app's `VideoSurface`.
    struct Surface: NSViewRepresentable {
        let layer: CALayer?
        func makeNSView(context: Context) -> HostView {
            let view = HostView()
            view.videoLayer = layer
            return view
        }
        func updateNSView(_ view: HostView, context: Context) { view.videoLayer = layer }

        final class HostView: NSView {
            var videoLayer: CALayer? {
                didSet {
                    guard videoLayer !== oldValue else { return }
                    oldValue?.removeFromSuperlayer()
                    if let videoLayer { layer?.addSublayer(videoLayer) }
                    relayout()
                }
            }
            override init(frame: NSRect) {
                super.init(frame: frame)
                wantsLayer = true
                layer?.backgroundColor = NSColor.black.cgColor
            }
            required init?(coder: NSCoder) { fatalError() }
            override func layout() { super.layout(); relayout() }
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); relayout() }
            private func relayout() {
                guard let videoLayer else { return }
                VideoLayout.apply(videoLayer, bounds: bounds, scale: window?.backingScaleFactor ?? 2)
            }
        }
    }

    /// Reads from the live server, never writes: progress reports and watch state are dropped.
    final class ReadOnlyBackend: MediaServerBackend, @unchecked Sendable {
        let live: any MediaServerBackend
        init(_ live: any MediaServerBackend) { self.live = live }
        var serverID: String { live.serverID }
        func libraries() async throws -> [Library] { try await live.libraries() }
        func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error> {
            live.items(in: library, type: type, updatedSince: updatedSince)
        }
        func itemCount(in library: Library, type: ItemType?) async throws -> Int { try await live.itemCount(in: library, type: type) }
        func item(_ id: ItemID) async throws -> MediaItemDetail { try await live.item(id) }
        func children(of id: ItemID) async throws -> [MediaItem] { try await live.children(of: id) }
        func imageURL(for image: ImageRef, width: Int, height: Int) -> URL? { live.imageURL(for: image, width: width, height: height) }
        func playbackSource(for part: MediaPart) async throws -> PlaybackSource { try await live.playbackSource(for: part) }
        func subtitleURL(for stream: MediaStream) -> URL? { live.subtitleURL(for: stream) }
        func reportProgress(_ progress: PlaybackProgress) async throws {}
        func markWatched(_ id: ItemID, watched: Bool) async throws {}
        func previewThumbnails(for part: MediaPart) async throws -> PreviewThumbnails? { try await live.previewThumbnails(for: part) }
        func transcodedSource(_ request: TranscodeRequest) async throws -> PlaybackSource { try await live.transcodedSource(request) }
        func stopTranscode(_ source: PlaybackSource) async { await live.stopTranscode(source) }
    }

    /// The app's whole path: `PlaybackSession` plans, opens MPV, applies tracks and offsets.
    @Test func showsPixelsThroughThePlaybackSession() async throws {
        let backend = ReadOnlyBackend(try await NativePlaybackIntegrationTests.backend())
        let detail = try await backend.item(ItemID(serverID: backend.serverID, key: ProcessInfo.processInfo.environment["MPV_CASE"] ?? "3823"))
        let model = Model()
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 960, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(model: model))
        window.orderFrontRegardless()
        let session = PlaybackSession(backend: backend, environment: .conservative(platform: .current)) { engine in
            guard engine == .mpv else { throw PlaybackError.unsupported("MPV only in this test") }
            return try MPVEngine(videoLayer: MPVEngine.makeVideoLayer(), volume: 0, logLevel: ProcessInfo.processInfo.environment["MPV_LOG"] ?? "v")
        }
        defer {
            session.player?.stop()
            window.close()
        }
        model.showsPlayer = true
        // As the app: the view gets the layer once the session has opened the file.
        try await session.start(detail, startAt: Double(ProcessInfo.processInfo.environment["MPV_START"] ?? "600") ?? 600)
        model.layer = session.player?.videoLayer
        // As the Mac window: shaped like the movie.
        let aspect = try #require(session.videoAspectRatio)
        window.setContentSize(CGSize(width: 960, height: (960 / aspect).rounded()))
        for step in 1...70 {
            try await Task.sleep(for: .milliseconds(100))
            model.time = session.currentTime
            // Full screen and back: the window changes shape mid-play.
            if step == 35 { window.setContentSize(CGSize(width: 1200, height: (1200 / aspect).rounded())) }
            if step % 10 == 0, let image = WindowCapture.image(of: window) {
                print("== session t+\(step / 10)s at \(String(format: "%.1f", session.currentTime)) state \(session.state): \(WindowCapture.describe(image))")
                if step == 30 || step == 70 {
                    let url = URL(filePath: NSTemporaryDirectory()).appending(path: "mpv-session-\(step).png")
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
                    print("   saved \(url.path)")
                }
            }
        }
        let layer = try #require(session.player?.videoLayer as? CAMetalLayer)
        let bounds = window.contentView?.bounds ?? .zero
        print("   layer frame \(layer.frame) in \(bounds), drawable \(layer.drawableSize)")
        #expect(abs(layer.drawableSize.width / layer.drawableSize.height - aspect) < 0.01, "layer has the movie's shape")
        #expect(abs(layer.frame.width - bounds.width) < 1 && abs(layer.frame.height - bounds.height) < 1, "fills the window")
        let log = session.player?.engineLog ?? []
        let windowSizes = log.filter { $0.contains("Window size:") }
        print("   mpv: \(windowSizes)")
        #expect(!windowSizes.isEmpty && !windowSizes.contains { $0.contains("1x1") }, "mpv set its output up for the laid-out layer")
        for line in session.player?.diagnostics ?? [] { print("   \(line.label): \(line.value)") }
    }

    @Test func showsPixelsInsideSwiftUI() async throws {
        let backend = try await NativePlaybackIntegrationTests.backend()
        let detail = try await backend.item(ItemID(serverID: backend.serverID, key: ProcessInfo.processInfo.environment["MPV_CASE"] ?? "3823"))
        let part = try #require(detail.item.media.first?.parts.first)
        let source = try await backend.playbackSource(for: part)

        let model = Model()
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 960, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Screen(model: model))
        window.orderFrontRegardless()
        let layer = MPVEngine.makeVideoLayer()
        let engine = try MPVEngine(videoLayer: layer, volume: 0)
        defer {
            engine.stop()
            window.close()
        }
        model.showsPlayer = true
        try await engine.load(PlayerSource(source: source), startAt: 600)
        model.layer = layer   // the app hands the layer over once loading finishes
        engine.play()
        for step in 1...70 {
            try await Task.sleep(for: .milliseconds(100))
            model.time = engine.currentTime
            if step % 10 == 0, let image = WindowCapture.image(of: window) {
                print("== t+\(step / 10)s at \(String(format: "%.1f", engine.currentTime)): \(WindowCapture.describe(image)) layer frame \(layer.frame) super \(layer.superlayer != nil) hidden \(layer.isHidden) opacity \(layer.opacity)")
                if step == 70 {
                    let url = URL(filePath: NSTemporaryDirectory()).appending(path: "mpv-swiftui.png")
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
                    print("   saved \(url.path)")
                }
            }
        }
    }
}
#endif
