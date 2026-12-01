import AppCore
import DesignSystem
import LibraryStore
import MediaCore
import SwiftUI

/// Pages pushed on a tab's navigation stack.
enum Route: Hashable {
    case item(ItemID)
    case person(String)
    case settings
    /// A settings category's page (Apple TV, iPhone, narrow Mac windows).
    case settingsCategory(SettingsCategory)
    /// Apple TV: the list of values for one setting.
    case settingsChoice(SettingsChoice)
    /// Settings > About: the app's licence, its terms of use, the acknowledgements and each component's licence.
    case legal(LegalPage)
    /// The search page, scoped to the tab it was opened from.
    case search(SearchScope)
    /// A playlist's page.
    case playlist(PlaylistID)
}

/// The app's sections. Watch: Home, Movies, TV Shows. Listen: Home, Playlists, Songs, Albums, Artists. A
/// section shows only when a library of its kind exists. Search is the tab view's search tab on
/// every device.
enum MainTab: Hashable, CaseIterable {
    /// Left of Home, one step away: the user, Watch / Listen, Settings (owner, 2026-11-30).
    case profile
    case home, playlists, movies, shows, songs, albums, artists, search
    /// iPhone: the tab bar's Watch / Listen switch. Never selected: choosing it switches.
    case switchMode

    var title: String {
        switch self {
        case .profile: "Profile"
        case .home: "Home"
        case .playlists: "Playlists"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .songs: "Songs"
        case .albums: "Albums"
        case .artists: "Artists"
        case .search: "Search"
        case .switchMode: "Switch"
        }
    }

    var systemImage: String {
        switch self {
        case .profile: "person.crop.circle"
        case .home: "house.fill"
        case .playlists: "music.note.list"
        case .movies: "film"
        case .shows: "tv"
        case .songs: "music.note"
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .search: "magnifyingglass"
        case .switchMode: "arrow.left.arrow.right"
        }
    }

    /// Home opens on a full-bleed hero that the top bar floats over.
    var hasHero: Bool { self == .home }

    /// The mode the section belongs to (nil: both have it).
    var mode: AppMode? {
        switch self {
        case .movies, .shows: .watch
        case .playlists, .songs, .albums, .artists: .listen
        case .profile, .home, .search, .switchMode: nil
        }
    }

    /// The kind of library behind the section.
    var libraryType: ItemType? {
        switch self {
        case .movies: .movie
        case .shows: .show
        case .playlists, .songs, .albums, .artists: .artist
        case .profile, .home, .search, .switchMode: nil
        }
    }

    /// What the section's grid lists.
    var itemType: ItemType? {
        switch self {
        case .movies: .movie
        case .shows: .show
        case .songs: .track
        case .albums: .album
        case .artists: .artist
        case .profile, .home, .playlists, .search, .switchMode: nil
        }
    }
}

extension AppMode {
    /// Mac toolbar: the mode in use.
    var toolbarImage: String {
        switch self {
        case .watch: "tv"
        case .listen: "music.note"
        }
    }

    /// The switch's icon, for the mode it switches to.
    var systemImage: String {
        switch self {
        case .watch: "play.tv"
        case .listen: "headphones"
        }
    }

    /// How long the logo covers a switch: the launch logo's time, a moment under Reduce Motion.
    /// Public: the Mac app's View → Watch / Listen uses it too.
    public static func switchDuration(reduceMotion: Bool) -> Duration {
        reduceMotion ? .milliseconds(500) : Motion.logoDuration
    }
}

/// Starts a switch between Watch and Listen (the logo covers it; see `LibraryModel.switchMode`).
@MainActor
func switchMode(_ library: LibraryModel, to target: AppMode? = nil, reduceMotion: Bool) {
    Task { await library.switchMode(to: target, minimumDuration: AppMode.switchDuration(reduceMotion: reduceMotion)) }
}

