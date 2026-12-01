import AppCore
import DesignSystem
import MediaCore
import PlaybackKit
import SwiftUI

/// The song playing, full screen, with the cover as the whole point (owner, 2026-11-30): the TV
/// at a party. TV, Mac and iPad: the cover large in the middle over a dark blur of itself and the
/// song's name under it, and nothing else while it plays undisturbed. Any input brings back the
/// time (a bar nearly the screen's width) and one compact row of controls. iPhone (in the hand): the cover on top, the song, the time and the
/// controls always showing.
///
/// Apple TV, controls hidden: click plays/pauses, left/right go to the previous/next song (the
/// cover slides), down opens Up Next (a list on the right), up shows the controls. Mac: the pointer
/// shows them; Space, ⌘← and ⌘→; clicking the cover plays/pauses. iPhone and Mac: swipe the cover
/// sideways to skip. Back (Menu) closes Up Next, then the screen; Esc or the chevron on the Mac.
/// The screen stays on while it shows and the music plays.
struct NowPlayingScreen: View {
    let music: MusicPlayer
    /// Whether the neighbouring songs' covers show (remembered).
    let settings: AppSettings
    @Environment(\.metrics) private var metrics
    /// VoiceOver on: the controls never hide by themselves.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsQueue = false
    @State private var chromeVisible = true
    /// Not view state: restarting it (every focus move, every pointer move) must not redraw.
    @State private var idle = IdleTimer()
    @FocusState private var focus: NowPlayingFocus?
    /// The cover's colour, brightened: the playing bars beside the song's name.
    @State private var tint: Color?
    /// Which way the next cover slides in: forward (from the right) unless Previous was chosen.
    @State private var forward = true
    /// Counts cover changes, so the newest cover always lies on top of the one it replaces.
    @State private var coverTurn = 0

    /// How long the controls stay without input while music plays.
    static let idleDelay: Duration = .seconds(6)

    var body: some View {
        ZStack {
            NowPlayingBackdrop(url: backdropURL)
            if metrics.layout == .compact {
                compact
            } else {
                wide
            }
            if !controlsShown { wakeSurface }
        }
        .overlay(alignment: .top) { closeButton }
        .animation(Motion.chromeFade, value: controlsShown)
        .animation(.smooth(duration: 0.4), value: showsQueue)
        #if os(macOS)
        .onContinuousHover { _ in noteActivity() }
        #endif
        #if os(tvOS)
        .defaultFocus($focus, .play)
        // Play/pause is set outright as well, once the controls exist (the next update), so
        // focus never starts on whichever control the presentation happens to settle on.
        .onAppear { Task { focus = .play } }
        .onExitCommand(perform: back)
        .onPlayPauseCommand { music.togglePlayPause(); noteActivity() }
        // Moving between the controls counts as activity.
        .onChange(of: focus) { _, new in if new != .surface { noteActivity() } }
        #endif
        .onChange(of: music.isActive) { _, active in if !active { close() } }
        .onChange(of: music.isPlaying, initial: true) { _, playing in
            music.keepScreenOn(playing)
            noteActivity()
        }
        // After the slide in, the next change (a song ending by itself) goes forward again.
        .onChange(of: music.current?.id) { forward = true; coverTurn += 1 }
        .onDisappear {
            idle.cancel()
            music.keepScreenOn(false)
        }
        .task(id: music.queue.following()?.id) { prefetchNext() }
        .task(id: backdropURL) {
            let found = await BlurredArtwork.load(backdropURL)?.tint
            withAnimation(.easeInOut(duration: 0.8)) { tint = found }
        }
    }

    private func close() { music.showsNowPlaying = false }

    private var backdropURL: URL? {
        music.current.flatMap { music.artworkURL(for: $0, size: NowPlayingBackdrop.sourcePixels) }
    }

    /// The controls (and the close button) are showing.
    private var controlsShown: Bool {
        chromeVisible || !music.isPlaying || showsQueue || voiceOver || metrics.layout == .compact
    }

    // MARK: Input

    /// Restarts the idle timer and brings the controls back. Changes no view state unless they were
    /// hidden: it runs on every focus move and (Mac) pointer move.
    private func noteActivity() {
        idle.restart(after: Self.idleDelay, hideIdleChrome)
        guard !chromeVisible else { return }
        chromeVisible = true
        #if os(tvOS)
        // Once the buttons are enabled again (the next update).
        Task { focus = .play }
        #endif
    }

