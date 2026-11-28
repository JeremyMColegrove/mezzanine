import AppCore
import DesignSystem
import SwiftUI

@main
struct StreamarrMacApp: App {
    @State private var model = AppModel.live(
        deviceName: Host.current().localizedName ?? "Mac",
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )

    var body: some Scene {
        WindowGroup {
            RootView()
                // Small enough for a movie-shaped window (2.4:1 is short), which it keeps after
                // the player closes.
                .frame(minWidth: 480, minHeight: 200)
                .tint(Theme.accent)
                .environment(model)
                .task { await model.start() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Sync Now") { model.library?.syncNow() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.library == nil)
            }
            CommandMenu("Account") {
                Button("Switch User…") { model.showsUserSwitcher = true }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                    .disabled({ if case .signedIn = model.phase { false } else { true } }())
                Button("Sign Out") { model.signOut() }
                    .disabled({ if case .signedIn = model.phase { false } else { true } }())
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .tint(Theme.accent)
        }
    }
}
