import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// Listen's Library tab: Artists, Albums and Songs as a menu, each opening its page (owner,
/// 2026-12-02), as in Apple Music's Library. One tab for the three on every device, so Listen
/// fits the iPhone's five tabs (more go under the system's More tab, whose own navigation doubled
/// the back button).
struct MusicLibraryScreen: View {
    @Environment(\.metrics) private var metrics
    @Environment(\.pageTopInset) private var pageTopInset

    var body: some View {
        List {
            Text("Library")
                .textRole(.title)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, metrics.screenMargin)
                .padding(.top, metrics.screenMarginVertical * 0.5 + pageTopInset)
                .padding(.bottom, metrics.rowSpacing * 0.4)
                .plainListRow(inset: 0)
            ForEach(MusicSection.allCases) { section in
                RouteLink(.musicSection(section), isRow: true) {
                    Label {
                        Text(section.title)
                            .font(.system(size: metrics.layout == .tv ? 34 : 20))
                            .foregroundStyle(Palette.text)
                    } icon: {
                        Image(systemName: section.systemImage)
                            .font(.system(size: metrics.layout == .tv ? 30 : 18, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .frame(width: metrics.layout == .tv ? 48 : 28)
                    }
                    .padding(.vertical, metrics.layout == .tv ? 14 : 10)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: metrics.screenMargin, bottom: 0, trailing: metrics.screenMargin))
                #if !os(tvOS)
                .listRowBackground(Color.clear)
                #endif
            }
        }
        .pageList()
        .reportsScrollOffset()
    }
}

/// One of Library's sections: the library grid (Artists, Albums) or list (Songs), with the
/// library menu when there are several music libraries.
struct MusicSectionScreen: View {
    let section: MusicSection
    let library: LibraryModel
    @Binding var selectedLibrary: Library?

    private var libraries: [Library] { library.libraries.filter { $0.type == .artist } }

    /// The chosen library, while it still exists.
    private var currentLibrary: Library? {
        selectedLibrary.flatMap { libraries.contains($0) ? $0 : nil }
    }

    var body: some View {
        let model = library.browseModel(of: .artist, listing: section.itemType, in: currentLibrary)
        BrowseScreen(model: model, title: currentLibrary?.title ?? section.title, optionsInHeader: true,
                     libraries: libraries, selectedLibrary: $selectedLibrary,
                     layout: section == .songs ? .songs : .grid)
            .id(ObjectIdentifier(model))
    }
}