    private func hideIdleChrome() {
        guard music.isPlaying, !showsQueue, !voiceOver, metrics.layout != .compact else { return }
        chromeVisible = false
        #if os(tvOS)
        // The buttons are disabled while hidden; the wake surface takes focus.
        Task { focus = .surface }
        #endif
        PlatformActions.hidePointer()
    }

    /// The previous or next song, the cover sliding the matching way.
    private func skip(forward: Bool) {
        self.forward = forward
        if forward {
            if music.canSkipForward { music.next() }
        } else {
            music.previous()
        }
    }

    /// Over everything while the controls are hidden, so the screen stays all cover: the remote
    /// acts on the music directly (Apple TV), and a click or tap brings the controls back.
    private var wakeSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            #if os(tvOS)
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .surface)
            .onTapGesture { music.togglePlayPause() }
            .onMoveCommand { direction in
                switch direction {
                case .left: skip(forward: false)
                case .right: skip(forward: true)
                case .down: showsQueue = true
                default: noteActivity()
                }
            }
            #else
            .onTapGesture { noteActivity() }
            #endif
            .accessibilityHidden(true)
    }

    private func back() {
        if showsQueue { return closeQueue() }
        close()
    }

    private func closeQueue() {
        showsQueue = false
        focus = .queue
        noteActivity()
    }

    /// The next song's cover, ready before it starts (the change is one slide).
    private func prefetchNext() {
        guard let next = music.queue.following()?.item else { return }
        let coverPixels = Self.coverPixels(metrics)
        if let url = music.artworkURL(for: next, size: coverPixels) {
            ImagePipeline.shared.prefetch(url, maxPixelSize: coverPixels)
        }
        if let url = music.artworkURL(for: next, size: NowPlayingBackdrop.sourcePixels) {
            ImagePipeline.shared.prefetch(url, maxPixelSize: NowPlayingBackdrop.sourcePixels)
        }
    }

    // MARK: Layouts

    /// TV, Mac, iPad: the stage (the cover and what's under it), with Up Next beside it on the
    /// right (owner, 2026-11-30: on Apple TV too, not a row along the bottom).
    private var wide: some View {
        let tv = metrics.layout == .tv
        return HStack(spacing: metrics.screenMargin) {
            stage
            if showsQueue {
                UpNextList(music: music)
                    .frame(width: tv ? 620 : 380)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.horizontal, metrics.screenMargin)
        .padding(.top, tv ? 60 : 64)
        .padding(.bottom, tv ? 40 : 24)
    }

    /// The cover, centred a little above the middle, with the time, the song and the controls
    /// hanging under it (they take no room from it, so it never moves when they come and go).
    private var stage: some View {
        let tv = metrics.layout == .tv
        return GeometryReader { proxy in
            let side = min(proxy.size.height * 0.62, proxy.size.width * 0.62).rounded()
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height * 0.42)
            if settings.nowPlayingShowsNeighbours, !showsQueue {
                // Up to three a side, nearest first, side by side: each a little smaller and
                // darker than the one inside it, the outer ones running off the screen's edge.
                ForEach(neighbourSlots(side: side, tv: tv)) { slot in
                    neighbour(slot)
                        .position(x: center.x + slot.offset, y: center.y)
                        .zIndex(Double(-slot.rank))
                }
            }
            cover(side: side)
                .overlay(alignment: .bottom) {
                    belowCover
                        .frame(width: proxy.size.width)
                        .alignmentGuide(VerticalAlignment.bottom) { $0[.top] - (tv ? 32 : 18) }
                }
                .position(center)
        }
        .animation(.smooth(duration: 0.4), value: settings.nowPlayingShowsNeighbours)
        // The row glides along as the queue moves (each cover keeps its identity).
        .animation(reduceMotion ? .easeInOut(duration: 0.4) : .smooth(duration: 0.6), value: music.current?.id)
    }

    /// One neighbouring cover: which song, how far out (1 nearest), its size and where its centre
    /// sits from the current cover's.
    private struct NeighbourSlot: Identifiable {
        let entry: MusicQueue.Entry
        let rank: Int
        let forward: Bool
        let side: CGFloat
        let offset: CGFloat
        var id: MusicQueue.Entry.ID { entry.id }
    }

    /// The three songs before (outward to the left of the cover) and after (to the right).
    private func neighbourSlots(side: CGFloat, tv: Bool) -> [NeighbourSlot] {
        let scales: [CGFloat] = [0.5, 0.44, 0.38]
        let firstGap: CGFloat = tv ? 56 : 32
        let gap: CGFloat = tv ? 32 : 18
        func slots(_ entries: [MusicQueue.Entry], forward: Bool) -> [NeighbourSlot] {
            var result: [NeighbourSlot] = []
            var edge = side / 2 + firstGap - gap
            for (index, entry) in entries.prefix(3).enumerated() {
                let size = (side * scales[index]).rounded()
                // Side by side, never overlapping.
                let distance = edge + gap + size / 2
                result.append(NeighbourSlot(entry: entry, rank: index + 1, forward: forward, side: size,
                                            offset: forward ? distance : -distance))
                edge = distance + size / 2
            }
            return result
        }
        // Shuffled, what comes next isn't known yet: only songs already heard show (those before,
        // and those after when Previous went back).
        let ahead = music.queue.isShuffled ? Array(music.queue.replay) : Array(music.queue.upNext)
        return slots(music.queue.history.reversed(), forward: false) + slots(ahead, forward: true)
    }

    private var neighboursBinding: Binding<Bool> {
        Binding(get: { settings.nowPlayingShowsNeighbours }, set: { settings.nowPlayingShowsNeighbours = $0 })
    }

    /// A neighbouring song's cover, smaller and darker the further out, so the queue shows as
    /// art. Click or tap it to play that song (only it leaves Up Next; one before goes back
    /// there); Apple TV: left/right on the remote.
    private func neighbour(_ slot: NeighbourSlot) -> some View {
        let url = music.artworkURL(for: slot.entry.item, size: metrics.pixels(600))
        let shape = RoundedRectangle(cornerRadius: metrics.cardRadius * 1.2, style: .continuous)
        return RemoteImage(url: url, maxPixelSize: metrics.pixels(600), systemImage: "music.note")
            .frame(width: slot.side, height: slot.side)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Palette.stroke, lineWidth: 1) }
            // Dimmed with a dark veil, not transparency: solid, nothing shows through.
            .overlay { shape.fill(Palette.background.opacity([0.35, 0.5, 0.62][slot.rank - 1])) }
            .shadow(color: Palette.background.opacity(0.5), radius: 18, y: 10)
            .transition(.opacity)
            #if !os(tvOS)
            .contentShape(shape)
            .onTapGesture {
                noteActivity()
                forward = slot.forward
                music.playNow(slot.entry.id)
            }
            .help(slot.entry.item.title)
            #endif
            .accessibilityHidden(true)
    }

    /// The song right under the cover, always; then the time and the controls, which come and go
    /// together. All three span nearly the screen's width (owner, 2026-11-30): the time bar end to
    /// end, shuffle and repeat at the far left, Up Next at the far right, the transport centred.
    private var belowCover: some View {
        VStack(spacing: metrics.layout == .tv ? 22 : 12) {
            songLine
            NowPlayingTimeline(music: music, showsTimes: true)
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)
            NowPlayingControls(music: music, focus: $focus, showsQueue: $showsQueue, showsNeighbours: neighboursBinding,
                               activity: noteActivity, skip: skip)
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)
                #if os(tvOS)
                .disabled(!controlsShown)
                #endif
        }
    }

    private var compact: some View {
        VStack(spacing: 18) {
            if showsQueue {
                // A fixed gap under the close chevron, not a spacer: the list takes all the
                // height the song and controls leave (a spacer would split it with the list).
                UpNextList(music: music)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 44)
                    .transition(.opacity)
            } else {
                Spacer(minLength: 44)
                cover(side: nil)
                    .padding(.horizontal, 4)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            songInfo.frame(maxWidth: .infinity, alignment: .leading)
            NowPlayingTimeline(music: music, showsTimes: true)
            NowPlayingControls(music: music, focus: $focus, showsQueue: $showsQueue, showsNeighbours: nil,
                               activity: noteActivity, skip: skip)
                .padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
    }

    // MARK: Pieces

    /// A plain chevron at the top centre (owner, 2026-11-30: not a glass button). It puts away
    /// whatever is on top, as Back does: Up Next when it's open (it looked like it would, and
    /// closed the whole screen instead), else Now Playing. Esc does the same on the Mac.
    private var closeButton: some View {
        Button { back() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: metrics.layout == .tv ? 34 : 22, weight: .semibold))
                .foregroundStyle(Palette.text.opacity(0.55))
                .frame(width: 56, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsQueue ? "Hide Up Next" : "Close")
        .help(showsQueue ? "Hide Up Next" : "Close")
        .shortcut(.escape, modifiers: [])
        .padding(.top, metrics.layout == .regular ? 20 : metrics.layout == .compact ? 4 : 0)
        .opacity(controlsShown ? 1 : 0)
        .allowsHitTesting(controlsShown)
        #if os(tvOS)
        .hidden()
        #endif
    }

    /// Server and decode size of the cover: about the cover's size on screen, in pixels.
    static func coverPixels(_ metrics: Metrics) -> Int { metrics.pixels(900) }

    /// `side` nil: as wide as it's given, square. A new album is laid on top of the old one: the
    /// whole card (art, edge, shadow) comes in from the side the music went and settles in place,
    /// while the old card sinks back and fades under it (a cross-fade with Reduce Motion). Songs
    /// from the same album keep the card still. Click or tap: play/pause; swipe sideways: skip.
    private func cover(side: CGFloat?) -> some View {
        let url = music.current.flatMap { music.artworkURL(for: $0, size: Self.coverPixels(metrics)) }
        let shape = RoundedRectangle(cornerRadius: metrics.cardRadius * 1.5, style: .continuous)
        let travel = (side ?? 320) * 0.45 * (forward ? 1 : -1)
        let replace: AnyTransition = reduceMotion ? .opacity : .asymmetric(
            insertion: .offset(x: travel).combined(with: .scale(scale: 0.96)).combined(with: .opacity),
            removal: .scale(scale: 0.86).combined(with: .opacity))
        return ZStack {
            RemoteImage(url: url, maxPixelSize: Self.coverPixels(metrics), systemImage: "music.note")
                .aspectRatio(1, contentMode: .fill)
                .clipShape(shape)
                .overlay { shape.strokeBorder(Palette.stroke, lineWidth: 1) }
                .shadow(color: Palette.background.opacity(0.6), radius: metrics.layout == .tv ? 60 : 34, y: metrics.layout == .tv ? 28 : 16)
                .id(url)
                .zIndex(Double(coverTurn))
                .transition(replace)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(width: side, height: side)
        .scaleEffect(music.isPlaying ? 1 : 0.94)
        .animation(.spring(duration: 0.5, bounce: 0.2), value: music.isPlaying)
        .animation(reduceMotion ? .easeInOut(duration: 0.5) : .spring(duration: 0.6, bounce: 0.12), value: url)
        #if !os(tvOS)
        .contentShape(shape)
        .onTapGesture { noteActivity(); music.togglePlayPause() }
        .gesture(
            DragGesture(minimumDistance: 30)
                .onEnded { drag in
                    let dx = drag.translation.width
                    guard abs(dx) > 60, abs(dx) > abs(drag.translation.height) * 2 else { return }
                    noteActivity()
                    skip(forward: dx < 0)
                }
        )
        #endif
        .accessibilityHidden(true)
    }

    /// The song's name and artist on one small line, centred, with the playing bars in the
    /// cover's colour before it.
    @ViewBuilder
    private var songLine: some View {
        if let song = music.current {
            let size = metrics.layout == .tv ? metrics.bodySize : metrics.headlineSize
            HStack(spacing: size * 0.5) {
                EqualizerBars(playing: music.isPlaying && !music.isBuffering, color: tint ?? Palette.textSecondary)
                    .frame(width: size * 0.8, height: size * 0.75)
                (Text(song.title).foregroundStyle(Palette.text).fontWeight(.semibold)
                    + Text(MusicPlayer.artist(of: song).map { "  ·  \($0)" } ?? "").foregroundStyle(Palette.textSecondary))
                    .font(.system(size: size))
                    .lineLimit(1)
            }
            .id(song.id)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .animation(.easeInOut(duration: 0.5), value: song.id)
        }
    }

    /// iPhone: the title and artist under the cover.
    @ViewBuilder
    private var songInfo: some View {
        if let song = music.current {
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                if let artist = MusicPlayer.artist(of: song) {
                    Text(artist)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.textBody)
                        .lineLimit(1)
                }
            }
            .id(song.id)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.5), value: song.id)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Where focus is on Now Playing (Apple TV, and the keyboard elsewhere).
