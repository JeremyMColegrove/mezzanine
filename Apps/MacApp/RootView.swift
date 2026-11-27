import AppCore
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
            case let .signedIn(user):
                ContentUnavailableView {
                    Label("Signed in as \(user.displayName)", systemImage: "person.crop.circle.badge.checkmark")
                } description: {
                    Text("Your servers and libraries will appear here next.")
                } actions: {
                    Button("Sign Out") { model.signOut() }
                }
            }
        }
        .alert("Keychain problem", isPresented: Binding(
            get: { model.storageError != nil },
            set: { if !$0 { model.storageError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.storageError ?? "")
        }
    }
}
