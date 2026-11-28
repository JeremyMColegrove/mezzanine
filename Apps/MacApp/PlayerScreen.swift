import AppCore
import AppKit
import DesignSystem
import MediaCore
import SwiftUI

/// The player, over the whole window. Keyboard: space play/pause, ←/→ 10 s (⇧ 60 s), `s` and `a`
/// cycle subtitles and audio, `f` full screen, `i` stats, `d` saves diagnostics (Debug builds), Esc
/// leaves full screen, then the player.
struct PlayerScreen: View {
    @Bindable var model: PlayerModel
    @State private var controlsVisible = true
    @State private var lastActivity = Date()
    @State private var scrubTime: TimeInterval?
    @State private var showsOptions = false
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(layer: model.videoLayer) { model.videoLayerAttached() }
                .ignoresSafeArea()
                .accessibilityHidden(true)
            WindowAspectLock(aspectRatio: model.videoAspectRatio)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)

            if !model.subtitlePictures.isEmpty {
                SubtitleImagesOverlay(images: model.subtitlePictures, aspectRatio: model.videoAspectRatio)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if let text = model.subtitleText {
                VStack {
                    Spacer()
                    SubtitleOverlay(text: text)
                        .padding(.bottom, controlsVisible ? 130 : 48)
                        .animation(.easeOut(duration: 0.2), value: controlsVisible)
                }
            }

            if model.isBuffering, !model.isFailed {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large).tint(.white)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let detail = model.bufferingDetail {
                            Text(detail)
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.8))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.black.opacity(0.5), in: Capsule())
                        }
                    }
                }
            }

            if case let .failed(alert) = model.phase {
                FailureView(alert: alert, retry: model.retry, close: model.close)
            }

            if model.showsStats {
                TimelineView(.periodic(from: .now, by: 1)) { _ in StatsOverlay(lines: model.stats) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(24)
            }

            prompts

            if controlsVisible || !model.isPlaying {
                ControlsOverlay(model: model, scrubTime: $scrubTime, showsOptions: $showsOptions, activity: noteActivity)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onContinuousHover { _ in noteActivity() }
        .onKeyPress(keys: [.space, .leftArrow, .rightArrow, .escape]) { press in handle(press) }
        .onKeyPress(characters: CharacterSet(charactersIn: "safidSAFID")) { press in handle(press) }
        .task(id: lastActivity) {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, model.isPlaying, !showsOptions, scrubTime == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    @ViewBuilder
    private var prompts: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if let next = model.nextUp {
                    NextUpCard(item: next, play: model.playNext, dismiss: model.dismissNextUp)
                } else if let skip = model.skipTitle {
                    Button(skip) { model.skip() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.return, modifiers: [])
                }
            }
            .padding(.trailing, 40)
            .padding(.bottom, controlsVisible ? 140 : 48)
        }
    }

    private func noteActivity() {
        lastActivity = Date()
        if !controlsVisible { withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true } }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        noteActivity()
        let seekStep: TimeInterval = press.modifiers.contains(.shift) ? 60 : 10
        switch press.key {
        case .space: model.togglePlayPause()
        case .leftArrow: model.seek(by: -seekStep)
        case .rightArrow: model.seek(by: seekStep)
        case .escape:
            if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else {
                model.close()
            }
        default:
            switch press.characters.lowercased() {
            case "s": model.cycleSubtitles()
            case "a": model.cycleAudio()
            case "f": NSApp.keyWindow?.toggleFullScreen(nil)
            case "i": model.showsStats.toggle()
            case "d": saveDiagnostics()
            default: return .ignored
            }
        }
        return .handled
    }
}

// MARK: Window shape

/// While the player is open in a window, the window takes the movie's shape and keeps it when
/// resized, so the picture fills it with no bars (owner, 2026-11-28). Full screen is left alone
/// (bars where the screen's shape differs). On close the window keeps its shape, only unlocked
/// (owner: snapping back to the old size was jarring).
private struct WindowAspectLock: NSViewRepresentable {
    let aspectRatio: Double?

    func makeNSView(context: Context) -> LockView { LockView() }

    func updateNSView(_ view: LockView, context: Context) {
        view.aspectRatio = aspectRatio
    }

