import AppCore
import AppUI
import SwiftUI
import UIKit

/// The Apple TV app: the shared screens (AppUI), plus the Top Shelf's links (`streamarr://`,
/// from the TVTopShelf extension).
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
                .onOpenURL { model.open($0) }
        }
    }
}
