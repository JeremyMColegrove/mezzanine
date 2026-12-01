import AppCore
import SwiftUI

/// Opens a page on the current tab. A `NavigationLink` where the tab is a SwiftUI navigation
/// stack (iPhone, iPad, Apple TV); on the Mac, whose pages live in AppKit's page controller
/// (`MacPageStack`), a button through the shell's `openRoute`.
struct RouteLink<Label: View>: View {
    let route: Route
    /// A row in a settings list: on the Mac, the row's label with a chevron at the end, as a
    /// navigation link draws it.
    var isRow = false
    @ViewBuilder let label: () -> Label
    #if os(macOS)
    @Environment(\.openRoute) private var openRoute
    #endif

    init(_ route: Route, isRow: Bool = false, @ViewBuilder label: @escaping () -> Label) {
        self.route = route
        self.isRow = isRow
        self.label = label
    }

    var body: some View {
        #if os(macOS)
        if isRow {
            Button { openRoute(route) } label: {
                HStack {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Button { openRoute(route) } label: { label() }
        }
        #else
        NavigationLink(value: route) { label() }
        #endif
    }
}

extension RouteLink where Label == Text {
    init(_ title: String, route: Route, isRow: Bool = false) {
        self.init(route, isRow: isRow) { Text(title) }
    }
}

/// Closes the page this is read on (a playlist deleted while open). The Mac's page controller
/// sets it; elsewhere it falls back to the navigation stack's dismiss.
struct ClosePageAction {
    let action: (@MainActor () -> Void)?

    @MainActor func callAsFunction(orElse fallback: () -> Void) {
        if let action { action() } else { fallback() }
    }
}

private struct ClosePageKey: EnvironmentKey {
    static let defaultValue = ClosePageAction(action: nil)
}

extension EnvironmentValues {
    var closePage: ClosePageAction {
        get { self[ClosePageKey.self] }
        set { self[ClosePageKey.self] = newValue }
    }
}

#if os(macOS)
extension View {
    /// Mac: search opens over the tab's first page, which stays alive underneath (its scroll
    /// position too) and fades while search is up. No scaling: the page must come back exactly as
    /// it was (owner, 2026-11-29). The toolbar's Back (⌘[) or Escape in an empty field closes it.
    func searchLayer(_ search: Binding<SearchScope?>, library: LibraryModel) -> some View {
        modifier(SearchLayer(search: search, library: library))
    }
}

private struct SearchLayer: ViewModifier {
    @Binding var search: SearchScope?
    let library: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(search == nil ? 1 : 0)
            .disabled(search != nil)
            .accessibilityHidden(search != nil)
            .overlay {
                if let search {
                    SearchScreen(library: library, scope: search, onClose: { self.search = nil })
                        .environment(\.pageTopInset, PlatformActions.topBarHeight)
                        .ignoresSafeArea(.container, edges: .top)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4), value: search)
    }
}
#endif
