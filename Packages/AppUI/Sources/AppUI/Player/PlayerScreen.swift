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
    @State private var lastActivity = Date()
    @State private var scrubTime: TimeInterval?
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

    enum PlayerFocus: Hashable { case surface, prompt, subtitles, audio, quality, sleep, earlier, later }

    /// Below either size the window shows the Picture in Picture-style controls only.
    static let miniWidth: CGFloat = 520
    static let miniHeight: CGFloat = 340

    var body: some View {
        ZStack {
            Palette.videoBackground.ignoresSafeArea()
            VideoSurface(layer: model.videoLayer, standbyLayer: model.standbyVideoLayer,
                         attached: { model.videoLayerAttached() }, standbyAttached: { model.standbyLayerAttached() })
                .ignoresSafeArea()
                .accessibilityHidden(true)
            WindowAspectLock(aspectRatio: model.videoAspectRatio)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            #if os(tvOS)
            DisplayCriteriaHost(criteria: model.displayCriteria)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            RemoteSwipeInput(shouldPan: canScrubBySwipe, pan: remotePan,
                             touchDown: { glide?.cancel() }, arrow: remoteArrow, select: remoteSelect)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            #endif

            // Always there, even with nothing showing: it reports the canvas size, so the first
            // ASS line and the one after a resize are drawn at the right size.
            SubtitleImagesOverlay(images: model.subtitlePictures, aspectRatio: model.videoAspectRatio, onCanvas: model.setSubtitleCanvas)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if let text = model.subtitleText {
                SubtitleOverlay(text: text, style: model.subtitleStyle, aspectRatio: model.videoAspectRatio,
                                controlsVisible: chromeVisible && panel == nil)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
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
                PlayerChrome(model: model, scrubTime: $scrubTime, isMini: isMini, focus: $focus, activity: noteActivity, openPanel: { panel = $0 }, leaveOptions: leaveOptions)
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
        .onAppear {
            StreamarrLog.signposter.emitEvent("Player screen appeared")
            focus = .surface
        }
        #if os(macOS)
        .onContinuousHover { _ in noteActivity() }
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
        .task(id: lastActivity) {
            try? await Task.sleep(for: model.controlsHideDelay)
            guard !Task.isCancelled, model.isPlaying, panel == nil, scrubTime == nil else { return }
            #if os(tvOS)
            // Never while the option buttons (or a menu, or the sync control) have focus: hiding
            // them would take the menu away mid-choice.
            guard focus == .surface || focus == .prompt else { return }
            #endif
            chromeVisible = false
            PlatformActions.hidePointer()
        }
    }

    private var chromeShown: Bool {
        (chromeVisible || (!model.isPlaying && !chromeDismissed) || scrubTime != nil) && panel == nil && !model.isFailed
    }

    private var inputLayer: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture { surfaceTapped() }
            .focusable(panel == nil && !inOptions)
            .focusEffectDisabled()
            .focused($focus, equals: .surface)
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

    private func noteActivity() {
        lastActivity = Date()
        chromeDismissed = false
        if !chromeVisible { chromeVisible = true }
    }

    private func surfaceTapped() {
        if Date().timeIntervalSince(lastCommit) < 0.5 { return }
        if panel != nil { return closePanel() }
        if let scrubTime { return commitScrub(scrubTime) }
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
        Task { scrubTime = nil }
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
        if scrubTime != nil { glide?.cancel(); scrubTime = nil; return }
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
        if model.isPlaying && scrubTime == nil {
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
        guard surfaceHasFocus, let scrubTime else { return }
        commitScrub(scrubTime)
    }

    private func remotePan(_ event: RemoteSwipeInput.Pan) {
        switch event {
        case .began:
            glide?.cancel()
            noteActivity()
            if scrubTime == nil { scrubTime = model.currentTime }
        case let .changed(dx, velocity):
            moveScrub(by: scrubSeconds(points: dx, speed: abs(velocity)))
        case let .ended(velocity):
            startGlide(velocity: velocity)
        case .cancelled:
            break
        }
    }

    /// Film time for a finger movement: slow movement is fine control, a fast swipe covers ground.
    /// A full slow swipe across the remote is a few minutes of a film.
    private func scrubSeconds(points: CGFloat, speed: CGFloat) -> TimeInterval {
        let base = max(model.duration, 600) / 20_000
        let gain = min(3, 0.25 + Double(speed) / 1_500)
        return Double(points) * base * gain
    }

    private func moveScrub(by seconds: TimeInterval) {
        scrubTime = min(max(0, (scrubTime ?? model.currentTime) + seconds), model.duration)
    }

    /// After a swipe the scrub head keeps going at the finger's last speed and slows like a puck
    /// on ice; it stops at either end, or when a finger touches the remote again.
    private func startGlide(velocity: CGFloat) {
        glide?.cancel()
        var speed = scrubSeconds(points: velocity, speed: abs(velocity)) // film seconds per second
        guard abs(speed) > max(5, model.duration / 2_000) else { return }
        glide = Task {
            var last = Date()
            while !Task.isCancelled, abs(speed) > 1, let time = scrubTime {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(last)
                last = now
                // Keeps 8% of its speed each second.
                speed *= pow(0.08, elapsed)
                let next = min(max(0, time + speed * elapsed), model.duration)
                scrubTime = next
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

// MARK: Chrome

/// Apple-style chrome: each control its own Liquid Glass button (no card behind them), the
/// timeline on a soft shade. Audio, subtitles and quality are native menus (glass by themselves).
/// iPhone adds glass transport buttons in the middle. Apple TV: the TV app's minimal bar (the
/// remote and the swipe-down panel do the rest).
private struct PlayerChrome: View {
    @Bindable var model: PlayerModel
    @Binding var scrubTime: TimeInterval?
    let isMini: Bool
    var focus: FocusState<PlayerScreen.PlayerFocus?>.Binding
    let activity: () -> Void
    let openPanel: (PlayerPanel.Tab) -> Void
    let leaveOptions: () -> Void
    @State private var showsSync = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        ZStack {
            if isMini {
                // Picture in Picture: a soft dim and the three transport buttons, nothing else.
                Palette.videoBackground.opacity(0.3)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                centerTransport
            } else {
                VStack(spacing: 0) {
                    top
                    Spacer(minLength: 0)
                    bottom
                }
                if metrics.layout == .compact {
                    centerTransport
                }
            }
        }
        .foregroundStyle(Palette.text)
    }

    private var position: TimeInterval { scrubTime ?? model.currentTime }

    // MARK: Top

    private var top: some View {
        HStack(alignment: .center, spacing: 12) {
            if metrics.layout != .tv {
                // A plain back arrow (owner: like Netflix), not a glass button: it reads as "back to
                // where you were" and sits with the title as one heading.
                Button { model.close() } label: {
                    Label("Back", systemImage: "arrow.left")
                        .labelStyle(.iconOnly)
                        .font(.system(size: metrics.titleSize * 0.75, weight: .semibold))
                        .frame(width: metrics.titleSize * 1.1, height: metrics.titleSize * 1.1)
                        .contentShape(Rectangle())
                        .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                .help("Back (Esc)")
            }
            VStack(alignment: .leading, spacing: 1) {
                if model.item?.type == .episode {
                    Text(model.title).font(.system(size: metrics.captionSize, weight: .semibold)).foregroundStyle(Palette.textSecondary)
                    Text(model.subtitle ?? "").font(.system(size: metrics.titleSize * 0.7, weight: .bold))
                } else {
                    Text(model.title).font(.system(size: metrics.titleSize * 0.7, weight: .bold))
                }
            }
            .lineLimit(1)
            .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
            Spacer(minLength: 0)
        }
        // The same row as the tab bar on every other page: same height, same distance from the
        // window's top edge, at the screen margin.
        .frame(minHeight: PlatformActions.topRowHeight)
        .padding(.horizontal, metrics.screenMargin)
        .padding(.top, PlatformActions.hasWindows ? PlatformActions.topRowInset : metrics.screenMarginVertical)
        .padding(.bottom, metrics.rowSpacing)
        .background(LinearGradient(colors: [Palette.videoBackground.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
        .macWindowTop()
    }

    // MARK: Bottom

    @ViewBuilder
    private var bottom: some View {
        switch metrics.layout {
        case .tv:
            VStack(spacing: metrics.captionSize * 0.7) {
                #if os(tvOS)
                TVTrackButtons(model: model, focus: focus, leave: leaveOptions)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                #endif
                Scrubber(model: model, scrubTime: $scrubTime, activity: activity)
                TVTimesRow(model: model, scrubTime: scrubTime)
                Label("Swipe up for subtitles, audio, quality and sleep timer, down for info", systemImage: "chevron.up.chevron.down")
                    .font(.system(size: metrics.captionSize - 3))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, metrics.screenMargin)
            .padding(.bottom, metrics.screenMarginVertical)
            .padding(.top, metrics.rowSpacing * 2)
            .background(LinearGradient(colors: [.clear, Palette.videoBackground.opacity(0.75)], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
        case .regular:
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    Text(ItemText.clock(position)).fontWeight(.semibold)
                    Scrubber(model: model, scrubTime: $scrubTime, activity: activity)
                    Text("−" + ItemText.clock(max(0, model.duration - position))).fontWeight(.semibold)
                }
                .font(.system(size: metrics.captionSize).monospacedDigit())
                .shadow(color: Palette.videoBackground.opacity(0.5), radius: 6)
                HStack(spacing: 12) {
                    GlassGroup(spacing: 12) {
                        HStack(spacing: 12) { transportButtons }
                    }
                    detailsText
                        .padding(.leading, 6)
                        .shadow(color: Palette.videoBackground.opacity(0.5), radius: 6)
                    Spacer(minLength: 0)
                    GlassGroup(spacing: 12) {
                        HStack(spacing: 12) { optionButtons }
                    }
                }
            }
            .padding(.horizontal, metrics.screenMargin)
            .padding(.bottom, metrics.screenMarginVertical)
            .padding(.top, metrics.rowSpacing * 2)
            .background(LinearGradient(colors: [.clear, Palette.videoBackground.opacity(0.55)], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
        case .compact:
            VStack(spacing: 10) {
                HStack {
                    detailsText
                    Spacer(minLength: 0)
                    GlassGroup(spacing: 10) {
                        HStack(spacing: 10) { optionButtons }
                    }
                }
                Scrubber(model: model, scrubTime: $scrubTime, activity: activity)
                HStack {
                    Text(ItemText.clock(position))
                    Spacer()
                    Text("−" + ItemText.clock(max(0, model.duration - position)))
                }
                .font(.system(size: metrics.captionSize, weight: .semibold).monospacedDigit())
            }
            .padding(.horizontal, metrics.screenMargin)
            .padding(.bottom, metrics.screenMarginVertical)
            .padding(.top, metrics.rowSpacing * 2)
            .background(LinearGradient(colors: [.clear, Palette.videoBackground.opacity(0.6)], startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false))
        }
    }

    /// Chapter and "Ends at", one quiet line.
    private var detailsText: some View {
        Text([chapterTitle, ItemText.endsAt(position: position, duration: model.duration)].compactMap(\.self).joined(separator: "  ·  "))
            .font(.system(size: metrics.captionSize, weight: .medium).monospacedDigit())
            .foregroundStyle(Palette.text)
            .lineLimit(1)
    }

    private var chapterTitle: String? {
        let title = model.chapters.last { $0.start <= position }?.title
        return title?.isEmpty == false ? title : nil
    }

    @ViewBuilder
    private var transportButtons: some View {
        Button { model.seek(by: -10) } label: { GlassIcon("Back 10 seconds", systemImage: "gobackward.10") }
            .glassIconButton()
            .help("Back 10 seconds (←)")
        Button { model.togglePlayPause() } label: {
            GlassIcon(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill", large: true)
        }
        .glassIconButton()
        .help("Play/Pause (Space)")
        Button { model.seek(by: 10) } label: { GlassIcon("Forward 10 seconds", systemImage: "goforward.10") }
            .glassIconButton()
            .help("Forward 10 seconds (→)")
    }

    @ViewBuilder
    private var optionButtons: some View {
        if model.item?.type == .episode {
            Button { openPanel(.episodes) } label: { GlassIcon("Episodes", systemImage: "rectangle.stack") }
                .glassIconButton()
                .help("Episodes (↓)")
        }
        TracksMenu(model: model)
        SleepTimerMenu(model: model)
        // Apple TV never shows these buttons (the panel has the same choices).
        #if !os(tvOS)
        PlaybackOptionsMenu(model: model, showsSync: $showsSync)
            .popover(isPresented: $showsSync, arrowEdge: .top) {
                SyncAdjustView(model: model)
                    .presentationCompactAdaptation(.popover)
            }
        #endif
        Button { model.showsStats.toggle() } label: {
            GlassIcon(model.showsStats ? "Hide stats" : "Show stats", systemImage: model.showsStats ? "info.circle.fill" : "info.circle")
        }
        .glassIconButton()
        .help("Stats (I)")
        if PlatformActions.hasWindows {
            Button { PlatformActions.toggleFullScreen() } label: {
                GlassIcon("Toggle full screen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .glassIconButton()
            .help("Full Screen (F)")
        }
    }

    /// iPhone and small windows: back 10, play/pause, forward 10 in glass, in the middle of the picture.
    private var centerTransport: some View {
        let spacing: CGFloat = isMini ? 18 : 28
        return GlassGroup(spacing: spacing) {
            HStack(spacing: spacing) { transportButtons }
        }
    }
}

/// Apple TV: current time, chapter, "Ends at", time left. Its own view, so the chrome around it
/// (and the menus in it) isn't rebuilt on every clock tick.
private struct TVTimesRow: View {
    let model: PlayerModel
    let scrubTime: TimeInterval?
    @Environment(\.metrics) private var metrics

    var body: some View {
        let position = scrubTime ?? model.currentTime
        HStack(spacing: metrics.cardSpacing) {
            Text(ItemText.clock(position)).fontWeight(.semibold)
            if let chapter = model.chapters.last(where: { $0.start <= position })?.title, !chapter.isEmpty {
                Text(chapter).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let endsAt = ItemText.endsAt(position: position, duration: model.duration) {
                Text(endsAt)
            }
            Text("−" + ItemText.clock(max(0, model.duration - position))).fontWeight(.semibold)
        }
        .font(.system(size: metrics.captionSize).monospacedDigit())
    }
}

#if os(tvOS)
/// Apple TV: Subtitles, Audio and Quality, round glass buttons above the timeline at the right (as
/// in the TV app). Each opens the system's compact glass menu beside it, over the picture rather
/// than covering it. Subtitle timing and audio delay adjust here too, in a small − value + control
/// to the left of the buttons, so the subtitles can be watched moving while it's adjusted. Down or
/// Back leaves the control, then returns to the video; play/pause still works here.
private struct TVTrackButtons: View {
    enum Adjusting { case subtitleTiming, audioDelay }

    let model: PlayerModel
    var focus: FocusState<PlayerScreen.PlayerFocus?>.Binding
    let leave: () -> Void
    @State private var adjusting: Adjusting?
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: 20) {
            if let adjusting {
                syncControl(adjusting)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            GlassGroup(spacing: 20) {
                HStack(spacing: 20) {
                    SubtitlesMenu(model: model) { adjust(.subtitleTiming) }
                        .focused(focus, equals: .subtitles)
                    if !model.audioOptions.isEmpty {
                        AudioMenu(model: model) { adjust(.audioDelay) }
                            .focused(focus, equals: .audio)
                    }
                    if !model.qualityOptions.isEmpty {
                        QualityMenu(model: model)
                            .focused(focus, equals: .quality)
                    }
                    SleepTimerMenu(model: model)
                        .focused(focus, equals: .sleep)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: adjusting)
        .focusSection()
        .onMoveCommand { if $0 == .down { back() } }
        .onExitCommand(perform: back)
        .onPlayPauseCommand { model.togglePlayPause() }
    }

    private func syncControl(_ kind: Adjusting) -> some View {
        let value = kind == .subtitleTiming ? model.subtitleOffset : model.audioDelay
        let step = kind == .subtitleTiming ? 0.1 : 0.05
        let set: (Double) -> Void = kind == .subtitleTiming ? model.setSubtitleOffset : model.setAudioDelay
        return HStack(spacing: 16) {
            Text(kind == .subtitleTiming ? "Subtitle timing" : "Audio delay")
                .font(.system(size: metrics.captionSize, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
                .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
            GlassGroup(spacing: 16) {
                HStack(spacing: 16) {
                    Button { set(SyncValue.step(value, by: -step)) } label: { GlassIcon("Earlier", systemImage: "minus") }
                        .glassIconButton()
                        .focused(focus, equals: .earlier)
                    Text(SyncValue.text(value))
                        .font(.system(size: metrics.headlineSize, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.default, value: value)
                        .frame(minWidth: metrics.headlineSize * 4.4)
                        .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
                    Button { set(SyncValue.step(value, by: step)) } label: { GlassIcon("Later", systemImage: "plus") }
                        .glassIconButton()
                        .focused(focus, equals: .later)
                    if value != 0 {
                        Button { set(0) } label: { GlassIcon("Reset", systemImage: "arrow.counterclockwise") }
                            .glassIconButton()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .subtitleTiming ? "Subtitle timing" : "Audio delay")
    }

    private func adjust(_ kind: Adjusting) {
        adjusting = kind
        // After the menu has closed and handed focus back to its button.
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            focus.wrappedValue = .later
        }
    }

    /// Out of the sync control back to its menu's button; from the buttons, back to the video.
    private func back() {
        guard let kind = adjusting else { return leave() }
        adjusting = nil
        focus.wrappedValue = kind == .subtitleTiming ? .subtitles : .audio
    }
}
#endif

/// The timeline: progress, buffered range, chapter marks, a preview picture while scrubbing.
private struct Scrubber: View {
    let model: PlayerModel
    @Binding var scrubTime: TimeInterval?
    let activity: () -> Void
    @State private var hoverTime: TimeInterval?
    @Environment(\.metrics) private var metrics

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = max(model.duration, 1)
            let time = scrubTime ?? model.currentTime
            let fraction = min(1, max(0, time / duration))
            let bar = metrics.layout == .tv ? 10.0 : 5.0
            ZStack(alignment: .leading) {
                // Chapters split the bar into segments with small gaps; hovering or scrubbing names them.
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.text.opacity(0.3)).frame(height: bar)
                    Capsule().fill(Palette.text).frame(width: max(bar, width * fraction), height: bar)
                    ForEach(model.chapters.dropFirst(), id: \.index) { chapter in
                        let gap: CGFloat = metrics.layout == .tv ? 4 : 3
                        Rectangle()
                            .frame(width: gap, height: bar + 2)
                            .offset(x: width * min(1, chapter.start / duration) - gap / 2)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
                Circle()
                    .fill(Palette.text)
                    .frame(width: bar * (scrubTime == nil ? 2.4 : 3), height: bar * (scrubTime == nil ? 2.4 : 3))
                    .offset(x: width * fraction - bar * (scrubTime == nil ? 1.2 : 1.5))
                    .shadow(radius: 3)
                if let shown = scrubTime ?? hoverTime {
                    preview(at: shown, width: width, duration: duration)
                }
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            #if os(macOS)
            .onContinuousHover { phase in
                switch phase {
                case let .active(location): hoverTime = min(1, max(0, location.x / width)) * duration
                case .ended: hoverTime = nil
                }
            }
            #endif
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        activity()
                        scrubTime = min(1, max(0, value.location.x / width)) * duration
                    }
                    .onEnded { value in
                        model.seek(to: min(1, max(0, value.location.x / width)) * duration)
                        // After the seek has started (main-actor tasks run in order), which shows its
                        // target at once: dropping the drag position now would flash the old time.
                        Task { scrubTime = nil }
                    }
            )
            #endif
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(ItemText.clock(model.currentTime)) of \(ItemText.clock(model.duration))")
        .accessibilityAdjustableAction { direction in
            model.seek(by: direction == .increment ? 10 : -10)
        }
    }

    @ViewBuilder
    private func preview(at time: TimeInterval, width: CGFloat, duration: TimeInterval) -> some View {
        let x = width * min(1, max(0, time / duration))
        let size = previewSize
        if let image = model.previewImage(at: time) {
            VStack(spacing: 6) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: metrics.cardRadius * 0.8))
                    .overlay(RoundedRectangle(cornerRadius: metrics.cardRadius * 0.8).strokeBorder(Palette.text, lineWidth: metrics.layout == .tv ? 3 : 1.5))
                    .shadow(color: Palette.videoBackground.opacity(0.6), radius: 18, y: 8)
                timeLabel(time)
            }
            .fixedSize()
            .frame(width: size.width)
            .offset(x: min(max(0, x - size.width / 2), max(0, width - size.width)), y: -(size.height + 40) / 2 - 18)
        } else {
            // Centred over the pointer in a fixed slot, since the chapter name makes its width vary.
            timeLabel(time)
                .fixedSize()
                .frame(width: 280)
                .offset(x: min(max(0, x - 140), max(0, width - 280)), y: -30)
        }
    }

    private var previewSize: CGSize {
        let width: CGFloat = metrics.layout == .tv ? 320 : metrics.layout == .regular ? 240 : 180
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    /// The time, with the chapter it falls in: its name, or "Chapter 3" when the file has none.
    private func timeLabel(_ time: TimeInterval) -> some View {
        Text(label(at: time))
            .font(.system(size: metrics.captionSize - 1, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 6))
    }

    private func label(at time: TimeInterval) -> String {
        guard model.chapters.count > 1, let chapter = model.chapters.last(where: { $0.start <= time }) else {
            return ItemText.clock(time)
        }
        let name = chapter.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(chapter.index)"
        return "\(name) · \(ItemText.clock(time))"
    }
}

// MARK: Prompts

/// Skip Intro/Credits, the next-episode card, the lower-quality offer, the "skipped" note.
private struct PlayerPrompts: View {
    let model: PlayerModel
    let chromeVisible: Bool
    var focus: FocusState<PlayerScreen.PlayerFocus?>.Binding
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Group {
                    if model.showsSleepWarning {
                        SleepWarningCard(model: model)
                            .focused(focus, equals: .prompt)
                    } else if let lower = model.qualitySuggestion {
                        PromptCard {
                            Text("Playback keeps pausing to load").textRole(.headline)
                            Text("Switch to \(PlayerModel.qualityTitle(lower))? The server converts the file to fit your connection.")
                                .textRole(.caption).foregroundStyle(Palette.textSecondary)
                            HStack {
                                Button("Switch") { model.selectQuality(lower) }
                                    .glassButton()
                                    .focused(focus, equals: .prompt)
                                    .defaultAction()
                                Button("Keep Original", action: model.dismissQualitySuggestion)
                                    .glassButton()
                            }
                        }
                    } else if let next = model.nextUp {
                        NextUpCard(model: model, item: next)
                            .focused(focus, equals: .prompt)
                    } else if let skipped = model.autoSkippedTitle {
                        HStack(spacing: 12) {
                            Text(skipped).textRole(.caption).fontWeight(.medium)
                            Button("Watch", action: model.watchSkipped)
                                .glassButton()
                                .focused(focus, equals: .prompt)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassSurface(in: Capsule())
                    } else if let skip = model.skipTitle {
                        Button { model.skip() } label: {
                            Label(skip, systemImage: "forward.end.fill")
                                .font(.system(size: metrics.headlineSize, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                        }
                        .glassButton()
                        .controlSize(.large)
                        .focused(focus, equals: .prompt)
                        .defaultAction()
                    }
                }
                .transition(.opacity)
            }
            .padding(.trailing, metrics.screenMargin)
            .padding(.bottom, chromeVisible ? promptLift : metrics.screenMarginVertical * 1.5)
        }
        .animation(.easeInOut(duration: 0.25), value: model.skipTitle)
        .animation(Motion.chromeFade, value: chromeVisible)
        #if os(tvOS)
        // A prompt takes focus as it appears, so one click skips (Netflix).
        // Only from the video itself: never out of the Subtitles or Audio buttons or their menus.
        .onChange(of: model.skipTitle ?? model.nextUp?.title) { _, title in
            if title != nil, focus.wrappedValue == .surface { focus.wrappedValue = .prompt }
        }
        // The sleep prompt too, so one click keeps watching.
        .onChange(of: model.showsSleepWarning) { _, shows in
            if shows, focus.wrappedValue == .surface { focus.wrappedValue = .prompt }
        }
        #endif
    }

    /// Above the controls while they show (on Apple TV, above the Subtitles and Audio buttons too).
    private var promptLift: CGFloat {
        metrics.layout == .tv
            ? metrics.rowSpacing * 4.4 + metrics.iconButtonSize * 1.4 + metrics.captionSize
            : metrics.rowSpacing * 4.2
    }
}

/// The sleep timer's last minute: a countdown (or "when this episode ends") and Keep Watching,
/// which turns the timer off.
private struct SleepWarningCard: View {
    let model: PlayerModel

    var body: some View {
        PromptCard {
            Label("Sleep Timer", systemImage: "moon.zzz.fill").textRole(.headline)
            Group {
                if let deadline = model.sleepDeadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Stopping in \(ItemText.clock(max(0, deadline.timeIntervalSince(context.date)).rounded(.up)))")
                    }
                } else {
                    Text(model.item?.type == .episode ? "Stopping when this episode ends" : "Stopping when the movie ends")
                }
            }
            .textRole(.caption)
            .monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
            Button { model.setSleepTimer(nil) } label: { Label("Keep Watching", systemImage: "play.fill") }
                .glassButton()
                .defaultAction()
        }
    }
}

private struct PromptCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(metrics.captionSize)
            .frame(maxWidth: metrics.layout == .tv ? 520 : 320, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: metrics.cardRadius * 2))
    }
}

/// The next episode with its still, a countdown bar and Play Now.
private struct NextUpCard: View {
    let model: PlayerModel
    let item: MediaItem
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: 0) {
            // Takes the text's height (fixedSize below), never its own: the still is cropped to it.
            Color.clear
                .frame(width: metrics.layout == .tv ? 260 : 120)
                .frame(maxHeight: .infinity)
                .overlay {
                    RemoteImage(url: library.imageURL(item.primaryImage, serverID: item.id.serverID, width: metrics.pixels(520), height: metrics.pixels(292)),
                                maxPixelSize: metrics.pixels(520), systemImage: "tv")
                }
                .clipped()
            VStack(alignment: .leading, spacing: metrics.captionSize * 0.5) {
                Text(model.nextUpCountdown.map { "Next episode in \($0)" } ?? "Next episode")
                    .font(.system(size: metrics.captionSize - 2, weight: .bold))
                    .textCase(.uppercase)
                    .foregroundStyle(Palette.textSecondary)
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.default, value: model.nextUpCountdown)
                Text(ItemText.episodeLabel(item, includeTitle: true)).textRole(.headline).lineLimit(2)
                if let countdown = model.nextUpCountdown {
                    ProgressView(value: 1 - Double(countdown) / Double(max(1, AppSettings.nextUpCountdown)))
                        .tint(Palette.text)
                }
                HStack(spacing: 8) {
                    Button { model.playNext() } label: { Label("Play Now", systemImage: "play.fill") }
                        .glassButton()
                        .defaultAction()
                    Button("Dismiss", action: model.dismissNextUp)
                        .glassButton()
                }
            }
            .padding(metrics.captionSize * 0.8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: metrics.layout == .tv ? 720 : metrics.layout == .regular ? 400 : 320)
        .clipShape(RoundedRectangle(cornerRadius: metrics.cardRadius * 2))
        .glassSurface(in: RoundedRectangle(cornerRadius: metrics.cardRadius * 2))
        .focusGroup()
    }
}

// MARK: Overlays

private struct StatsOverlay: View {
    let lines: [PlayerModel.StatsLine]
    @Environment(\.metrics) private var metrics

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            ForEach(lines) { line in
                GridRow {
                    Text(line.label).foregroundStyle(Palette.textSecondary)
                    Text(line.value)
                        #if !os(tvOS)
                        .textSelection(.enabled)
                        #endif
                }
            }
        }
        .font(.system(size: metrics.captionSize - 1).monospaced())
        .foregroundStyle(Palette.text)
        .padding(14)
        .frame(maxWidth: metrics.layout == .tv ? 1000 : 560, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct PlayerFailureView: View {
    let alert: AlertContent
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        StatusPanel(systemImage: "exclamationmark.triangle", title: alert.title, message: alert.message) {
            if let retryTitle = alert.retryTitle {
                Button(retryTitle, action: retry)
                    .glassButton()
                    .defaultAction()
            }
            Button("Close", action: close)
                .glassButton()
        }
        .background(Palette.videoBackground.opacity(0.6))
    }
}