enum NowPlayingFocus: Hashable {
    /// The wake surface, while the controls are hidden.
    case surface
    case previous, play, next, shuffle, repeatMode, neighbours, queue
}

// MARK: Controls

/// One compact row: previous, play/pause and next centred; shuffle and repeat at its left end; the
/// output picker (iPhone, iPad) and Up Next at its right. iPhone is too narrow for that: shuffle,
/// previous, play, next and repeat spread evenly (play still centred), with the output picker and
/// Up Next under them. Bare icons, no glass. A toggle that's on is amber with a dot under it; on
/// Apple TV the focused control's name shows under it. Neither takes layout room.
private struct NowPlayingControls: View {
    let music: MusicPlayer
    var focus: FocusState<NowPlayingFocus?>.Binding
    @Binding var showsQueue: Bool
    /// The neighbouring covers' switch (TV, Mac, iPad); nil on iPhone.
    let showsNeighbours: Binding<Bool>?
    let activity: () -> Void
    /// Previous (false) or next (true), so the cover slides the right way.
    let skip: (Bool) -> Void
    @Environment(\.metrics) private var metrics

    private var tv: Bool { metrics.layout == .tv }

    var body: some View {
        Group {
            if metrics.layout == .compact {
                VStack(spacing: 22) {
                    HStack(spacing: 0) {
                        shuffle
                        Spacer(minLength: 0)
                        previous
                        Spacer(minLength: 0)
                        playPause
                        Spacer(minLength: 0)
                        next
                        Spacer(minLength: 0)
                        repeatButton
                    }
                    HStack(spacing: 18) {
                        Spacer(minLength: 0)
                        outputPicker
                        queue
                    }
                }
            } else {
                // The transport is centred on its own; the ends sit over it, so play/pause stays
                // in the middle whatever is at either side.
                ZStack {
                    HStack(spacing: tv ? 40 : 22) {
                        previous
                        playPause
                        next
                    }
                    HStack(spacing: tv ? 22 : 10) {
                        shuffle
                        repeatButton
                        Spacer(minLength: 0)
                        outputPicker
                        neighboursButton
                        queue
                    }
                }
            }
        }
        .focusGroup()
    }