/// Signed in: the system's tab view on every device, each tab with its own page stack.
struct MainShell: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var model
    @Environment(PlaylistCoordinator.self) private var playlistCoordinator
    @State private var tab: MainTab = .home
    @State private var paths: [MainTab: [Route]] = [:]
    /// Each library tab's chosen library (nil: all of that kind, merged).
    @State private var selectedLibraries: [MainTab: Library] = [:]
    /// Apple TV: the tab just chosen in the top bar. Each tab has its own bar, so the one that was
    /// pressed goes away with the old page, and focus would fall to the avatar; the new bar puts
    /// it back on this tab.
    @State private var tabToFocus: MainTab?
    /// A page is scrolling down: the floating mini player shrinks (Apple Music's pill).
    @State private var miniPlayerCollapsed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// One navigation on every device (owner, 2026-11-30): the system's tab view, drawn the
    /// platform's way (iPhone's bottom bar, iPad's and Apple TV's top bar, the Mac's toolbar),
    /// with Search as its search tab. Each tab has its
    /// own page stack (`pages(for:)`).
    var body: some View {
        TabView(selection: Binding(get: { tab }, set: { chosen in
            // The switch is a tab only to sit in the bar: choosing it switches and leaves the tab be.
            if chosen == .switchMode { switchMode(library, reduceMotion: reduceMotion) } else { tab = chosen }
        })) {
            ForEach(tabs, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab, role: tab == .search ? .search : nil) {
                    stack(for: tab)
                }
            }
            // Watch / Listen isn't a tab any more; it needs a new home (owner, 2026-11-30).
        }
        #if os(iOS)
        // Apple Music's pill: the tab bar's accessory, and the bar shrinks while scrolling down.
        .modifier(MusicAccessoryModifier(music: library.music, active: library.mode == .listen && usesTabBarAccessory))
        #endif
        #if os(macOS)
        // The pill floats over the page; the banner keeps its own room at the bottom.
        .overlay(alignment: .bottom) {
            if library.mode == .listen, MusicBottomPlayer.style == .pill {
                MusicMiniBar(music: library.music, collapsed: miniPlayerCollapsed)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if library.mode == .listen, MusicBottomPlayer.style == .banner { MusicBanner(music: library.music) }
        }
        .animation(.smooth(duration: 0.35), value: library.music.current == nil)
        // Mac pages aren't in a SwiftUI navigation stack (see `MacPageStack`): Back is ours.
        .toolbar {
            if canGoBack, library.nowPlaying == nil, !library.music.showsNowPlaying {
                ToolbarItem(placement: .navigation) {
                    Button { paths[tab]?.removeLast() } label: { Label("Back", systemImage: "chevron.left") }
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back (⌘[)")
                }
            }
        }
        .toolbar(removing: .title)
        #endif
        .onChange(of: tab) { miniPlayerCollapsed = false }
        .onChange(of: model.pendingLink, initial: true) { _, link in open(link) }
        .onChange(of: playlistCoordinator.opening) { _, id in openPlaylist(id) }
    }

    #if os(macOS)
    private var canGoBack: Bool { !(paths[tab] ?? []).isEmpty }
    #endif

    /// A Top Shelf tile (or another `mezzanine://` link): play straight away, or open the page on Home.
    /// Both are Watch's: in Listen, the switch happens first and the new shell opens the link.
    private func open(_ link: AppLink?) {
        guard let link else { return }
        guard library.mode == .watch else {
            switchMode(library, to: .watch, reduceMotion: reduceMotion)
            return
        }
        model.pendingLink = nil
        switch link {
        case let .play(id):
            library.play(PlayRequest(item: id))
        case let .show(id):
            library.nowPlaying?.close()
            tab = .home
            paths[.home] = [.item(id)]
        }
    }

    /// A playlist's page on the tab that's showing (a toast's View, a playlist just made), over
    /// Now Playing if it was up.
    private func openPlaylist(_ id: PlaylistID?) {
        guard let id else { return }
        playlistCoordinator.opening = nil
        library.music.showsNowPlaying = false
        let target = tab == .switchMode ? MainTab.home : tab
        if paths[target]?.last != .playlist(id) { paths[target, default: []].append(.playlist(id)) }
    }

    #if os(iOS)
    /// iPhone on iOS 26.1+: the mini player is the tab bar's accessory, as in Apple Music. iPad
    /// (its tab bar is at the top) and earlier systems use the floating pill.
    private var usesTabBarAccessory: Bool {
        guard #available(iOS 26.1, *) else { return false }
        return sizeClass == .compact
    }
    #endif

    /// The mode's sections that have a library.
    private var tabs: [MainTab] {
        let types = Set(library.libraries.map(\.type))
        return MainTab.allCases.filter { tab in
            if tab == .switchMode { return false }
            if let mode = tab.mode, mode != library.mode { return false }
            guard let type = tab.libraryType else { return true }
            return types.contains(type)
        }
    }

    private func tabRoot(_ tab: MainTab) -> some View {
        TabRoot(tab: tab, tabs: tabs, selection: Binding(get: { self.tab }, set: { chosen in
                    #if os(tvOS)
                    tabToFocus = chosen
                    #endif
                    self.tab = chosen
                }), focusRequest: $tabToFocus, library: library,
                selectedLibrary: Binding(get: { selectedLibraries[tab] }, set: { selectedLibraries[tab] = $0 }))
    }

    /// The tab's pages: a navigation stack, or on the Mac AppKit's page controller (its swipe).
    @ViewBuilder
    private func pages(for tab: MainTab) -> some View {
        let path = Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })
        #if os(macOS)
        MacPageStack(path: path,
                     root: { AnyView(tabRoot(tab)) },
                     destination: { AnyView(destination($0)) })
            .environment(\.closePage, ClosePageAction { paths[tab]?.popLast() })
        #else
        NavigationStack(path: path) {
            tabRoot(tab)
                .edgeToEdgeOnTV()
                .navigationDestination(for: Route.self) { route in
                    destination(route)
                        .edgeToEdgeOnTV()
                }
        }
        #endif
    }

    private func stack(for tab: MainTab) -> some View {
        pages(for: tab)
        .edgeToEdgeOnTV()
        #if os(iOS)
        // The floating mini player above the tab bar, on every tab's pages (Listen only: Watch has
        // no music). iPhone on 26.1+ has the tab bar's accessory instead (`MusicAccessoryModifier`).
        // The space it keeps stays the same as it shrinks, so the page doesn't jump.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if library.mode == .listen, !usesTabBarAccessory, library.music.current != nil {
                MusicBottomPlayer(music: library.music, collapsed: miniPlayerCollapsed)
                    .frame(height: MusicBottomPlayer.style == .pill ? 62 : MusicBanner.height, alignment: .bottom)
            }
        }
        .animation(.smooth(duration: 0.35), value: library.music.current == nil)
        #endif
        .collapsesOnScroll($miniPlayerCollapsed)
        .environment(\.openRoute, OpenRouteAction { route in paths[tab, default: []].append(route) })
        // Mac: Mezzanine → Settings… (⌘,) opens the page on the tab that's showing.
        .onChange(of: model.showsSettings) { _, shows in
            guard shows, tab == self.tab else { return }
            model.showsSettings = false
            if paths[tab]?.last != .settings { paths[tab, default: []].append(.settings) }
        }
        #if DEBUG
        .task { await DebugAutoplay.run(library) { paths[.home, default: []] = [.item($0)] } }
        #endif
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case let .item(id):
            DetailScreen(model: ItemDetailModel(id: id, library: library))
        case let .person(name):
            BrowseScreen(model: BrowseModel(scope: .person(name), store: library.store), title: name)
        case .settings:
            SettingsScreen()
        case let .settingsCategory(category):
            SettingsCategoryScreen(category: category)
        case let .settingsChoice(choice):
            SettingsChoiceScreen(choice: choice)
        case .legal(.acknowledgements):
            AcknowledgementsScreen()
        case let .legal(page):
            LegalTextScreen(page: page)
        case let .search(scope):
            SearchScreen(library: library, scope: scope)
        case let .playlist(id):
            PlaylistScreen(id: id)
        }
    }
}

