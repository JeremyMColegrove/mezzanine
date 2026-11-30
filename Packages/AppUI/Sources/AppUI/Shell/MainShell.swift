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
}

/// The app's sections. Music appears only when a music library exists. Search is a tab only on
/// iPhone; Apple TV and Mac search from a button in the top bar (scoped to the tab you're on).
enum MainTab: Hashable, CaseIterable {
    case home, movies, shows, music, search

    var title: String {
        switch self {
        case .home: "Home"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .music: "Music"
        case .search: "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .movies: "film"
        case .shows: "tv"
        case .music: "music.note"
        case .search: "magnifyingglass"
        }
    }

    var libraryType: ItemType? {
        switch self {
        case .movies: .movie
        case .shows: .show
        case .music: .artist
        case .home, .search: nil
        }
    }
}

/// Signed in. TV and Mac: tabs and search across the top, over full-bleed content. iPhone: a
/// bottom tab bar. Each tab has its own navigation stack.
struct MainShell: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var model
    @State private var tab: MainTab = .home
    @State private var paths: [MainTab: [Route]] = [:]
    /// Each library tab's chosen library (nil: all of that kind, merged).
    @State private var selectedLibraries: [MainTab: Library] = [:]

    var body: some View {
        #if os(iOS)
        TabView(selection: $tab) {
            ForEach(tabs, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.systemImage, value: tab, role: tab == .search ? .search : nil) {
                    stack(for: tab)
                }
            }
        }
        .onChange(of: model.pendingLink, initial: true) { _, link in open(link) }
        #else
        stack(for: tab)
            .id(tab)
            .onChange(of: model.pendingLink, initial: true) { _, link in open(link) }
            #if os(macOS)
            .overlay(alignment: .bottom) { MusicMiniBar(music: library.music) }
            #endif
        #endif
    }

    /// A Top Shelf tile (or another `mezzanine://` link): play straight away, or open the page on Home.
    private func open(_ link: AppLink?) {
        guard let link else { return }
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

    private var tabs: [MainTab] {
        let types = Set(library.libraries.map(\.type))
        return MainTab.allCases.filter { tab in
            #if !os(iOS)
            if tab == .search { return false }
            #endif
            guard let type = tab.libraryType else { return true }
            return types.contains(type)
        }
    }

    private func stack(for tab: MainTab) -> some View {
        NavigationStack(path: Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })) {
            TabRoot(tab: tab, tabs: tabs, selection: $tab, library: library,
                    selectedLibrary: Binding(get: { selectedLibraries[tab] }, set: { selectedLibraries[tab] = $0 }))
                .edgeToEdgeOnTV()
                .navigationDestination(for: Route.self) { route in
                    destination(route)
                        .edgeToEdgeOnTV()
                }
        }
        .edgeToEdgeOnTV()
        #if os(iOS)
        // Above the tab bar, on every tab's pages.
        .safeAreaInset(edge: .bottom, spacing: 0) { MusicMiniBar(music: library.music) }
        #endif
        .environment(\.openRoute, OpenRouteAction { route in paths[tab, default: []].append(route) })
        #if os(tvOS)
        // Back on another tab's first page goes Home; on Home's, the system closes the app.
        .onExitCommand(perform: tab != .home && (paths[tab] ?? []).isEmpty ? { self.tab = .home } : nil)
        #endif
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
        }
    }
}