    private var previous: some View {
        control("Previous", systemImage: "backward.end.fill", kind: .plain, focus: .previous) { skip(false) }
            .shortcut(.leftArrow)
    }

    private var playPause: some View {
        control(music.isPlaying ? "Pause" : "Play", systemImage: music.isPlaying ? "pause.fill" : "play.fill",
                kind: .main, focus: .play) { music.togglePlayPause() }
            .shortcut(.space, modifiers: [])
    }

    private var next: some View {
        control("Next", systemImage: "forward.end.fill", kind: .plain, focus: .next) { skip(true) }
            .shortcut(.rightArrow)
            .disabled(!music.canSkipForward)
    }

    private var shuffle: some View {
        control(music.queue.isShuffled ? "Shuffle On" : "Shuffle Off", systemImage: "shuffle",
                kind: .toggle(on: music.queue.isShuffled), focus: .shuffle) { music.setShuffled(!music.queue.isShuffled) }
    }

    private var repeatButton: some View {
        control(repeatTitle, systemImage: music.queue.repeatMode == .one ? "repeat.1" : "repeat",
                kind: .toggle(on: music.queue.repeatMode != .off), focus: .repeatMode) { music.cycleRepeat() }
    }

    private var queue: some View {
        control(showsQueue ? "Hide Up Next" : "Up Next", systemImage: "music.note.list",
                kind: .toggle(on: showsQueue), focus: .queue) { showsQueue.toggle() }
    }

