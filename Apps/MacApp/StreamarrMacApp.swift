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
                .frame(minWidth: 720, minHeight: 480)
                .tint(Theme.accent)
                .environment(model)
                .task { await model.start() }
        }
        .commands {
            CommandMenu("Account") {
                Button("Sign Out") { model.signOut() }
                    .disabled({ if case .signedIn = model.phase { false } else { true } }())
            }
        }
    }
}
