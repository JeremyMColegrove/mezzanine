import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// The player, over everything. Apple TV-style chrome that fades away (title, scrub bar with
/// thumbnails and chapter marks, "Ends at", a compact stats line) and the best of Netflix (large
/// Skip Intro/Credits, the next-episode card, an episode list in the panel).
///
/// Input — Mac: space play/pause, ←/→ 10 s (⇧ 60 s), `s`/`a` cycle subtitles/audio, `f` full
/// screen, `i` stats, `d` diagnostics (Debug), Esc leaves full screen, then the player.
/// Apple TV: click or play/pause toggles; left/right clicks skip 10 s (paused: move the scrub head
/// 10 s); a swipe (playing or paused) scrubs freely with thumbnails, faster the faster the swipe,
/// and glides on after the finger lifts until a touch catches it (click to jump there, Back to
/// cancel); swipe up (controls showing) for the Subtitles, Audio and Quality
/// buttons, whose system menus open beside them (timing and delay adjust in place there); swipe
/// down for the Info / Episodes panel; Back leaves the buttons, closes the panel or hides the controls, then the player. iPhone: tap shows the controls; drag to scrub.
struct PlayerScreen: View {
    @Bindable var model: PlayerModel
    @State private var chromeVisible = true
    /// Apple TV: Back hid the controls while paused (they otherwise always show when paused).
    /// Any input brings them back.
    @State private var chromeDismissed = false
    /// Hides the controls after a while without input. Not view state: restarting it (every focus
    /// move, every mouse move) must not redraw the player.
    @State private var idle = IdleTimer()
    /// The current title has played at least once (its first start hides the controls sooner).
    @State private var hasStarted = false
    @State private var scrub = ScrubPosition()
    @State private var showsSpinner = false
    @State private var panel: PlayerPanel.Tab?
    /// A small window (Mac): only back 10, play/pause, forward 10, like Picture in Picture.
    @State private var isMini = false
    @FocusState private var focus: PlayerFocus?
    /// Apple TV: focus is in the option buttons (or a menu or the sync control opened from them).
    /// The surface then can't take focus, so up from the buttons stays there; it's what the focus
    /// engine picked before, since the surface covers the screen.
    @State private var inOptions = false
    /// Apple TV: a scrub still gliding after the finger left the remote.
    @State private var glide: Task<Void, Never>?
    /// When a scrub was last committed: one click can arrive twice (SwiftUI's tap and the
    /// remote's own select), and the second must not pause again.
    @State private var lastCommit = Date.distantPast
    @Environment(\.metrics) private var metrics
    /// VoiceOver on: the controls never hide by themselves (they would vanish mid-reading).
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    enum PlayerFocus: Hashable { case surface, prompt, subtitles, audio, quality, sleep, earlier, later }

    /// Below either size the window shows the Picture in Picture-style controls only.
    static let miniWidth: CGFloat = 520
    static let miniHeight: CGFloat = 340
    /// How long the controls stay up once a title first starts playing (capped by the setting).
    static let startHideDelay: Duration = .seconds(1)