/// The first page of a tab, with the top bar (TV, Mac) or a compact header (iPhone).
private struct TabRoot: View {
    let tab: MainTab
    let tabs: [MainTab]
    @Binding var selection: MainTab
    let library: LibraryModel
    @Binding var selectedLibrary: Library?
    @State private var scrolled = false
    /// Mac: the search layer over this tab, and the scope it opened with.
    @State private var search: SearchScope?
    @Namespace private var searchNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        page
            #if os(macOS)
            // Search opens over the tab, which stays alive underneath (its scroll position too):
            // the page fades while the search button grows into the field. No scaling: the page
            // must come back exactly as it was (owner, 2026-11-29).
            .opacity(search == nil ? 1 : 0)
            .disabled(search != nil)
            .accessibilityHidden(search != nil)
            .overlay {
                if let search {
                    SearchScreen(library: library, scope: search, namespace: searchNamespace, onClose: closeSearch)
                        .transition(.opacity)
                }
            }
            #endif
            // iPhone's Search tab keeps the system search bar.
            .hidesNavigationChrome(tab != .search)
            .background(Palette.background)
    }

    private var searchAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4)
    }

    private func openSearch(_ scope: SearchScope) {
        withAnimation(searchAnimation) { search = scope }
    }

    private func closeSearch() {
        withAnimation(searchAnimation) { search = nil }
    }

    @ViewBuilder
    private var page: some View {
        content
            .tracksScrolled($scrolled)
            #if os(macOS)
            // Measured from the window's top edge like the player, not from the (hidden) toolbar's
            // reserved strip. Pages scroll under the bar; their content starts below it.
            .environment(\.pageTopInset, PlatformActions.topBarHeight)
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) {
                topBar
                    .ignoresSafeArea(.container, edges: .top)
            }
            #elseif os(tvOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                if tab != .home { topBar }
            }
            .overlay(alignment: .top) {
                if tab == .home { topBar }
            }
            #elseif os(iOS)
            .overlay(alignment: .topTrailing) {
                if tab == .home {
                    AccountMenu(isFocused: false)
                        .padding(.trailing, 12)
                        .hidesWhenScrolled(scrolled)
                }
            }
            #endif
    }

    private var topBar: some View {
        TopBar(tabs: tabs, selection: $selection, scrolled: scrolled) {
            TopBarActions(tab: tab, searching: search != nil, namespace: searchNamespace, onSearch: openSearch) {
                if let model = optionsModel {
                    BrowseOptionsMenu(model: model, libraries: libraries, selectedLibrary: $selectedLibrary, allTitle: tab.title)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .home:
            HomeScreen(library: library)
        case .search:
            SearchScreen(library: library, scope: .all)
        case .movies, .shows, .music:
            if let model = browseModel {
                #if os(iOS)
                let optionsInHeader = true
                #else
                let optionsInHeader = false
                #endif
                BrowseScreen(model: model, title: currentLibrary?.title ?? tab.title,
                             optionsInHeader: optionsInHeader, libraries: libraries, selectedLibrary: $selectedLibrary)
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
        guard let type = tab.libraryType else { return nil }
        if let selected = currentLibrary {
            return library.browseModel("library|\(selected.serverID)|\(selected.id)", scope: .library(selected))
        }
        return library.browseModel("all|\(type.rawValue)", scope: .allLibraries(ofType: type))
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
                onSearch(SearchScope(tab: tab))
                #else
                openRoute(.search(SearchScope(tab: tab)))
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
    /// The page under it has scrolled: the bar goes away until it scrolls back up (see `tracksScrolled`).
    var scrolled = false
    let actions: Actions
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics
    @FocusState private var accountFocused: Bool
    @FocusState private var focusedTab: MainTab?

    init(tabs: [MainTab], selection: Binding<MainTab>, scrolled: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.tabs = tabs
        _selection = selection
        self.scrolled = scrolled
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: metrics.cardSpacing * 0.6) {
            AccountMenu(isFocused: accountFocused)
                .focused($accountFocused)
            // Narrow windows show the tabs as icons (their names in the tooltip and to VoiceOver).
            PillTabBar(tabs.map { PillTabBar.Item($0, title: $0.title, systemImage: $0.systemImage, showsImage: $0 == .search) },
                       selection: $selection, focus: $focusedTab)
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
        }
        .padding(.horizontal, metrics.screenMargin)
        // Same height as the player's top row: just under the traffic lights.
        .padding(.top, metrics.layout == .tv ? 40 : PlatformActions.topRowInset)
        .padding(.bottom, metrics.layout == .tv ? 24 : 14)
        .background { ScrollShade() }
        .focusGroup()
        #if os(tvOS)
        // A page's first focus (opening the app, changing tabs) is its selected tab, not the
        // avatar at the top left. Only the first focus: moving up from the page later still
        // lands on whatever is above (owner, 2026-11-29).
        .defaultFocus($focusedTab, selection)
        #endif
        .hidesWhenScrolled(scrolled)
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

    /// Content runs full-bleed with no system bar in any window or size (owner, 2026-11-28):
    /// pushed pages draw their own glass back button (`navigationBackButton()`); Apple TV uses
    /// the remote's Back button.
    @ViewBuilder
    func hidesNavigationChrome(_ hidden: Bool = true) -> some View {
        #if os(macOS)
        toolbar(hidden ? .hidden : .automatic, for: .windowToolbar)
        #else
        toolbarVisibility(hidden ? .hidden : .automatic, for: .navigationBar)
        #endif
    }
}

extension View {
    /// A glass back button at the top left of pushed pages (Mac: beside the traffic lights, with
    /// ⌘[; iPhone: in the top safe area). Apple TV uses the remote's Back button.
    func navigationBackButton() -> some View {
        modifier(NavigationBackButton(action: nil))
    }

    /// The same back button for a page that isn't pushed (the Mac's search layer), calling `action`.
    func navigationBackButton(action: @escaping () -> Void) -> some View {
        modifier(NavigationBackButton(action: action))
    }
}

private struct NavigationBackButton: ViewModifier {
    let action: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var scrolled = false

    private var isPushed: Bool { action != nil || isPresented }

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        content
            .tracksScrolled($scrolled)
            .environment(\.pageTopInset, isPushed ? PlatformActions.backButtonClearance : 0)
            #if os(macOS)
            .ignoresSafeArea(.container, edges: .top)
            #endif
            .overlay(alignment: .top) {
                // The same bar as the tabs': there at the top, gone once the page scrolls.
                if isPushed {
                    ScrollShade()
                        .frame(height: PlatformActions.backButtonClearance)
                        .macWindowTop()
                        .hidesWhenScrolled(scrolled)
                }
            }
            .overlay(alignment: .topLeading) {
                if isPushed {
                    Button { if let action { action() } else { dismiss() } } label: { GlassIcon("Back", systemImage: "chevron.left") }
                        .glassIconButton()
                        .shortcut("[")
                        .help("Back (⌘[)")
                        // At the screen margin, in line with the page's content (below the traffic lights).
                        .modifier(BackButtonPlacement())
                        .macWindowTop()
                        .hidesWhenScrolled(scrolled)
                }
            }
        #endif
    }

}

private struct BackButtonPlacement: ViewModifier {
    @Environment(\.metrics) private var metrics

    func body(content: Content) -> some View {
        content
            .padding(.leading, metrics.screenMargin)
            .padding(.top, PlatformActions.topRowInset)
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

    /// A top row with its spacing above and below.
    static var topBarHeight: CGFloat { topRowInset + topRowHeight + 14 }

    /// How far a pushed page's own header starts below the top, to clear the back button.
    static var backButtonClearance: CGFloat { topBarHeight }
}
