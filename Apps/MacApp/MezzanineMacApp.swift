import AppCore
import AppUI
import SwiftUI

/// The Mac app: one window of the shared screens (AppUI), Sync Now, and in the Mezzanine menu
/// Settings… (⌘,), which opens the in-app Settings page, Switch User… and Sign Out. Everything else is shared with tvOS and iOS.
@main
struct MezzanineMacApp: App {
    @State private var model = AppModel.live(
        deviceName: Host.current().localizedName ?? "Mac",
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )

    var body: some Scene {
        WindowGroup {
            AppRoot()
                // Small enough for a movie-shaped window (2.4:1 is short), which it keeps after
                // the player closes.
                .frame(minWidth: 480, minHeight: 200)
                .environment(model)
                .task { await model.start() }
        }
        // Full-bleed pages under the traffic lights; the app's bar floats over them.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            // Settings is a page in the app, not a window (owner).
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showsSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!isSignedIn)
            }
            // The profile's items (the window has no profile button; owner, 2026-11-30).
            CommandGroup(after: .appSettings) {
                Divider()
                Button("Switch User…") { model.showsUserSwitcher = true }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(!isSignedIn)
                Button("Sign Out") { model.signOut() }
                    .disabled(!isSignedIn)
            }
            CommandGroup(after: .newItem) {
                Button("Sync Now") { model.library?.syncNow() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.library == nil)
            }
        }
    }

    private var isSignedIn: Bool {
        if case .signedIn = model.phase { true } else { false }
    }
}
