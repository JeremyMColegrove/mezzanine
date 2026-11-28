import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// A poster grid over a `BrowseModel`, with sort and filter menus in the toolbar.
struct BrowseScreen: View {
    @State var model: BrowseModel
    let title: String
    @Environment(LibraryModel.self) private var library

    var body: some View {
        PosterGrid(model: model)
            .navigationTitle(title)
            .toolbar {
                ToolbarItemGroup {
                    SortMenu(options: $model.options, searching: false)
                    FilterMenu(options: $model.options, genres: model.genres)
                }
            }
            .task(id: library.revision) { await model.reload() }
    }
}

/// Search across every server's cached titles; results update as you type.
struct SearchScreen: View {
    let library: LibraryModel
    @State private var model: BrowseModel
    @FocusState private var fieldFocused: Bool

    init(library: LibraryModel) {
        self.library = library
        _model = State(initialValue: BrowseModel(scope: .search, store: library.store))
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Titles, people, characters…", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($fieldFocused)
                .padding([.horizontal, .top], 24)
                .padding(.bottom, 8)
                .accessibilityLabel("Search")
            if model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView("Search Your Libraries", systemImage: "magnifyingglass",
                                       description: Text("Find movies, shows and music on all your servers by title, cast, character or plot."))
                    .frame(maxHeight: .infinity)
            } else if model.hasLoaded && model.items.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
                    .frame(maxHeight: .infinity)
            } else {
                PosterGrid(model: model)
            }
        }
        .navigationTitle("Search")
        .toolbar {
            ToolbarItemGroup {
                SortMenu(options: $model.options, searching: true)
                FilterMenu(options: $model.options, genres: model.genres)
            }
        }
        .task(id: library.revision) { await model.reload() }
        .onAppear { fieldFocused = true }
    }
}

struct PosterGrid: View {
    let model: BrowseModel
    @Environment(LibraryModel.self) private var library

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 22, alignment: .top)]

    var body: some View {
        if model.hasLoaded && model.items.isEmpty {
            ContentUnavailableView(model.options.isFiltered ? "No Matches" : "Nothing Here Yet",
                                   systemImage: model.options.isFiltered ? "line.3.horizontal.decrease.circle" : "tray",
                                   description: Text(model.options.isFiltered
                                                     ? "No titles match these filters."
                                                     : "Titles appear here once the library has synced."))
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 26) {
                    ForEach(model.items) { item in
                        NavigationLink(value: Route.item(item.id)) {
                            ItemPoster(item: item)
                        }
                        .buttonStyle(CardButtonStyle())
                        .task { await model.itemAppeared(item) }
                    }
                }
                .padding(24)
            }
        }
    }
}

/// A poster for any cached item.
struct ItemPoster: View {
    let item: MediaItem
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let square = item.type == .artist || item.type == .album
        PosterCard(
            title: item.title,
            caption: caption,
            imageURL: library.imageURL(item.primaryImage, serverID: item.id.serverID, width: 320, height: square ? 320 : 480),
            progress: ItemText.progress(item),
            unwatched: isUnwatched,
            unwatchedCount: unwatchedCount,
            aspectRatio: square ? 1 : Theme.posterAspectRatio,
            maxPixelSize: 480
        )
    }

    private var caption: String? {
        switch item.type {
        case .show:
            item.childCount.map { $0 == 1 ? "1 season" : "\($0) seasons" } ?? item.year.map(String.init)
        case .album:
            item.parentTitle
        default:
            item.year.map(String.init)
        }
    }

    private var isUnwatched: Bool {
        switch item.type {
        case .movie, .episode: !item.isWatched && ItemText.progress(item) == nil
        case .show, .season: (item.leafCount ?? 0) > (item.viewedLeafCount ?? 0)
        default: false
        }
    }

    private var unwatchedCount: Int? {
        guard item.type == .show || item.type == .season, let leaves = item.leafCount else { return nil }
        return leaves - (item.viewedLeafCount ?? 0)
    }
}

struct SortMenu: View {
    @Binding var options: BrowseOptions
    let searching: Bool

    var body: some View {
        Menu {
            Picker("Sort By", selection: $options.sort) {
                if searching { Text("Best Match").tag(BrowseOptions.Sort?.none) }
                ForEach(BrowseOptions.Sort.allCases, id: \.self) { sort in
                    Text(sort.title).tag(Optional(sort))
                }
            }
            .pickerStyle(.inline)
            if options.sort != nil {
                Picker("Order", selection: Binding(
                    get: { options.ascending ?? (options.sort == .title) },
                    set: { options.ascending = $0 }
                )) {
                    Text(options.sort == .title ? "A to Z" : "Ascending").tag(true)
                    Text(options.sort == .title ? "Z to A" : "Descending").tag(false)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort")
    }
}

struct FilterMenu: View {
    @Binding var options: BrowseOptions
    let genres: [String]

    private static let decades = Array(stride(from: 2020, through: 1920, by: -10))

    var body: some View {
        Menu {
            Picker("Watched", selection: $options.watch) {
                Text("All").tag(BrowseOptions.Watch?.none)
                ForEach(BrowseOptions.Watch.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            ForEach(BrowseOptions.Quality.allCases, id: \.self) { quality in
                Toggle(quality.title, isOn: Binding(
                    get: { options.qualities.contains(quality) },
                    set: { on in if on { options.qualities.insert(quality) } else { options.qualities.remove(quality) } }
                ))
            }
            Divider()
            Picker("Genre", selection: $options.genre) {
                Text("Any Genre").tag(String?.none)
                ForEach(genres, id: \.self) { Text($0).tag(Optional($0)) }
            }
            Picker("Decade", selection: $options.decade) {
                Text("Any Decade").tag(Int?.none)
                ForEach(Self.decades, id: \.self) { Text("\(String($0))s").tag(Optional($0)) }
            }
            if options.isFiltered {
                Divider()
                Button("Clear Filters") {
                    options.watch = nil
                    options.genre = nil
                    options.decade = nil
                    options.qualities = []
                }
            }
        } label: {
            Label("Filter", systemImage: options.isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("Filter")
    }
}