    static func dismantleNSView(_ view: LockView, coordinator: ()) {
        view.release()
    }

    final class LockView: NSView {
        var aspectRatio: Double? {
            didSet { if aspectRatio != oldValue { apply(reshape: true) } }
        }
        private weak var lockedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window !== lockedWindow else { return }
            release()
            lockedWindow = window
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.unlock() }
                },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply(reshape: true) }
                },
            ]
            apply(reshape: true)
        }

        /// Locks the window to the movie's shape; `reshape` also resizes it now (same area-ish:
        /// keeps the width unless the height wouldn't fit the screen).
        private func apply(reshape: Bool) {
            guard let window = lockedWindow, let aspectRatio, aspectRatio > 0,
                  !window.styleMask.contains(.fullScreen) else { return }
            window.contentAspectRatio = NSSize(width: aspectRatio, height: 1)
            guard reshape else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            var size = NSSize(width: content.width, height: (content.width / aspectRatio).rounded())
            if let visible = window.screen?.visibleFrame {
                let chrome = window.frame.height - content.height
                let maxHeight = visible.height - chrome
                if size.height > maxHeight {
                    size = NSSize(width: (maxHeight * aspectRatio).rounded(), height: maxHeight)
                }
            }
            var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
            frame.origin.y = window.frame.maxY - frame.height   // keep the top edge where it was
            if let visible = window.screen?.visibleFrame, frame.minY < visible.minY { frame.origin.y = visible.minY }
            window.setFrame(frame, display: true, animate: true)
        }

        private func unlock() {
            // Setting resize increments clears an aspect-ratio lock.
            lockedWindow?.contentResizeIncrements = NSSize(width: 1, height: 1)
        }

        /// The player closed: the window keeps its size, free to resize to any shape again.
        func release() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            unlock()
            lockedWindow = nil
        }
    }
}

/// Debug builds: `d` saves the window as the screen shows it, the stats and the engine's log to
/// ~/Library/Application Support/StreamarrDev/player-diagnostics/<time>/ (for diagnosing playback).
extension PlayerScreen {
    func saveDiagnostics() {
        guard PlayerModel.diagnosticsDirectory != nil, let window = NSApp.keyWindow else { return }
        var files: [String: Data] = [:]
        if let image = WindowCapture.image(of: window),
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            files["window.png"] = png
        }
        do {
            if let folder = try model.saveDiagnostics(extraFiles: files) {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
        } catch {
            NSSound.beep()
        }
    }
}

/// The window server's picture of one of the app's own windows (no permission needed for a
/// process's own windows). `CGWindowListCreateImage` is obsoleted in Swift, so it's looked up at
/// run time; Debug diagnostics only.
enum WindowCapture {
    private typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    @MainActor static func image(of window: NSWindow) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        // kCGWindowListOptionIncludingWindow = 8, kCGWindowImageBoundsIgnoreFraming = 1
        return create(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()
    }
}

private extension PlayerModel {
    var isFailed: Bool { if case .failed = phase { true } else { false } }
}

// MARK: Video

/// Hosts the engine's layer (AVPlayerLayer, MPV's Metal layer, the native display layer) and
/// keeps it sized to the view.
private struct VideoSurface: NSViewRepresentable {
    let layer: CALayer?
    let attached: () -> Void

    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        view.attached = attached
        view.videoLayer = layer
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        view.attached = attached
        view.videoLayer = layer
    }

    final class HostView: NSView {
        var attached: () -> Void = {}
        var videoLayer: CALayer? {
            didSet {
                guard videoLayer !== oldValue else { return }
                oldValue?.removeFromSuperlayer()
                if let videoLayer { layer?.addSublayer(videoLayer) }
                relayout()
                if window != nil, videoLayer != nil { attached() }
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            relayout()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            relayout()
            if window != nil, videoLayer != nil { attached() }
        }


        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            relayout()
        }

        private func relayout() {
            guard let videoLayer else { return }
            PlayerModel.layoutVideo(videoLayer, bounds: bounds, scale: window?.backingScaleFactor ?? 2)
        }
    }
}

private struct SubtitleOverlay: View {
    let text: AttributedString

