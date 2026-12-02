import AppCore
import SwiftUI

extension View {
    /// Ties a full-screen player's focus to its controls (`PlayerControls`), the same way on the
    /// movie player and Now Playing.
    ///
    /// Apple TV:
    /// - Focus landing on one of the controls (`isControl`) is input. Focus landing anywhere else
    ///   (the surface, a prompt) never is: the screen moving focus itself as the controls hide
    ///   must not bring them straight back.
    /// - Focus outside the screen's own focus values (a system menu open over the buttons) keeps
    ///   the controls from hiding, so they never vanish mid-choice.
    /// - Hidden, focus goes to `surface`, and back to it whenever it ends up nowhere (the focused
    ///   button went away with the controls): with focus nowhere, the remote does nothing at all.
    ///   Shown again, focus goes to `home` if given.
    ///
    /// Mac: the pointer hides with the controls.
    func controlsFocus<Focus: Hashable>(_ controls: PlayerControls, focus: FocusState<Focus?>.Binding,
                                        surface: Focus, home: Focus? = nil,
                                        isControl: @escaping (Focus) -> Bool) -> some View {
        modifier(ControlsFocus(controls: controls, focus: focus, surface: surface, home: home, isControl: isControl))
    }
}

private struct ControlsFocus<Focus: Hashable>: ViewModifier {
    let controls: PlayerControls
    var focus: FocusState<Focus?>.Binding
    let surface: Focus
    let home: Focus?
    let isControl: (Focus) -> Bool

    func body(content: Content) -> some View {
        content
            #if os(tvOS)
            .onChange(of: focus.wrappedValue) { old, new in
                if let new, isControl(new) {
                    controls.input()
                } else if new == nil, !controls.isShown {
                    Task { if focus.wrappedValue == nil, !controls.isShown { focus.wrappedValue = surface } }
                }
            }
            .onChange(of: focus.wrappedValue == nil, initial: true) { _, away in
                controls.hold(.focusAway, away)
            }
            .onChange(of: controls.isShown) { _, shown in
                // Shown again: the next update, once the controls are enabled.
                if !shown {
                    // At once where the surface is already there (the movie player), and the next
                    // update where it appears only once the controls are gone (Now Playing).
                    focus.wrappedValue = surface
                    Task { if !controls.isShown { focus.wrappedValue = surface } }
                } else if let home {
                    Task { focus.wrappedValue = home }
                }
            }
            #elseif os(macOS)
            .onChange(of: controls.isShown) { _, shown in
                if !shown { PlatformActions.hidePointer() }
            }
            #endif
    }
}
