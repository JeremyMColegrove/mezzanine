import AppCore
import AppUI
import SwiftUI
import UIKit

/// The iPhone app: the shared screens (AppUI) with a bottom tab bar.
@main
struct StreamarriOSApp: App {
    @State private var model = AppModel.live(
        deviceName: UIDevice.current.name,
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )

    var body: some Scene {
        WindowGroup {
            StreamarrRoot()
                .environment(model)
                .task { await model.start() }
        }
    }
}