/// The first page of a tab, with the top bar (TV, Mac) or a compact header (iPhone).
private struct TabRoot: View {
    let tab: MainTab
    let tabs: [MainTab]
    @Binding var selection: MainTab
    /// The tab to focus once this page's bar appears (it was just chosen).
    @Binding var focusRequest: MainTab?
    let library: LibraryModel
    @Binding var selectedLibrary: Library?
    @State private var scrolled = false
    @Namespace private var searchNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        page
            // iPhone's Search tab keeps the system search bar.
            #if !os(macOS)
            .hidesNavigationChrome(tab != .search)
            #endif
            .background(Palette.background)
    }

    @ViewBuilder
    private var page: some View {
        content
            .tracksScrolled($scrolled)
            #if os(macOS)
            // The tabs are in the window's toolbar; the page starts just below it.
            .environment(\.pageTopInset, PlatformActions.topBarHeight)
            #endif
    }

    private var topBar: some View {
        TopBar(tabs: tabs, selection: $selection, focusRequest: $focusRequest, scrolled: scrolled,
               switchTarget: library.availableModes.count > 1 ? library.mode.other : nil,
               onSwitch: { switchMode(library, reduceMotion: reduceMotion) }) {
            TopBarActions(tab: tab, searching: false, namespace: searchNamespace, onSearch: { _ in }) {
                if tab == .playlists {
                    PlaylistOptionsMenu(playlists: library.playlists)
                } else if let model = optionsModel {
                    BrowseOptionsMenu(model: model, libraries: libraries, selectedLibrary: $selectedLibrary, allTitle: tab.title)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .home:
            switch library.mode {
            case .watch: HomeScreen(library: library)
            case .listen: MusicHomeScreen(library: library)
            }
        case .playlists:
            // Sort and filter in the page's header on every device (the tab bar has no room).
            PlaylistsScreen(library: library, optionsInHeader: true)
        case .profile:
            ProfileScreen(library: library)
        case .search:
            SearchScreen(library: library, scope: SearchScope(tab: .search, mode: library.mode))
        case .switchMode:
            EmptyView()
        case .movies, .shows, .songs, .albums, .artists:
            if let model = browseModel {
                BrowseScreen(model: model, title: currentLibrary?.title ?? tab.title,
                             optionsInHeader: true, libraries: libraries, selectedLibrary: $selectedLibrary,
                             layout: tab == .songs ? .songs : .grid)
                    .id(ObjectIdentifier(model))
            }
        }
    }

    /// This tab's libraries (several servers, or several libraries of one kind).
    private var libraries: [Library] {
        guard let type = tab.libraryType else { return [] }
        return library.libraries.filter { $0.type == type }
    }

    /// The chosen library, while it still exists.
    private var currentLibrary: Library? {
        selectedLibrary.flatMap { libraries.contains($0) ? $0 : nil }
    }

    /// A library tab's grid: one library, or every library of the kind merged.
    private var browseModel: BrowseModel? {
        guard let type = tab.libraryType, let itemType = tab.itemType else { return nil }
        if let selected = currentLibrary {
            return library.browseModel("library|\(selected.serverID)|\(selected.id)|\(itemType.rawValue)",
                                       scope: .library(selected, listing: itemType))
        }
        return library.browseModel("all|\(type.rawValue)|\(itemType.rawValue)", scope: .allLibraries(ofType: type, listing: itemType))
    }

    /// What the top bar's sort and filter button acts on: the tab's grid (Home has none).
    private var optionsModel: BrowseModel? {
        #if os(iOS)
        nil
        #else
        browseModel
        #endif
    }
}

/// The top bar's right end: search, then sort and filter at the very edge (owner, 2026-11-29).
/// Search opens the search page scoped to this tab (⌘F): pushed on Apple TV, a layer over the tab
/// on the Mac, where this button grows into the search field.
private struct TopBarActions<Options: View>: View {
    let tab: MainTab
    /// Mac: the search layer is open (the field, not this button, is where the shape lives).
    let searching: Bool
    let namespace: Namespace.ID
    let onSearch: (SearchScope) -> Void
    let options: Options
    @Environment(\.openRoute) private var openRoute

    init(tab: MainTab, searching: Bool, namespace: Namespace.ID, onSearch: @escaping (SearchScope) -> Void,
         @ViewBuilder options: () -> Options) {
        self.tab = tab
        self.searching = searching
        self.namespace = namespace
        self.onSearch = onSearch
        self.options = options()
    }

    @Environment(LibraryModel.self) private var library

    var body: some View {
        HStack(spacing: 12) {
            #if os(tvOS)
            NowPlayingButton(music: library.music)
            #endif
            Button {
                #if os(macOS)
                onSearch(SearchScope(tab: tab, mode: library.mode))
                #else
                openRoute(.search(SearchScope(tab: tab, mode: library.mode)))
                #endif
            } label: { GlassIcon("Search", systemImage: "magnifyingglass") }
                .glassIconButton()
                .matchedGeometryEffect(id: SearchScope.fieldID, in: namespace, properties: .frame, isSource: !searching)
                .shortcut("f")
                .help(tab == .home ? "Search (⌘F)" : "Search \(tab.title) (⌘F)")
            options
        }
    }
}

/// The profile menu, tabs and sync state on the left; search and sort/filter on the right.
/// Focus moves in and out of it by position (owner, 2026-11-29): up from a poster lands on
/// whatever is above it, not always on the selected tab.
struct TopBar<Actions: View>: View {
    let tabs: [MainTab]
    @Binding var selection: MainTab
    /// A tab just chosen (in the previous page's bar): this bar focuses it as it appears.
    var focusRequest: Binding<MainTab?>?
    /// The page under it has scrolled: the bar goes away until it scrolls back up (see `tracksScrolled`).
    var scrolled = false
    /// The mode the switch after the tabs goes to (nil: the account has only one).
    var switchTarget: AppMode?
    var onSwitch: () -> Void = {}
    let actions: Actions
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics
    @FocusState private var accountFocused: Bool
    @FocusState private var focusedTab: MainTab?
    /// The system glass buttons' height (Search): the tabs' bubble matches it, since the system's
    /// padding differs by platform (much taller on Apple TV; owner, 2026-11-30).
    @State private var controlHeight: CGFloat = 0

    init(tabs: [MainTab], selection: Binding<MainTab>, focusRequest: Binding<MainTab?>? = nil, scrolled: Bool = false,
         switchTarget: AppMode? = nil, onSwitch: @escaping () -> Void = {}, @ViewBuilder actions: () -> Actions) {
        self.tabs = tabs
        _selection = selection
        self.focusRequest = focusRequest
        self.scrolled = scrolled
        self.switchTarget = switchTarget
        self.onSwitch = onSwitch
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: metrics.cardSpacing * 0.6) {
            AccountMenu(isFocused: accountFocused)
                .focused($accountFocused)
            // The app-wide controls on the left (the profile, then Watch / Listen in its own glass
            // capsule), the tabs in one glass bubble, then search and sort/filter at the far right.
            // Moving right from the tabs goes straight to Search (owner, 2026-11-30).
            if let switchTarget {
                ModeSwitch(target: switchTarget, action: onSwitch)
            }
            // Pills on one glass bubble (see `PillTabBar`), as tall as the glass buttons beside it.
            // Narrow windows show the tabs as icons (their names in the tooltip and to VoiceOver).
            PillTabBar(tabs.map { PillTabBar.Item($0, title: $0.title, systemImage: $0.systemImage, showsImage: $0 == .search) },
                       selection: $selection, focus: $focusedTab, minHeight: controlHeight)
                .padding(.leading, metrics.cardSpacing * 0.4)
            Spacer(minLength: 0)
            if library.sync.isSyncing {
                ProgressView()
                    .tint(Palette.textSecondary)
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
                    .accessibilityLabel("Syncing")
            }
            actions
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlHeight = $0 }
        }
        .padding(.horizontal, metrics.screenMargin)
        // Same height as the player's top row: just under the traffic lights.
        .padding(.top, metrics.layout == .tv ? 40 : PlatformActions.topRowInset)
        .padding(.bottom, metrics.layout == .tv ? 24 : 14)
        .focusGroup()
        #if os(tvOS)
        // A page's first focus (opening the app, changing tabs) is its selected tab, not the
        // avatar at the top left. Only the first focus: moving up from the page later still
        // lands on whatever is above (owner, 2026-11-29).
        .defaultFocus($focusedTab, selection)
        // A tab chosen in the bar keeps focus: the bar it was in went away with the old page, and
        // the system would otherwise pick the avatar. Only then, so coming back from a title's
        // page still returns focus to the poster that opened it.
        .onAppear {
            guard let request = focusRequest, request.wrappedValue == selection else { return }
            request.wrappedValue = nil
            Task { focusedTab = selection }
        }
        #endif
        .hidesWhenScrolled(scrolled)
    }
}