    @ViewBuilder
    private var neighboursButton: some View {
        if let showsNeighbours {
            control(showsNeighbours.wrappedValue ? "Hide Previous and Next" : "Show Previous and Next",
                    systemImage: "rectangle.split.3x1", kind: .toggle(on: showsNeighbours.wrappedValue),
                    focus: .neighbours) { showsNeighbours.wrappedValue.toggle() }
        }
    }

    @ViewBuilder
    private var outputPicker: some View {
        #if os(iOS)
        RoutePicker()
            .frame(width: 40, height: 40)
            .accessibilityLabel("Output")
        #endif
    }

    private var repeatTitle: String {
        switch music.queue.repeatMode {
        case .off: "Repeat Off"
        case .all: "Repeat All"
        case .one: "Repeat One"
        }
    }

    private func control(_ title: String, systemImage: String, kind: TransportButtonStyle.Kind, focus value: NowPlayingFocus,
                         action: @escaping () -> Void) -> some View {
        Button { activity(); action() } label: {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(TransportButtonStyle(kind: kind, title: title))
        .help(title)
        .focused(focus, equals: value)
    }
}

private struct TransportButtonStyle: ButtonStyle {
    enum Kind: Equatable {
        /// Play/pause: a solid white circle (amber when focused, like Play everywhere).
        case main
        case plain
        case toggle(on: Bool)
    }

