import AppCore
import SwiftUI

/// The Settings window (⌘,).
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Account") {
                if case let .signedIn(account) = model.phase {
                    LabeledContent("Signed in as", value: account.displayName)
                    Button("Sign Out") { model.signOut() }
                } else {
                    Text("Not signed in").foregroundStyle(.secondary)
                }
            }
            if let library = model.library {
                Section("Library") {
                    LabeledContent("Last updated") {
                        if library.sync.isSyncing {
                            Text("Syncing…")
                        } else if let last = library.sync.lastSyncedAt {
                            Text(last, format: .relative(presentation: .named))
                        } else {
                            Text("Never")
                        }
                    }
                    HStack {
                        Button("Sync Now") { library.syncNow() }
                            .disabled(library.sync.isSyncing)
                        Button("Rebuild Library Cache…") { Task { await library.rebuildCache() } }
                    }
                    Text("Sync Now re-lists every library, so removed titles disappear straight away. Streamarr also syncs by itself in the background.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Connections") {
                Toggle("Allow insecure (HTTP) connections", isOn: $settings.allowInsecureConnections)
                Text("Only for servers without HTTPS. Over HTTP your server sign-in crosses the network unencrypted. Takes effect the next time Streamarr opens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
