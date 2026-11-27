import AppCore
import AppKit
import DesignSystem
import SwiftUI

/// Link-code sign-in: shows a code the user enters at plex.tv/link on any device.
struct SignInScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Theme.Spacing.large) {
            Image(systemName: "play.tv")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Sign in with Plex")
                .font(.largeTitle.bold())
            content
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if model.signIn == nil { model.beginSignIn() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.signIn?.state ?? .requestingCode {
        case .requestingCode, .finished:
            ProgressView("Getting a sign-in code…")
        case let .waiting(code, expiresAt):
            VStack(spacing: Theme.Spacing.medium) {
                Text("Go to **\(SignInModel.linkDisplayText)** on any device and enter this code:")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                LinkCodeView(code: code)
                CountdownText("Code expires in", until: expiresAt)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open \(SignInModel.linkDisplayText)") { openURL(SignInModel.linkURL) }
                        .keyboardShortcut(.defaultAction)
                    Button("Copy Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    }
                    .keyboardShortcut("c", modifiers: .command)
                }
                .controlSize(.large)
                Text("This window continues by itself once you've entered the code.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case let .failed(message):
            VStack(spacing: Theme.Spacing.medium) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .multilineTextAlignment(.center)
                Button("Try Again") { model.signIn?.start() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
    }
}