/// Beside the profile, before the tabs, in its own glass capsule: switches the whole app to Watch
/// or Listen (owner, 2026-11-30). The system's Liquid Glass button (`.glass`), not our own style, with an icon so it reads as a different kind of control
/// from the tabs. Narrow windows show its icon alone, as they do the tabs.
private struct ModeSwitch: View {
    let target: AppMode
    let action: () -> Void
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: action) {
            if metrics.layout == .compact {
                Image(systemName: target.systemImage)
            } else {
                Label(target.title, systemImage: target.systemImage)
            }
        }
        // The shared secondary glass button, like Shuffle: same type, icon and height.
        .actionButton(.secondary)
        .accessibilityLabel("Switch to \(target.title)")
        .help("Switch to \(target.title)")
    }
}

/// The signed-in user's avatar, opening the profile menu: Switch User, Settings and Sign Out.
/// Focused (Siri Remote, keyboard), the avatar lifts and gets the white ring, like a poster.
struct AccountMenu: View {
    /// Passed in from the owner's `@FocusState`: a menu's label doesn't reliably see its own focus.
    var isFocused: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.openRoute) private var openRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmsSignOut = false

    var body: some View {
        Menu {
            if let account {
                Section(account.displayName) {
                    items
                }
            } else {
                items
            }
        } label: {
            Avatar(name: account?.displayName ?? "?", imageURL: account?.avatar, size: metrics.avatarSize)
                .padding(metrics.focusRingWidth + 2)
                .overlay {
                    Circle()
                        .strokeBorder(isFocused ? Palette.focusRing : .clear, lineWidth: metrics.focusRingWidth)
                }
                .scaleEffect(isFocused && !reduceMotion ? metrics.focusScale : 1)
                .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: metrics.layout == .tv ? 16 : 6, y: 4)
                .animation(Motion.focus(reduced: reduceMotion), value: isFocused)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(TileButtonStyle())
        #if !os(tvOS)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel("Profile\(account.map { ": \($0.displayName)" } ?? "")")
        .help("Profile")
        .alert("Sign out of Plex?", isPresented: $confirmsSignOut) {
            Button("Sign Out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Mezzanine forgets your servers and library on this device. You'll need to sign in with Plex again.")
        }
    }

    @ViewBuilder
    private var items: some View {
        Button("Switch User…", systemImage: "person.2") { model.showsUserSwitcher = true }
        Button("Settings…", systemImage: "gearshape") { openRoute(.settings) }
        Divider()
        Button("Sign Out…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
            confirmsSignOut = true
        }
    }

    private var account: Account? {
        if case let .signedIn(account) = model.phase { return account }
        return nil
    }
}

