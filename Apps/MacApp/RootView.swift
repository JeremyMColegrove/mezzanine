import AppCore
import DesignSystem
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .launching:
                ProgressView()
            case .signedOut:
                SignInScreen()
            case .signedIn:
                if let library = model.library {
                    MainView(library: library)
                } else {
                    ProgressView()
                }
            }
        }
        .errorAlert($model.alert)
        .sheet(isPresented: $model.showsUserSwitcher) { SwitchUserSheet() }
    }
}