    let kind: Kind
    let title: String

    func makeBody(configuration: Configuration) -> some View {
        TransportButtonBody(configuration: configuration, kind: kind, title: title)
    }
}

private struct TransportButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: TransportButtonStyle.Kind
    let title: String
    @Environment(\.metrics) private var metrics
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tv: Bool { metrics.layout == .tv }
    /// The play circle's diameter: compact, the cover is the big thing.
    private var mainSize: CGFloat { tv ? 76 : metrics.layout == .compact ? 72 : 46 }
    /// The other icons' point size.
    private var iconSize: CGFloat { tv ? 28 : metrics.layout == .compact ? 22 : 16 }
    private var dotSize: CGFloat { tv ? 6 : 4 }
    private var gap: CGFloat { tv ? 6 : 3 }

    var body: some View {
        glyph
            // The on-dot and (TV) the focused name hang under the icon without taking layout room,
            // so every icon in the row shares one centre line.
            .overlay(alignment: .bottom) {
                VStack(spacing: gap * 1.5) {
                    if case .toggle = kind {
                        Circle()
                            .fill(isOn ? Palette.accent : .clear)
                            .frame(width: dotSize, height: dotSize)
                    }
                    if tv {
                        Text(title)
                            .font(.system(size: metrics.captionSize, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .opacity(isFocused ? 1 : 0)
                    }
                }
                .fixedSize()
                .alignmentGuide(VerticalAlignment.bottom) { $0[.top] - gap }
            }
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(scale)
            .animation(Motion.focus(reduced: reduceMotion), value: isFocused)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var glyph: some View {
        if kind == .main {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: mainSize * 0.36, weight: .bold))
                .foregroundStyle(isFocused ? Palette.onAccent : Palette.onPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: mainSize, height: mainSize)
                .background(Circle().fill(isFocused ? Palette.accent : Palette.primaryFill))
                .shadow(color: Palette.background.opacity(isFocused && tv ? 0.5 : 0), radius: 16, y: 8)
        } else {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isOn ? Palette.accent : Palette.text)
                .frame(width: iconSize * 2, height: iconSize * 2)
                // Focus (TV, keyboard): a soft glass disc behind the icon.
                .background(Circle().fill(isFocused ? Palette.glass : .clear))
        }
    }

    private var isOn: Bool { kind == .toggle(on: true) }

    private var scale: CGFloat {
        if configuration.isPressed { return 0.92 }
        return isFocused && tv && !reduceMotion ? 1.12 : 1
    }
}

/// The song's time: a slim white bar on a faint track, the times under it in monospaced figures
/// (`showsTimes`; they keep their room either way, so nothing shifts). Drag along it to seek where
/// there's a pointer or touch; VoiceOver adjusts it by 10 s.
private struct NowPlayingTimeline: View {
    let music: MusicPlayer
    let showsTimes: Bool
    @State private var dragging: Double?
    @Environment(\.metrics) private var metrics

    var body: some View {
        let duration = max(music.duration, 0.1)
        let time = dragging ?? music.currentTime
        let barHeight: CGFloat = metrics.layout == .regular ? 4 : 6
        VStack(spacing: metrics.layout == .tv ? 10 : 6) {
            GeometryReader { proxy in
                let fraction = min(1, max(0, time / duration))
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.text.opacity(0.2))
                    Capsule().fill(Palette.text.opacity(0.9)).frame(width: proxy.size.width * fraction)
                }
                .frame(height: dragging == nil ? barHeight : barHeight * 1.8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                #if !os(tvOS)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            dragging = min(1, max(0, drag.location.x / max(proxy.size.width, 1))) * duration
                        }
                        .onEnded { _ in
                            if let target = dragging { music.seek(to: target) }
                            dragging = nil
                        }
                )
                #endif
                .animation(.easeOut(duration: 0.15), value: dragging == nil)
            }
            // Taller than the bar where it can be dragged: an easy target.
            .frame(height: metrics.layout == .tv ? barHeight : 18)
            HStack {
                Text(ItemText.clock(time))
                Spacer()
                Text("-" + ItemText.clock(max(0, music.duration - time)))
            }
            .font(.system(size: metrics.captionSize, design: .monospaced))
            .foregroundStyle(Palette.textSecondary)
            .opacity(showsTimes || dragging != nil ? 1 : 0)
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(ItemText.spokenDuration(time))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: music.seek(to: min(duration, music.currentTime + 10))
            case .decrement: music.seek(to: max(0, music.currentTime - 10))
            @unknown default: break
            }
        }
    }
}