    var body: some View {
        Text(text)
            .font(.system(size: 30, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .shadow(color: .black, radius: 2)
            .shadow(color: .black.opacity(0.8), radius: 5)
            .padding(.horizontal, 60)
            .accessibilityLabel(String(text.characters))
    }
}

/// PGS/VobSub pictures, placed on the subtitle canvas, which covers the video picture (aspect-fit
/// in the view, as the video layer is).
private struct SubtitleImagesOverlay: View {
    let images: [SubtitlePicture]
    let aspectRatio: Double?

    var body: some View {
        GeometryReader { geometry in
            let video = Self.videoRect(in: geometry.size, aspectRatio: aspectRatio)
            ForEach(images.indices, id: \.self) { index in
                let image = images[index]
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: image.frame.width * video.width, height: image.frame.height * video.height)
                    .position(x: video.minX + image.frame.midX * video.width, y: video.minY + image.frame.midY * video.height)
            }
        }
        .accessibilityHidden(true)
    }

    static func videoRect(in size: CGSize, aspectRatio: Double?) -> CGRect {
        guard let aspectRatio, aspectRatio > 0, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        if size.width / size.height > aspectRatio {
            let width = size.height * aspectRatio
            return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        }
        let height = size.width / aspectRatio
        return CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height)
    }
}

// MARK: Controls

private struct ControlsOverlay: View {
    @Bindable var model: PlayerModel
    @Binding var scrubTime: TimeInterval?
    @Binding var showsOptions: Bool
    let activity: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Button {
                    model.close()
                } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.borderless)
                .help("Close (Esc)")
                .accessibilityLabel("Close player")
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title).font(.title2.bold())
                    if let subtitle = model.subtitle { Text(subtitle).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(24)
            .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            VStack(spacing: 12) {
                Scrubber(model: model, scrubTime: $scrubTime, activity: activity)
                HStack(spacing: 22) {
                    Button { model.seek(by: -10) } label: { Image(systemName: "gobackward.10") }
                        .help("Back 10 seconds (←)")
                        .accessibilityLabel("Back 10 seconds")
                    Button { model.togglePlayPause() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 30)
                    }
                    .help("Play/Pause (Space)")
                    .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                    Button { model.seek(by: 10) } label: { Image(systemName: "goforward.10") }
                        .help("Forward 10 seconds (→)")
                        .accessibilityLabel("Forward 10 seconds")

                    Text("\(ItemText.clock(scrubTime ?? model.currentTime)) / \(ItemText.clock(model.duration))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    TrackMenu(title: "Audio", systemImage: "waveform", options: model.audioOptions,
                              offTitle: nil, isOff: false, select: { model.selectAudio($0!) })
                    TrackMenu(title: "Subtitles", systemImage: "captions.bubble", options: model.subtitleOptions,
                              offTitle: "Off", isOff: model.subtitlesOff, select: model.selectSubtitle)
                    Button { showsOptions.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                        .help("Delays and quality")
                        .accessibilityLabel("Playback options")
                        .popover(isPresented: $showsOptions, arrowEdge: .top) { OptionsPanel(model: model) }
                    Button { model.showsStats.toggle() } label: { Image(systemName: "info.circle") }
                        .help("Stats (I)")
                        .accessibilityLabel(model.showsStats ? "Hide stats" : "Show stats")
                    Button { NSApp.keyWindow?.toggleFullScreen(nil) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Full Screen (F)")
                    .accessibilityLabel("Toggle full screen")
                }
                .font(.title2)
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 24)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
        }
        .foregroundStyle(.white)
    }
}