/// Pushes a page on the current tab's stack.
struct OpenRouteAction {
    let action: @MainActor (Route) -> Void

    @MainActor func callAsFunction(_ route: Route) { action(route) }
}

private struct OpenRouteKey: EnvironmentKey {
    static let defaultValue = OpenRouteAction { _ in }
}

extension EnvironmentValues {
    var openRoute: OpenRouteAction {
        get { self[OpenRouteKey.self] }
        set { self[OpenRouteKey.self] = newValue }
    }
}

extension LibraryModel {
    /// Plays a title: a movie or episode straight away; a show or season from its next episode.
    func playTitle(_ item: MediaItem) {
        switch item.type {
        case .show, .season:
            Task {
                let detail = ItemDetailModel(id: item.id, library: self)
                await detail.load()
                await detail.ensureEpisodesLoaded()
                detail.play()
            }
        default:
            play(PlayRequest(item: item.id))
        }
    }
}

extension View {
    /// Apple TV: pictures and rows run under the TV's side and bottom overscan margins (the
    /// system's 80 pt sides otherwise show as black bars). Text and focusable content keep
    /// `metrics.screenMargin` (90 pt) from the screen edge, which is overscan-safe. Applied inside
    /// the navigation stack too: its pages get the safe area again from the system.
    @ViewBuilder
    func edgeToEdgeOnTV() -> some View {
        #if os(tvOS)
        ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        #else
        self
        #endif
    }

