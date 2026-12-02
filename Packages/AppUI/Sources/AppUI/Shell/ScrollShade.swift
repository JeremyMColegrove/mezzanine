import DesignSystem
import SwiftUI

// Pages report their scroll position up with `.reportsScrollOffset()`; the shell's mini player
// listens with `.collapsesOnScroll`.

/// Hands a page's vertical scroll position to whoever draws the bar above it.
struct ScrollOffsetReporter {
    /// The old and new offsets.
    let report: @MainActor (CGFloat, CGFloat) -> Void
}

private struct ScrollOffsetReporterKey: EnvironmentKey {
    static let defaultValue = ScrollOffsetReporter { _, _ in }
}

private struct PageTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// How much of the page's top is covered by a bar floating over it (the tab bar, or a pushed
    /// page's back button). Pages scroll under it and start their own header below it.
    var pageTopInset: CGFloat {
        get { self[PageTopInsetKey.self] }
        set { self[PageTopInsetKey.self] = newValue }
    }

    var scrollOffsetReporter: ScrollOffsetReporter {
        get { self[ScrollOffsetReporterKey.self] }
        set { self[ScrollOffsetReporterKey.self] = newValue }
    }
}

extension View {
    /// On a page's main scroll view: reports how far it has scrolled.
    func reportsScrollOffset() -> some View {
        modifier(ReportsScrollOffset())
    }

    /// Sets `collapsed` from the pages inside: true while one scrolls down, false as soon as it
    /// scrolls up or is back at the top (the mini player, like Apple Music's).
    func collapsesOnScroll(_ collapsed: Binding<Bool>) -> some View {
        modifier(CollapsesOnScroll(collapsed: collapsed))
    }
}

/// Passes the offsets on to any listener above it.
private struct CollapsesOnScroll: ViewModifier {
    @Binding var collapsed: Bool
    @Environment(\.scrollOffsetReporter) private var parent

    func body(content: Content) -> some View {
        content.environment(\.scrollOffsetReporter, ScrollOffsetReporter { old, new in
            parent.report(old, new)
            let next: Bool
            if new <= ScrollShade.threshold {
                next = false
            } else if new - old > 0.5 {
                next = true
            } else if old - new > 0.5 {
                next = false
            } else {
                return
            }
            if next != collapsed { collapsed = next }
        })
    }
}

private struct ReportsScrollOffset: ViewModifier {
    @Environment(\.scrollOffsetReporter) private var reporter

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { old, new in
            reporter.report(old, new)
        }
    }
}

/// When the mini player shrinks.
enum ScrollShade {
    /// Points scrolled before it shrinks.
    static let threshold: CGFloat = 12
}
