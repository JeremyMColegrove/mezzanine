import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// Plex Home: pick a household member; protected members ask for their PIN first.
struct SwitchUserSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var users: [HomeUser]?
    @State private var loadError: String?
    @State private var pinFor: HomeUser?
    @State private var pin = ""
    @State private var pinError: String?
    @State private var switching = false
    @FocusState private var pinFocused: Bool

    var body: some View {
        VStack(spacing: 20) {
            Text(pinFor.map { "Enter \($0.name)’s PIN" } ?? "Switch User").font(.title2.bold())
            if let user = pinFor {
                pinEntry(for: user)
            } else if let users {
                if users.isEmpty {
                    Text("This account has no other Plex Home users.").foregroundStyle(.secondary)
                } else {
                    userGrid(users)
                }
            } else if let loadError {
                Text(loadError).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again") { Task { await load() } }
            } else {
                ProgressView()
            }
            HStack {
                Spacer()
                if pinFor != nil {
                    Button("Back") { pinFor = nil; pin = ""; pinError = nil }
                }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .task { await load() }
    }

    private func userGrid(_ users: [HomeUser]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 16)], spacing: 16) {
            ForEach(users) { user in
                Button { choose(user) } label: {
                    VStack(spacing: 8) {
                        RemoteImage(url: user.avatar, maxPixelSize: 160) {
                            Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                        }
                        .frame(width: 72, height: 72)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Theme.accent, lineWidth: model.isCurrentUser(user) ? 3 : 0))
                        HStack(spacing: 4) {
                            Text(user.name).lineLimit(1)
                            if user.isProtected { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
                        }
                        if model.isCurrentUser(user) { Text("Current").font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(8)
                }
                .buttonStyle(.plain)
                .disabled(switching || model.isCurrentUser(user))
                .accessibilityLabel(user.name + (user.isProtected ? ", needs PIN" : ""))
            }
        }
    }

    private func pinEntry(for user: HomeUser) -> some View {
        VStack(spacing: 10) {
            SecureField("PIN", text: $pin)
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
                .multilineTextAlignment(.center)
                .focused($pinFocused)
                .onAppear { pinFocused = true }
                .onChange(of: pin) { pin = String(pin.filter(\.isNumber).prefix(4)) }
                .onSubmit { submit(user) }
            if let pinError { Text(pinError).font(.callout).foregroundStyle(.red) }
            Button("Switch") { submit(user) }
                .keyboardShortcut(.defaultAction)
                .disabled(pin.count != 4 || switching)
        }
    }

    private func load() async {
        loadError = nil
        do {
            users = try await model.homeUsers()
        } catch {
            loadError = AlertContent.forError(error).message
        }
    }

    private func choose(_ user: HomeUser) {
        if user.isProtected {
            pinFor = user
            pin = ""
            pinError = nil
        } else {
            perform(user, pin: nil)
        }
    }

    private func submit(_ user: HomeUser) {
        guard pin.count == 4 else { return }
        perform(user, pin: pin)
    }

    private func perform(_ user: HomeUser, pin: String?) {
        switching = true
        Task {
            defer { switching = false }
            do {
                try await model.switchUser(to: user, pin: pin)
                dismiss()
            } catch MediaError.wrongPIN {
                pinError = "Wrong PIN. Try again."
                self.pin = ""
            } catch {
                model.alert = .forError(error)
                dismiss()
            }
        }
    }
}
