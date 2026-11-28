import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// What the sidebar can show.
enum SidebarItem: Hashable {
    case search
    /// Every library of this type on every server (merged browsing).
    case all(ItemType)
    case library(serverID: String, libraryID: String)
}

/// Pages pushed inside the content column.
enum Route: Hashable {
    case item(ItemID)
    case person(String)
}

/// The signed-in window: sidebar of servers and libraries, content on the right, and the player
/// over everything while something plays.
struct MainView: View {
    @Bindable var library: LibraryModel
    @State private var selection: SidebarItem? = .search
    @State private var path: [Route] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationSplitView {
            SidebarView(library: library, selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            NavigationStack(path: $path) {
                content
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case let .item(id):
                            ItemDetailScreen(model: ItemDetailModel(id: id, library: library))
                        case let .person(name):
                            BrowseScreen(model: BrowseModel(scope: .person(name), store: library.store), title: name)
                        }
                    }
            }
        }
        .onChange(of: selection) { path = [] }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library.appBecameActive() }
        }
        .overlay {
            if let player = library.nowPlaying {
                PlayerScreen(model: player)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: library.nowPlaying?.id)
        .toolbar(library.nowPlaying == nil ? .visible : .hidden, for: .windowToolbar)
        .errorAlert($library.alert)
        .environment(library)
        #if DEBUG
        .task { await DebugAutoplay.run(library) { path = [.item($0)] } }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .search, nil:
            SearchScreen(library: library)
        case let .all(type):
            BrowseScreen(model: BrowseModel(scope: .allLibraries(ofType: type), store: library.store),
                         title: LibraryLabels.allTitle(type))
                .id(selection)
        case let .library(serverID, libraryID):
            if let lib = library.libraries.first(where: { $0.serverID == serverID && $0.id == libraryID }) {
                BrowseScreen(model: BrowseModel(scope: .library(lib), store: library.store), title: lib.title)
                    .id(selection)
            } else {
                ContentUnavailableView("Library Unavailable", systemImage: "rectangle.stack.badge.minus",
                                       description: Text("This library is no longer on its server."))
            }
        }
    }
}

enum LibraryLabels {
    static func allTitle(_ type: ItemType) -> String {
        switch type {
        case .movie: "Movies"
        case .show: "TV Shows"
        case .artist: "Music"
        default: type.rawValue.capitalized
        }
    }

    static func icon(_ type: ItemType) -> String {
        switch type {
        case .movie: "film"
        case .show: "tv"
        case .artist, .album, .track: "music.note"
        default: "photo"
        }
    }
}

struct SidebarView: View {
    @Bindable var library: LibraryModel
    @Binding var selection: SidebarItem?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search)
                ForEach(mergedTypes, id: \.self) { type in
                    Label(LibraryLabels.allTitle(type), systemImage: LibraryLabels.icon(type)).tag(SidebarItem.all(type))
                }
            }
            ForEach(library.servers) { server in
                Section {
                    ForEach(library.libraries.filter { $0.serverID == server.id }) { lib in
                        Label(lib.title, systemImage: LibraryLabels.icon(lib.type))
                            .tag(SidebarItem.library(serverID: lib.serverID, libraryID: lib.id))
                    }
                } header: {
                    ServerHeader(server: server, syncState: library.sync.states[server.id])
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { SyncFooter(library: library) }
    }

    /// Types with libraries, in a fixed order.
    private var mergedTypes: [ItemType] {
        let present = Set(library.libraries.map(\.type))
        return [ItemType.movie, .show, .artist].filter(present.contains)
    }
}

private struct ServerHeader: View {
    let server: LibraryModel.Server
    let syncState: SyncCoordinator.ServerState?

    var body: some View {
        HStack(spacing: 6) {
            Text(server.name)
            Spacer()
            switch server.status {
            case .connecting:
                ProgressView().controlSize(.mini).help("Connecting…")
            case let .unavailable(message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(message)
                    .accessibilityLabel("Unavailable: \(message)")
            case .online:
                if syncState == .syncing {
                    ProgressView().controlSize(.mini).help("Syncing…")
                } else if case let .failed(message) = syncState {
                    Image(systemName: "exclamationmark.arrow.circlepath")
                        .foregroundStyle(.orange)
                        .help("Last sync failed: \(message)")
                        .accessibilityLabel("Sync failed: \(message)")
                }
            }
        }
    }
}

private struct SyncFooter: View {
    let library: LibraryModel

    var body: some View {
        HStack(spacing: 8) {
            if library.sync.isSyncing {
                ProgressView().controlSize(.small)
                Text("Syncing…")
            } else if let last = library.sync.lastSyncedAt {
                Text("Updated \(last, format: .relative(presentation: .named))")
            } else {
                Text("Not synced yet")
            }
            Spacer()
            Button {
                library.syncNow()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Sync Now (re-lists every library)")
            .accessibilityLabel("Sync Now")
            .disabled(library.sync.isSyncing)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