    var body: some View {
        ZStack {
            Palette.videoBackground.ignoresSafeArea()
            VideoSurface(layer: model.videoLayer, standbyLayer: model.standbyVideoLayer,
                         attached: { model.videoLayerAttached() }, standbyAttached: { model.standbyLayerAttached() },
                         cutter: { model.displayCutter = $0 })
                .ignoresSafeArea()
                .accessibilityHidden(true)
            WindowAspectLock(aspectRatio: model.videoAspectRatio)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            #if os(tvOS)
            DisplayCriteriaHost(criteria: model.displayCriteria, gate: model.displaySwitch, releases: model.releasesDisplay)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            RemoteSwipeInput(shouldPan: canScrubBySwipe, pan: remotePan,
                             touchDown: { glide?.cancel() }, arrow: remoteArrow, select: remoteSelect)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task(id: scrub.isActive) { await dropAbandonedScrub() }
            #endif

            PlayerSubtitles(model: model, controlsVisible: chromeVisible && panel == nil)
            if model.hidesPicture {
                Palette.videoBackground.ignoresSafeArea().allowsHitTesting(false)
            }

            // Taps, clicks, keys and the remote. A sibling of the controls, not their parent: the
            // controls' styles must never see this layer's focus as their own.
            inputLayer

            if showsSpinner, model.isBuffering, !model.isFailed {
                ProgressView().tint(Palette.text)
                    #if !os(tvOS)
                    .controlSize(.large)
                    #endif
                    .allowsHitTesting(false)
            }

            if case let .failed(alert) = model.phase {
                PlayerFailureView(alert: alert, retry: model.retry, close: model.close)
            }

            if model.showsStats && !isMini {
                TimelineView(.periodic(from: .now, by: 1)) { _ in StatsOverlay(lines: model.stats) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, metrics.screenMargin)
                    .padding(.top, PlatformActions.windowTopInset + metrics.screenMarginVertical + metrics.titleSize * 2)
                    .allowsHitTesting(false)
            }

            if chromeShown {
                // Not `.equatable()`: the system's focused look on tvOS (the white glass button)
                // needs the chrome to update with the focus (tried and reverted, owner 2026-11-29).
                PlayerChrome(model: model, scrub: scrub, isMini: isMini, focus: $focus, activity: noteActivity, openPanel: { panel = $0 }, leaveOptions: leaveOptions)
                    .transition(.opacity)
            }

            // Above the chrome, so Skip Intro is clickable where it overlaps the controls' shade.
            if panel == nil && !isMini {
                PlayerPrompts(model: model, chromeVisible: chromeShown, focus: $focus)
            }

            if let tab = panel {
                PlayerPanel(model: model, tab: Binding(get: { tab }, set: { panel = $0 }), close: closePanel)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Leaving: the picture and controls fade to black (the TV changes mode under it on
            // Apple TV), then the black player fades out over Home (`PlayerModel.close`).
            if model.isClosing {
                Palette.videoBackground
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .preferredColorScheme(.dark)
        .onGeometryChange(for: Bool.self) { proxy in
            PlatformActions.hasWindows && (proxy.size.width < Self.miniWidth || proxy.size.height < Self.miniHeight)
        } action: { mini in
            isMini = mini
            if mini { panel = nil }
        }
        .animation(Motion.chromeFade, value: chromeVisible)
        .animation(.easeInOut(duration: 0.25), value: panel)
        .animation(.easeIn(duration: 0.35), value: model.isClosing)   // PlayerModel.closeFade
        .onAppear {
            AppLog.signposter.emitEvent("Player screen appeared")
            focus = .surface
        }
        #if os(macOS)
        .onContinuousHover { _ in noteActivity() }
        // The window's buttons come and go with the controls, never over the picture alone.
        .toolbar(chromeVisible ? .automatic : .hidden, for: .windowToolbar)
        #endif
        #if os(iOS)
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        #endif
        .onChange(of: model.subtitleStyle) { model.subtitleStyleChanged() }
        #if os(tvOS)
        // Back anywhere in the player (a Skip or Next Up prompt, an error) leaves the player; it must
        // never fall through to Home's first page, where the system would close the app. The
        // surface, buttons and panel handle it first.
        .onExitCommand(perform: exit)
        // Moving between the surface and the buttons counts as activity (restarts the idle timer).
        .onChange(of: focus) { old, new in
            let tracks: Set<PlayerFocus?> = [.subtitles, .audio, .quality, .sleep, .earlier, .later]
            if tracks.contains(old) || tracks.contains(new) { noteActivity() }
            // Out of the buttons some other way (up to a Skip prompt, say): the surface is back.
            if new == .surface || new == .prompt { inOptions = false }
        }
        #endif
        .task(id: model.isBuffering) {
            // Opening shows the spinner at once; a stall only once it lasts (not a resume's blip).
            guard model.isBuffering else { return showsSpinner = false }
            if !model.isOpening { try? await Task.sleep(for: PlayerModel.spinnerDelay) }
            if !Task.isCancelled, model.isBuffering { showsSpinner = true }
        }
        .onAppear { idle.restart(after: model.controlsHideDelay, hideIdleChrome) }
        .onDisappear { idle.cancel() }
        // The timer started on appear may run out while the title is still opening (not playing,
        // so nothing hides and nothing re-arms it). Re-arm it whenever playback starts: quickly the
        // first time a title starts, so the picture comes up clear; the usual delay after a resume.
        .onChange(of: model.isOpening) { if model.isOpening { hasStarted = false } }
        .onChange(of: model.isPlaying) {
            guard model.isPlaying else { return }
            let delay = hasStarted ? model.controlsHideDelay : min(model.controlsHideDelay, Self.startHideDelay)
            hasStarted = true
            idle.restart(after: delay, hideIdleChrome)
        }
    }

    /// The controls' idle time is up.
    private func hideIdleChrome() {
        guard model.isPlaying, panel == nil, !scrub.isActive, model.hidesIdleControls, !voiceOver else { return }
        #if os(tvOS)
        // Never while the option buttons (or a menu, or the sync control) have focus: hiding
        // them would take the menu away mid-choice.
        guard focus == .surface || focus == .prompt else { return }
        #endif
        chromeVisible = false
        PlatformActions.hidePointer()
    }

    private var chromeShown: Bool {
        (chromeVisible || (!model.isPlaying && !chromeDismissed) || scrub.isActive) && panel == nil && !model.isFailed
    }

    private var inputLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture { surfaceTapped() }
            .focusable(panel == nil && !inOptions)
            .focusEffectDisabled()
            .focused($focus, equals: .surface)
            // VoiceOver and Voice Control: the picture is one element named after the title, its
            // default action plays/pauses (as a click does), the rest are named actions.
            .accessibilityElement()
            .accessibilityLabel(model.subtitle.map { "\(model.title), \($0)" } ?? model.title)
            .accessibilityValue(model.isPlaying ? "Playing" : "Paused")
            .accessibilityHint("Video")
            .accessibilityAction { noteActivity(); model.togglePlayPause() }
            .accessibilityAction(named: model.isPlaying ? "Pause" : "Play") { noteActivity(); model.togglePlayPause() }
            .accessibilityAction(named: "Back 10 seconds") { noteActivity(); model.seek(by: -10) }
            .accessibilityAction(named: "Forward 10 seconds") { noteActivity(); model.seek(by: 10) }
            .accessibilityAction(named: "Close player") { model.close() }
            #if os(tvOS)
            .onMoveCommand(perform: move)
            .onPlayPauseCommand { noteActivity(); model.togglePlayPause() }
            .onExitCommand(perform: exit)
            #else
            .onKeyPress(keys: [.space, .leftArrow, .rightArrow, .escape, .downArrow, .upArrow]) { press in handle(press) }
            .onKeyPress(characters: CharacterSet(charactersIn: "safidSAFID")) { press in handle(press) }
            #endif
    }

    // MARK: Input

    /// Restarts the idle timer and shows the controls. Changes no view state unless the controls
    /// were hidden: it runs on every focus move and (Mac) mouse move.
    private func noteActivity() {
        idle.restart(after: model.controlsHideDelay, hideIdleChrome)
        if chromeDismissed { chromeDismissed = false }
        if !chromeVisible { chromeVisible = true }
    }

    private func surfaceTapped() {
        if Date().timeIntervalSince(lastCommit) < 0.5 { return }
        if panel != nil { return closePanel() }
        if let time = scrub.time { return commitScrub(time) }
        #if os(iOS)
        // Touch: the first tap shows the controls; tapping again hides them.
        if chromeVisible { chromeVisible = false } else { noteActivity() }
        #else
        noteActivity()
        model.togglePlayPause()
        #endif
    }

    /// From the option buttons back to the video (the surface takes focus again in the same update).
    private func leaveOptions() {
        inOptions = false
        focus = .surface
        noteActivity()
    }

    private func closePanel() {
        panel = nil
        focus = .surface
        noteActivity()
    }

    private func commitScrub(_ time: TimeInterval) {
        if Date().timeIntervalSince(lastCommit) < 0.5 { return }
        lastCommit = Date()
        glide?.cancel()
        model.seek(to: time)
        Task { scrub.move(to: nil) }
        if !model.isPlaying { model.togglePlayPause() }
        noteActivity()
    }

    #if os(tvOS)
    private func move(_ direction: MoveCommandDirection) {
        let wasShown = chromeShown
        noteActivity()
        // The panel has its own focus; the video never seeks behind it.
        guard panel == nil else { return }
        switch direction {
        case .left, .right:
            // Nothing here: a swipe arrives as one of these too, and must not jump 10 s. Clicks come
            // through `remoteArrow`, swipes through `remotePan` (RemoteSwipeInput tells them apart).
            break
        case .down:
            // Let go of focus so the panel's tabs take it (the surface stops being focusable).
            focus = nil
            panel = .info
        case .up:
            // The first press shows the controls; with them showing, it moves to Subtitles.
            if wasShown && !isMini {
                inOptions = true
                focus = .subtitles
            }
        @unknown default:
            break
        }
    }

    private func exit() {
        if panel != nil { return closePanel() }
        if scrub.isActive { glide?.cancel(); scrub.move(to: nil); return }
        // Controls showing: Back hides them; with nothing showing, it leaves the player.
        if chromeShown {
            chromeVisible = false
            chromeDismissed = true
            focus = .surface
            return
        }
        model.close()
    }
    /// Remote input acts on the video only while it has focus (not the panel, buttons or a prompt).
    private var surfaceHasFocus: Bool { panel == nil && focus == .surface && !model.isFailed }

    /// A left or right click: 10 s.
    private func remoteArrow(_ direction: Int) {
        guard surfaceHasFocus else { return }
        glide?.cancel()
        noteActivity()
        let step: TimeInterval = direction < 0 ? -10 : 10
        if model.isPlaying && !scrub.isActive {
            model.seek(by: step)
        } else {
            // Paused: move the scrub head with the thumbnail; click jumps there.
            moveScrub(by: step)
        }
    }

    /// Swipes scrub any time; while playing the video keeps going until the click.
    private func canScrubBySwipe() -> Bool {
        surfaceHasFocus && model.duration > 0
    }

    /// A click while scrubbing jumps there (SwiftUI's tap does the same; `commitScrub` takes the first).
    private func remoteSelect() {
        guard surfaceHasFocus, let time = scrub.time else { return }
        commitScrub(time)
    }

    private func remotePan(_ event: RemoteSwipeInput.Pan) {
        switch event {
        case .began:
            // Only a finger that moves scrubs (`moveScrub` starts at the position): a thumb resting
            // on the remote would otherwise freeze the times at that moment while the film plays on.
            glide?.cancel()
            noteActivity()
        case let .changed(dx, velocity):
            moveScrub(by: scrubSeconds(points: dx, speed: abs(velocity)))
        case let .ended(velocity):
            startGlide(velocity: velocity)
        case .cancelled:
            break
        }
    }

    /// While playing, a swipe previews a point without going there: left alone (no click, no Back)
    /// for `scrubAbandonDelay`, the timeline and times go back to the playing position, as in the
    /// TV app. Paused, the head waits for the click.
    private func dropAbandonedScrub() async {
        while scrub.isActive, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, scrub.isActive, model.isPlaying,
                  ContinuousClock.now - scrub.lastMoved >= Self.scrubAbandonDelay else { continue }
            glide?.cancel()
            scrub.move(to: nil)
        }
    }

    static let scrubAbandonDelay: Duration = .seconds(5)

    /// Film time for a finger movement: slow movement is fine control, a fast swipe covers ground.
    /// A full slow swipe across the remote is a few minutes of a film.
    private func scrubSeconds(points: CGFloat, speed: CGFloat) -> TimeInterval {
        let base = max(model.duration, 600) / 20_000
        let gain = min(3, 0.25 + Double(speed) / 1_500)
        return Double(points) * base * gain
    }

    private func moveScrub(by seconds: TimeInterval) {
        scrub.move(to: min(max(0, (scrub.time ?? model.currentTime) + seconds), model.duration))
    }

    /// After a swipe the scrub head keeps going at the finger's last speed and slows like a puck
    /// on ice; it stops at either end, or when a finger touches the remote again.
    private func startGlide(velocity: CGFloat) {
        glide?.cancel()
        var speed = scrubSeconds(points: velocity, speed: abs(velocity)) // film seconds per second
        guard abs(speed) > max(5, model.duration / 2_000) else { return }
        glide = Task {
            var last = Date()
            while !Task.isCancelled, abs(speed) > 1, let time = scrub.time {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(last)
                last = now
                // Keeps 8% of its speed each second.
                speed *= pow(0.08, elapsed)
                let next = min(max(0, time + speed * elapsed), model.duration)
                scrub.move(to: next)
                if next == 0 || next == model.duration { return }
            }
        }
    }
    #else
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        noteActivity()
        let seekStep: TimeInterval = press.modifiers.contains(.shift) ? 60 : 10
        switch press.key {
        case .space: model.togglePlayPause()
        case .leftArrow: model.seek(by: -seekStep)
        case .rightArrow: model.seek(by: seekStep)
        case .downArrow: if panel == nil && !isMini { panel = .info } else { return .ignored }
        case .upArrow: if panel != nil { closePanel() } else { return .ignored }
        case .escape:
            if panel != nil {
                closePanel()
            } else if PlatformActions.hasWindows && PlatformActions.isFullScreen {
                PlatformActions.toggleFullScreen()
            } else {
                model.close()
            }
        default:
            switch press.characters.lowercased() {
            case "s": model.cycleSubtitles()
            case "a": model.cycleAudio()
            case "f": PlatformActions.toggleFullScreen()
            case "i": model.showsStats.toggle()
            case "d": saveDiagnostics()
            default: return .ignored
            }
        }
        return .handled
    }
    #endif

    /// Debug builds: saves the window as the screen shows it, the stats and the engine's log
    /// (`PlayerModel.saveDiagnostics`), then shows the folder.
    private func saveDiagnostics() {
        guard PlayerModel.diagnosticsDirectory != nil else { return }
        var files: [String: Data] = [:]
        if let png = PlatformActions.windowSnapshotPNG() { files["window.png"] = png }
        do {
            if let folder = try model.saveDiagnostics(extraFiles: files) { PlatformActions.reveal(folder) }
        } catch {
            PlatformActions.beep()
        }
    }
}

extension PlayerModel {
    var isFailed: Bool { if case .failed = phase { true } else { false } }
}


/// Runs `fire` once after `delay`, unless restarted or cancelled first.
@MainActor
final class IdleTimer {
    private var task: Task<Void, Never>?

    func restart(after delay: Duration, _ fire: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { fire() }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