    /// A tab's first page runs full-bleed with no system bar (owner, 2026-11-28); pushed pages
    /// show the system's bar and back button (`systemBackButton()`); Apple TV uses the remote's
    /// Back button. Mac: the window toolbar stays but shows nothing (no title, no
    /// background, no system back button). Hiding it took the close, minimize and full-screen
    /// buttons with it (owner, 2026-11-30: keep them).
    @ViewBuilder
    func hidesNavigationChrome(_ hidden: Bool = true) -> some View {
        #if os(macOS)
        toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .navigationBarBackButtonHidden(hidden)
        #else
        toolbarVisibility(hidden ? .hidden : .automatic, for: .navigationBar)
        #endif
    }
}

extension View {
    /// Every pushed page: the system's navigation bar and back button, so the system's back
    /// gestures work on every device (iPhone/iPad edge swipe, Mac trackpad and ⌘[) (owner,
    /// 2026-11-30). The bar floats over the page, which keeps the same room at the top.
    /// Apple TV: no bar; the remote's Back button.
    @ViewBuilder
    func systemBackButton() -> some View {
        #if os(tvOS)
        hidesNavigationChrome()
        #else
        environment(\.pageTopInset, PlatformActions.backButtonClearance)
            #if os(iOS)
            // `.automatic` isn't enough: the tab's first page hid the bar, and that sticks.
            .toolbarVisibility(.visible, for: .navigationBar)
            #endif
        #endif
    }
}