/// The timeline: progress, chapter marks, drag or click to seek.
private struct Scrubber: View {
    let model: PlayerModel
    @Binding var scrubTime: TimeInterval?
    let activity: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = max(model.duration, 1)
            let time = scrubTime ?? model.currentTime
            let fraction = min(1, max(0, time / duration))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: 5)
                Capsule().fill(Theme.accent).frame(width: width * fraction, height: 5)
                ForEach(model.chapters.dropFirst(), id: \.index) { chapter in
                    Rectangle()
                        .fill(.black.opacity(0.7))
                        .frame(width: 2, height: 5)
                        .offset(x: width * min(1, chapter.start / duration) - 1)
                }
                Circle()
                    .fill(.white)
                    .frame(width: scrubTime == nil ? 12 : 16)
                    .offset(x: width * fraction - (scrubTime == nil ? 6 : 8))
                    .shadow(radius: 2)
                if let scrubTime {
                    Text(label(at: scrubTime))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                        .fixedSize()
                        .offset(x: min(max(0, width * fraction - 40), width - 80), y: -24)
                }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        activity()
                        scrubTime = min(1, max(0, value.location.x / width)) * duration
                    }
                    .onEnded { value in
                        model.seek(to: min(1, max(0, value.location.x / width)) * duration)
                        scrubTime = nil
                    }
            )
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(ItemText.clock(model.currentTime)) of \(ItemText.clock(model.duration))")
        .accessibilityAdjustableAction { direction in
            model.seek(by: direction == .increment ? 10 : -10)
        }
    }

    /// The time, plus the chapter's title when it has one.
    private func label(at time: TimeInterval) -> String {
        let chapter = model.chapters.last { $0.start <= time }
        if let title = chapter?.title, !title.isEmpty { return "\(ItemText.clock(time)) · \(title)" }
        return ItemText.clock(time)
    }
}

private struct TrackMenu: View {
    let title: String
    let systemImage: String
    let options: [PlayerModel.TrackOption]
    /// Offers an "Off" choice when set.
    let offTitle: String?
    let isOff: Bool
    let select: (String?) -> Void

    var body: some View {
        Menu {
            Section(title) {
                if let offTitle {
                    Toggle(offTitle, isOn: Binding(get: { isOff }, set: { if $0 { select(nil) } }))
                }
                ForEach(options) { option in
                    Toggle(option.title, isOn: Binding(get: { option.isSelected }, set: { if $0 { select(option.id) } }))
                }
            }
        } label: {
            Image(systemName: systemImage)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(options.isEmpty)
        .help(title + (title == "Audio" ? " (A)" : " (S)"))
        .accessibilityLabel(title)
    }
}

private struct OptionsPanel: View {
    let model: PlayerModel

    var body: some View {
        Form {
            Section("Subtitles") {
                OffsetStepper(label: "Delay", value: model.subtitleOffset, step: 0.1, set: model.setSubtitleOffset)
            }
            Section("Audio") {
                if model.supportsAudioDelay {
                    OffsetStepper(label: "Delay", value: model.audioDelay, step: 0.05, set: model.setAudioDelay)
                } else {
                    Text("This player can't delay audio.").foregroundStyle(.secondary)
                }
            }
            Section("Quality") {
                Picker("Quality", selection: .constant(model.selectedQuality)) {
                    ForEach(model.qualityOptions, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                Text("The original file, direct from the server.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 320)
        .preferredColorScheme(.dark)
    }
}

private struct OffsetStepper: View {
    let label: String
    let value: Double
    let step: Double
    let set: (Double) -> Void

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Button { set(((value - step) * 100).rounded() / 100) } label: { Image(systemName: "minus") }
                .accessibilityLabel("Earlier")
            Text(String(format: "%+.2f s", value))
                .monospacedDigit()
                .frame(width: 70)
            Button { set(((value + step) * 100).rounded() / 100) } label: { Image(systemName: "plus") }
                .accessibilityLabel("Later")
            Button("Reset") { set(0) }.disabled(value == 0)
        }
    }
}

// MARK: Overlays

private struct StatsOverlay: View {
    let lines: [PlayerModel.StatsLine]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            ForEach(lines) { line in
                GridRow {
                    Text(line.label).foregroundStyle(.secondary)
                    Text(line.value).textSelection(.enabled)
                }
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct NextUpCard: View {
    let item: MediaItem
    let play: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Up Next").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(ItemText.episodeLabel(item, includeTitle: true)).font(.headline).lineLimit(2)
            HStack {
                Button("Play Now", action: play)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                Button("Dismiss", action: dismiss)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct FailureView: View {
    let alert: AlertContent
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 40))
            Text(alert.title).font(.title2.bold())
            Text(alert.message).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
            HStack {
                if let retryTitle = alert.retryTitle {
                    Button(retryTitle, action: retry).keyboardShortcut(.defaultAction)
                }
                Button("Close", action: close)
            }
            .controlSize(.large)
        }
        .foregroundStyle(.white)
        .padding(40)
    }
}
