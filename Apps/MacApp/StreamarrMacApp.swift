import AppCore
import AppUI
import SwiftUI

/// The Mac app: one window of the shared screens (AppUI), the Sync and Account menus, and
/// Settings… (⌘,), which opens the in-app Settings page. Everything else is shared with tvOS and iOS.
@main
struct StreamarrMacApp: App {
    @State private var model = AppModel.live(
        deviceName: Host.current().localizedName ?? "Mac",
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )

    var body: some Scene {
        WindowGroup {
            StreamarrRoot()
                // Small enough for a movie-shaped window (2.4:1 is short), which it keeps after
                // the player closes.
                .frame(minWidth: 480, minHeight: 200)
                .environment(model)
                .task { await model.start() }
        }
        // Full-bleed artwork under the traffic lights, as in the mockups.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            // Settings is a page in the app, not a window (owner).
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.showsSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(!isSignedIn)
            }
            CommandGroup(after: .newItem) {
                Button("Sync Now") { model.library?.syncNow() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.library == nil)
            }
            CommandMenu("Account") {
                Button("Switch User…") { model.showsUserSwitcher = true }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled(!isSignedIn)
                Button("Sign Out") { model.signOut() }
                    .disabled(!isSignedIn)
            }
        }
    }

    private var isSignedIn: Bool {
        if case .signedIn = model.phase { true } else { false }
    }
}