extension View {
    /// Mac: measure from the window's top edge, not below the strip the window keeps for its
    /// (hidden) toolbar. Every top row uses it, so the tab bar, back buttons and the player's
    /// title row all sit at the same height.
    @ViewBuilder
    func macWindowTop() -> some View {
        #if os(macOS)
        ignoresSafeArea(.container, edges: .top)
        #else
        self
        #endif
    }
}

extension PlatformActions {
    /// How far a pushed page's own header starts below the top, to clear the back button.
    /// Where every top row starts (tab bar, back button, the player's title row).
    static var topRowInset: CGFloat {
        #if os(macOS)
        10 + windowTopInset
        #else
        4
        #endif
    }

    /// Height of a top row's content (the tab bar's pills and glass buttons).
    static let topRowHeight: CGFloat = 40

    /// How much of a page the window toolbar covers: none, it's solid and pages start below it
    /// (owner, 2026-11-30).
    static var toolbarHeight: CGFloat { 0 }

    /// A top row with its spacing above and below. Mac: a little room under the solid toolbar.
    static var topBarHeight: CGFloat {
        #if os(macOS)
        8
        #else
        topRowInset + topRowHeight + 14
        #endif
    }

    /// How far a pushed page's own header starts below the top, to clear the back button.
    static var backButtonClearance: CGFloat { topBarHeight }
}
