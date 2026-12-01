import DesignSystem
import SwiftUI

// The top bar sits at the top of a page and goes away once the page scrolls;
// scrolling back towards the top brings it back (owner, 2026-11-28). On Apple TV it comes back while the page is still
// scrolling up (within `ScrollShade.showThreshold`), not once the focus scroll has finished (owner, 2026-11-28).
// Pages report their scroll position up with `.reportsScrollOffset()`; the bar's owner (the tab root, or a pushed
// page's back button) listens with `.tracksScrolled`.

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

    /// Sets `scrolled` from the page inside: true once it scrolls down past
    /// `ScrollShade.threshold`, false again as it scrolls up within `ScrollShade.showThreshold`.
    func tracksScrolled(_ scrolled: Binding<Bool>) -> some View {
        modifier(TracksScrolled(scrolled: scrolled))
    }

    /// Sets `collapsed` from the pages inside: true while one scrolls down, false as soon as it
    /// scrolls up or is back at the top (the mini player, like Apple Music's). Pages inside still
    /// report to any `tracksScrolled` between them and this.
    func collapsesOnScroll(_ collapsed: Binding<Bool>) -> some View {
        modifier(CollapsesOnScroll(collapsed: collapsed))
    }
}

/// Each listener passes the offsets on to the one above it, so the shell's mini player hears the
/// same pages as the tab bar.
private struct TracksScrolled: ViewModifier {
    @Binding var scrolled: Bool
    @Environment(\.scrollOffsetReporter) private var parent

    func body(content: Content) -> some View {
        content.environment(\.scrollOffsetReporter, ScrollOffsetReporter { old, new in
            parent.report(old, new)
            let next: Bool
            if new <= ScrollShade.threshold {
                next = false
            } else if new > old {
                next = true
            } else if new < old, new < ScrollShade.showThreshold {
                next = false
            } else {
                return
            }
            // Only the change matters to the bar; don't redraw on every point of scrolling.
            if next != scrolled { scrolled = next }
        })
    }
}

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

/// When the top bar goes away and comes back. (The bar has no page-wide shade: the tabs sit on
/// their own glass and the buttons are glass, owner 2026-11-30.)
enum ScrollShade {
    /// Points scrolled before the bar goes away.
    static let threshold: CGFloat = 12
    /// Scrolling up, the bar comes back this close to the top. On Apple TV a focus move scrolls the
    /// page in one animation, so waiting for the top makes the bar late; elsewhere it's the top.
    #if os(tvOS)
    static let showThreshold: CGFloat = 300
    #else
    static let showThreshold: CGFloat = threshold
    #endif
}

extension View {
    /// A top bar: fades and slides up out of sight once its page has scrolled, and comes back at
    /// the top. Hidden, it takes no clicks; on Apple TV no focus either (keyboard shortcuts on the
    /// Mac keep working).
    func hidesWhenScrolled(_ scrolled: Bool) -> some View {
        modifier(HidesWhenScrolled(scrolled: scrolled))
    }
}

private struct HidesWhenScrolled: ViewModifier {
    let scrolled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(scrolled ? 0 : 1)
            .offset(y: scrolled && !reduceMotion ? -16 : 0)
            .allowsHitTesting(!scrolled)
            #if os(tvOS)
            .disabled(scrolled)
            #endif
            // Quick to come back, gentler going away.
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeOut(duration: scrolled ? 0.25 : 0.15), value: scrolled)
    }
}
