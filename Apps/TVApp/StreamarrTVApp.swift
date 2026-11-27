import AppCore
import DesignSystem
import SwiftUI
import UIKit

/// tvOS app. Full layouts come in Milestone 6; sign-in works now.
@main
struct StreamarrTVApp: App {
    @State private var model = AppModel.live(
        deviceName: UIDevice.current.name,
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    )

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .tint(Theme.accent)
                .environment(model)
                .task { await model.start() }
        }
    }
}

struct TVRootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .launching:
            ProgressView()
        case .signedOut:
            TVSignInScreen()
        case let .signedIn(user):
            ContentUnavailableView {
                Label("Signed in as \(user.displayName)", systemImage: "person.crop.circle.badge.checkmark")
            } actions: {
                Button("Sign Out") { model.signOut() }
            }
        }
    }
}

struct TVSignInScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 48) {
            Text("Sign in with Plex").font(.title.bold())
            switch model.signIn?.state ?? .requestingCode {
            case .requestingCode, .finished:
                ProgressView()
            case let .waiting(code, expiresAt):
                Text("On your phone or computer, go to **\(SignInModel.linkDisplayText)** and enter:")
                LinkCodeView(code: code)
                CountdownText("Code expires in", until: expiresAt).foregroundStyle(.secondary)
            case let .failed(message):
                Text(message)
                Button("Try Again") { model.signIn?.start() }
            }
        }
        .onAppear {
            if model.signIn == nil { model.beginSignIn() }
        }
    }
}
