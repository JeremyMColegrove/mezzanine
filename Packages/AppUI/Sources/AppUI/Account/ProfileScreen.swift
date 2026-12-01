import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// The Profile tab, left of Home and so one step away on every device (owner, 2026-11-30): the
/// signed-in user, Watch / Listen, Settings, Switch User and Sign Out. Laid out like the settings
/// pages: the picture on the side (Apple TV, Mac), a grouped list.
struct ProfileScreen: View {
    let library: LibraryModel
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmsSignOut = false

    var body: some View {
        SettingsPage(title: account?.displayName ?? "Profile",
                     side: .avatar(name: account?.displayName ?? "?", imageURL: account?.avatar)) {
            if library.availableModes.count > 1 {
                Section("Mode") {
                    ForEach(library.availableModes, id: \.self) { mode in
                        Button {
                            if mode != library.mode { switchMode(library, to: mode, reduceMotion: reduceMotion) }
                        } label: {
                            HStack {
                                Label(mode.title, systemImage: mode.toolbarImage)
                                Spacer(minLength: 0)
                                if mode == library.mode {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Palette.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .profileRow()
                        }
                        .profileRowButton()
                        .accessibilityAddTraits(mode == library.mode ? .isSelected : [])
                    }
                }
            }
            Section {
                RouteLink(.settings, isRow: true) {
                    Label("Settings", systemImage: "gearshape")
                }
                Button { model.showsUserSwitcher = true } label: {
                    Label("Switch User…", systemImage: "person.2").profileRow()
                }
                .profileRowButton()
                Button(role: .destructive) { confirmsSignOut = true } label: {
                    Label("Sign Out…", systemImage: "rectangle.portrait.and.arrow.right").profileRow()
                }
                .profileRowButton()
            }
        }
        .alert("Sign out of Plex?", isPresented: $confirmsSignOut) {
            Button("Sign Out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Mezzanine forgets your servers and library on this device. You'll need to sign in with Plex again.")
        }
    }

    private var account: Account? {
        if case let .signedIn(account) = model.phase { return account }
        return nil
    }
}

private extension View {
    /// The whole row is the target.
    func profileRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// Mac: a list row, not a push button (a Mac form draws buttons bordered). iPhone and Apple
    /// TV: the list's own row style.
    @ViewBuilder
    func profileRowButton() -> some View {
        #if os(macOS)
        buttonStyle(.plain)
        #else
        self
        #endif
    }
}
