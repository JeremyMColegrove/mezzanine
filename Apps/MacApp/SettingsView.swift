import AppCore
import MediaCore
import SwiftUI

/// The Settings window (⌘,): General (account, library, connections) and Playback.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            PlaybackSettingsView()
                .tabItem { Label("Playback", systemImage: "play.rectangle") }
        }
        .frame(width: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Account") {
                if case let .signedIn(account) = model.phase {
                    LabeledContent("Signed in as", value: account.displayName)
                    HStack {
                        Button("Switch User…") { model.showsUserSwitcher = true }
                        Button("Sign Out") { model.signOut() }
                    }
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
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Languages, subtitles (when they appear and how they look), skipping and autoplay.
private struct PlaybackSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section {
                Toggle("Auto quality", isOn: $settings.autoQuality)
            } header: {
                Text("Quality")
            } footer: {
                Text("Auto starts each title on the best quality your connection carries (measured on earlier titles, or with a quick check before the first), switches down before the buffer runs out so playback doesn't stop, and back up when the connection recovers. Scrubbing keeps the quality. Off: always the original file, with an offer to lower the quality if playback keeps pausing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Audio") {
                Picker("Preferred language", selection: $settings.audioLanguage) {
                    Text("The file's default").tag(String?.none)
                    Divider()
                    ForEach(AppSettings.languageOptions) { Text($0.name).tag(Optional($0.code)) }
                }
            }

            Section {
                Picker("Show subtitles", selection: $settings.subtitleMode) {
                    ForEach(SubtitleMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Language", selection: $settings.subtitleLanguage) {
                    Text("None").tag(String?.none)
                    Divider()
                    ForEach(AppSettings.languageOptions) { Text($0.name).tag(Optional($0.code)) }
                }
                .disabled(settings.subtitleMode == .off)
            } header: {
                Text("Subtitles")
            } footer: {
                Text(settings.subtitleMode.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Size", selection: $settings.subtitleStyle.size) {
                    ForEach(SubtitleStyle.Size.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Colour", selection: $settings.subtitleStyle.color) {
                    ForEach(SubtitleStyle.Color.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Edge", selection: $settings.subtitleStyle.edge) {
                    ForEach(SubtitleStyle.Edge.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Background", selection: $settings.subtitleStyle.background) {
                    ForEach(SubtitleStyle.Background.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SubtitlePreview(style: settings.subtitleStyle)
            } header: {
                Text("Subtitle appearance")
            } footer: {
                Text("Styled (ASS) subtitles keep their own look, and picture subtitles (Blu-ray, DVD) are shown as they are.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Match the output sample rate", isOn: $settings.matchSampleRate)
            } header: {
                Text("Audio")
            } footer: {
                Text("Sets your audio output to each track's sample rate (44.1, 48, 96 kHz…) while it plays, so the sound isn't resampled. The previous rate comes back afterwards. Doesn't apply to Dolby Digital passed to a receiver.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Skip intros automatically", isOn: $settings.autoSkipIntro)
                Toggle("Skip credits automatically", isOn: $settings.autoSkipCredits)
                Toggle("Play the next episode automatically", isOn: $settings.autoplayNext)
            } header: {
                Text("Skipping and autoplay")
            } footer: {
                Text("Skipping needs the server to have detected intros and credits (a Plex Pass feature). The final credits are never skipped: with autoplay on, the next episode starts \(AppSettings.nextUpCountdown) seconds into them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A sample line in the chosen style, over a dark picture-like background.
private struct SubtitlePreview: View {
    let style: SubtitleStyle

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(white: 0.35), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
            StyledSubtitleText(text: AttributedString("The quick brown fox jumps over the lazy dog."), style: style,
                               videoHeight: 160)
                .padding(.bottom, 12)
        }
        .frame(height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

private extension SubtitleMode {
    var title: String {
        switch self {
        case .off: "Never"
        case .forcedOnly: "Forced only"
        case .automatic: "Automatically"
        case .always: "Always"
        }
    }

    var explanation: String {
        switch self {
        case .off: "Subtitles stay off until you pick one in the player."
        case .forcedOnly: "Only forced subtitles: signs and lines in another language."
        case .automatic: "Full subtitles when the audio is in another language; otherwise only forced ones (signs and foreign lines)."
        case .always: "Full subtitles in your language whenever a title has them."
        }
    }
}

private extension SubtitleStyle.Size {
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra large"
        }
    }
}

private extension SubtitleStyle.Color {
    var title: String {
        switch self {
        case .white: "White"
        case .yellow: "Yellow"
        }
    }
}

private extension SubtitleStyle.Edge {
    var title: String {
        switch self {
        case .outline: "Outline"
        case .dropShadow: "Drop shadow"
        case .none: "None"
        }
    }
}

private extension SubtitleStyle.Background {
    var title: String {
        switch self {
        case .none: "None"
        case .translucent: "Translucent box"
        case .solid: "Solid box"
        }
    }
}
