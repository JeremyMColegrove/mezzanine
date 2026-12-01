import AppCore
import DesignSystem
import SwiftUI

/// The whole app, for every platform: the launch logo, onboarding, then Home. Each app target
/// puts this in its window with the `AppModel` in the environment.
public struct AppRoot: View {
    @Environment(AppModel.self) private var model

    public init() {}

    public var body: some View {
        @Bindable var model = model
        ZStack {
            Palette.background.ignoresSafeArea()
            switch model.phase {
            case .launching:
                LaunchLogoView(mode: model.settings.mode)
            case .signedOut:
                OnboardingFlow()
                    .transition(.opacity)
            case .signedIn:
                if let library = model.library {
                    SignedInRoot(library: library)
                        .transition(.opacity)
                } else {
                    LaunchLogoView(mode: model.settings.mode)
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: phaseKey)
        .adaptiveMetrics()
        .preferredColorScheme(.dark)
        .tint(Palette.accent)
        #if !os(tvOS)
        // Not on Apple TV: a fixed text colour stops system rows (settings, menus) from turning
        // their text dark on the white focused background. Dark mode's own text is white anyway.
        .foregroundStyle(Palette.text)
        #endif
        .errorAlert($model.alert)
        .sheet(isPresented: $model.showsUserSwitcher) {
            UserSwitcherScreen()
                .adaptiveMetrics()
                .preferredColorScheme(.dark)
        }
    }

    private var phaseKey: Int {
        switch model.phase {
        case .launching: 0
        case .signedOut: 1
        case .signedIn: 2
        }
    }
}

/// Signed in: the logo while the cache opens and servers connect, then the first-sync setup
/// screen (first launch only), then the app. The player covers everything while it plays.
struct SignedInRoot: View {
    @Bindable var library: LibraryModel
    @State private var introFinished = false
    /// Set when the first-sync screen showed, so it hands over to Home only once there's something.
    @State private var setupDone = false
    /// The player covers the screen: the shell underneath isn't drawn.
    @State private var shellHidden = false
    /// Playlist sheets, the toast, and opening a playlist from anywhere.
    @State private var playlistCoordinator = PlaylistCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.metrics) private var metrics

    var body: some View {
        ZStack {
            if !introFinished {
                LaunchLogoView(mode: library.mode)
                    .transition(.opacity)
            } else if needsSetup {
                SetupScreen(library: library) { setupDone = true }
                    .transition(.opacity)
            } else {
                MainShell(library: library)
                    // A new shell per mode: its sections, pages and scroll positions start fresh.
                    .id(library.mode)
                    // Not drawn at all under the player once it covers the screen: the shell's
                    // pictures, glass and animations would otherwise be composited behind every
                    // video frame. It stays alive, so Back returns to the same place.
                    .opacity(shellHidden ? 0 : 1)
                    .transition(.opacity)
            }
            #if !os(tvOS)
            if library.music.showsNowPlaying, library.nowPlaying == nil {
                NowPlayingScreen(music: library.music, settings: library.settings)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(5)
            }
            if let player = library.nowPlaying {
                PlayerScreen(model: player)
                    .transition(.opacity)
                    .zIndex(10)
            }
            #endif
            modeSwitchLogo
        }
        .animation(.easeInOut(duration: 0.4), value: introFinished)
        .animation(.easeInOut(duration: 0.4), value: library.isSwitchingMode)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35), value: library.music.showsNowPlaying)
        // In quickly; out more slowly, from the player's black (it faded to black first) to Home.
        .animation(.easeInOut(duration: library.nowPlaying == nil ? 0.5 : 0.25), value: library.nowPlaying?.id)
        // Hidden once the player has faded in over it; shown again as soon as the player starts
        // fading out (synchronously, so the shell is there in the fade's first frame).
        .onChange(of: library.nowPlaying == nil) { _, closed in
            guard closed else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { shellHidden = false }
        }
        .task(id: library.nowPlaying?.id) {
            guard library.nowPlaying != nil else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled, library.nowPlaying != nil { shellHidden = true }
        }
        #if os(tvOS)
        .playlistPresentation(library, coordinator: playlistCoordinator, isActive: !coverShown.wrappedValue)
        #else
        .playlistPresentation(library, coordinator: playlistCoordinator)
        #endif
        #if os(tvOS)
        // Apple TV: the player and Now Playing are one system full-screen presentation, not
        // layers over the shell. It keeps focus to itself (Back can't fall through to Home's first
        // page and close the app) and the focus engine gives focus back, on the way out, to what
        // was focused under it: the song row or Play button, not the top of the page. One cover
        // for both, since tvOS can't present one while dismissing the other (a video started from
        // Now Playing); the video ending shows Now Playing again in place.
        .fullScreenCover(isPresented: coverShown) {
            ZStack {
                if let player = library.nowPlaying {
                    PlayerScreen(model: player)
                        .transition(.opacity)
                        .zIndex(10)
                } else if library.music.showsNowPlaying {
                    NowPlayingScreen(music: library.music, settings: library.settings)
                        .transition(.opacity)
                }
                // The shell's copy is under the cover.
                modeSwitchLogo
            }
            .animation(.easeInOut(duration: 0.25), value: library.nowPlaying?.id)
            .animation(.easeInOut(duration: 0.4), value: library.isSwitchingMode)
            // The shell can't present an alert while the cover is up: this one shows it instead.
            .errorAlert($library.alert)
            // Save Queue as Playlist from Up Next, and its toast.
            .playlistPresentation(library, coordinator: playlistCoordinator, isActive: coverShown.wrappedValue)
        }
        #endif
        .errorAlert($library.alert)
        .environment(library)
        .environment(playlistCoordinator)
        .task {
            // About 2 s, as the cache loads and servers connect; a moment under Reduce Motion. Then
            // up to a second more for Home's first read, so Home appears whole rather than
            // filling in under the crossfade.
            try? await Task.sleep(for: reduceMotion ? .milliseconds(400) : Motion.logoDuration)
            for _ in 0..<20 where !(library.mode == .watch ? library.home.hasLoaded : library.musicHome.hasLoaded) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            introFinished = true
        }
        // The first hero's pictures, as soon as its server connects (usually during the logo).
        .task(id: firstHeroKey) {
            guard !introFinished, let item = library.home.featured.first else { return }
            library.prefetchHero(item, metrics: metrics)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: library.appBecameActive()
            case .background: library.appEnteredBackground()
            default: break
            }
        }
    }

    /// Switching between Watch and Listen: the launch logo again, over everything, while what
    /// played fades out and the other mode loads (owner, 2026-11-30).
    @ViewBuilder private var modeSwitchLogo: some View {
        if library.isSwitchingMode {
            ZStack {
                Palette.background.ignoresSafeArea()
                // The mode is still the one being left here; the logo keeps the target it was
                // shown with, so it doesn't flip back as the mode changes under its fade.
                LaunchLogoView(mode: library.mode.other, from: library.mode)
            }
            .transition(.opacity)
            .zIndex(20)
        }
    }

    #if os(tvOS)
    /// The cover is up while a video plays or Now Playing shows. The screens close themselves
    /// (the player fades to black first), so the setter only records a system dismissal.
    private var coverShown: Binding<Bool> {
        Binding(
            get: { library.nowPlaying != nil || library.music.showsNowPlaying },
            set: { shown in
                if !shown, library.nowPlaying == nil { library.music.showsNowPlaying = false }
            })
    }
    #endif

    /// Changes when the first hero title or its server's connection does.
    private var firstHeroKey: String {
        guard let item = library.home.featured.first else { return "" }
        return "\(item.id)|\(library.connectedBackend(for: item.id.serverID) != nil)"
    }

    /// First launch: nothing cached yet. Once Home has shown it never comes back this session.
    private var needsSetup: Bool {
        !setupDone && library.libraries.isEmpty
    }
}
