import AppCore
import AppUI
import SwiftUI
import UIKit

/// The Apple TV app: the shared screens (AppUI). tvOS-only extras (Top Shelf, display-criteria
/// matching) come in M6.
@main
struct StreamarrTVApp: App {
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
