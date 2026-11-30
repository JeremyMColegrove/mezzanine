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
                LaunchLogoView()
            case .signedOut:
                OnboardingFlow()
                    .transition(.opacity)
            case .signedIn:
                if let library = model.library {
                    SignedInRoot(library: library)
                        .transition(.opacity)
                } else {
                    LaunchLogoView()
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.metrics) private var metrics

    var body: some View {
        ZStack {
            if !introFinished {
                LaunchLogoView()
                    .transition(.opacity)
            } else if needsSetup {
                SetupScreen(library: library) { setupDone = true }
                    .transition(.opacity)
            } else {
                MainShell(library: library)
                    #if os(tvOS)
                    // Focus can't stay behind the player (Back there would close the app).
                    .disabled(library.nowPlaying != nil || library.music.showsNowPlaying)
                    #endif
                    // Not drawn at all under the player once it covers the screen: the shell's
                    // pictures, glass and animations would otherwise be composited behind every
                    // video frame. It stays alive, so Back returns to the same place.
                    .opacity(shellHidden ? 0 : 1)
                    .transition(.opacity)
            }
            if library.music.showsNowPlaying, library.nowPlaying == nil {
                NowPlayingScreen(music: library.music)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(5)
            }
            if let player = library.nowPlaying {
                PlayerScreen(model: player)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: introFinished)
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
        .errorAlert($library.alert)
        .environment(library)
        .task {
            // About 2 s, as the cache loads and servers connect; a moment under Reduce Motion. Then
            // up to a second more for Home's first read, so Home appears whole rather than
            // filling in under the crossfade.
            try? await Task.sleep(for: reduceMotion ? .milliseconds(400) : Motion.logoDuration)
            for _ in 0..<20 where !library.home.hasLoaded {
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