// MARK: Up next

/// TV, Mac, iPad (beside the cover) and iPhone (in its place): the queue as a system list; swipe a
/// song left to remove it (Apple TV: long press). Put away by the chevron at the top, Esc, Back,
/// or the Up Next button.
private struct UpNextList: View {
    let music: MusicPlayer
    @Environment(\.metrics) private var metrics
    @Environment(PlaylistCoordinator.self) private var playlistCoordinator
    /// Apple TV: the list opens on its first song (what plays next), not on whichever row is
    /// nearest the button focus came from.
    @FocusState private var focusedRow: MusicQueue.Entry.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.bodySize * 0.6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Up Next").textRole(.rowTitle).foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                if !queueSongs.isEmpty {
                    Button { playlistCoordinator.newPlaylist(with: queueSongs) } label: {
                        Label("Save as Playlist", systemImage: "text.badge.plus")
                    }
                    .buttonStyle(ListRowButtonStyle())
                    .fixedSize()
                    .textRole(.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .help("Save the song playing and Up Next as a new playlist")
                }
            }
            if music.queue.upNext.isEmpty {
                Text(music.queue.repeatMode == .all ? "The queue starts over after this song." : "Nothing after this song.")
                    .textRole(.body)
                    .foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
            } else {
                // A system list: swipe a song left for Remove.
                List {
                    ForEach(music.queue.upNext) { entry in
                        QueueRow(music: music, entry: entry)
                            .focused($focusedRow, equals: entry.id)
                            .id(entry.id)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                            #if !os(tvOS)
                            .listRowSeparator(.hidden)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { music.remove(entry.id) } label: {
                                    Label("Remove", systemImage: "xmark")
                                }
                            }
                            #endif
                    }
                }
                .listStyle(.plain)
                #if os(tvOS)
                .defaultFocus($focusedRow, music.queue.upNext.first?.id)
                #endif
                #if !os(tvOS)
                .scrollContentBackground(.hidden)
                #endif
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .onAppear {
                    // Once the rows exist (the next update).
                    Task { focusedRow = music.queue.upNext.first?.id }
                }
                #endif
            }
        }
        .focusGroup()
    }

    /// The song playing and Up Next, as a playlist can hold them: songs, from the playing song's
    /// server (a playlist belongs to one server).
    private var queueSongs: [MediaItem] {
        guard let current = music.queue.current?.item else { return [] }
        let songs = [current] + music.queue.upNext.map(\.item)
        var seen = Set<ItemID>()
        return songs.filter { $0.type == .track && $0.id.serverID == current.id.serverID && seen.insert($0.id).inserted }
    }
}

private struct QueueRow: View {
    let music: MusicPlayer
    let entry: MusicQueue.Entry
    @Environment(\.metrics) private var metrics

    var body: some View {
        let size: CGFloat = metrics.layout == .tv ? 64 : 44
        Button { music.playNow(entry.id) } label: {
            HStack(spacing: metrics.bodySize * 0.8) {
                RemoteImage(url: music.artworkURL(for: entry.item, size: 120), maxPixelSize: 120, systemImage: "music.note")
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.item.title).textRole(.body).foregroundStyle(Palette.text).lineLimit(1)
                    if let artist = MusicPlayer.artist(of: entry.item) {
                        Text(artist).textRole(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(ItemText.clock(entry.item.duration ?? 0)).textRole(.caption).monospacedDigit().foregroundStyle(Palette.textTertiary)
            }
        }
        .buttonStyle(ListRowButtonStyle())
        .contextMenu {
            Button(role: .destructive) { music.remove(entry.id) } label: { Label("Remove from Queue", systemImage: "minus.circle") }
        }
        .accessibilityHint("Plays this song now; the rest of Up Next stays")
    }
}
