# Decisions

Short log of non-obvious choices. Newest last.

## M0

- **MPVKit pinned to `1.1.0-n9.0.2`, LGPL product.** We depend on the `MPVKit` product, not `MPVKit-GPL`. The GPL variant adds Samba support and would make the whole app GPL. The pin is exact because MPVKit ships prebuilt binaries per tag; upgrades should be deliberate.
- **GRDB pinned to `7.12.0`**, using the system SQLite. `LibraryStoreTests/SQLiteCapabilityTests` confirms the FTS5 trigram tokenizer is available before M2 builds on it.
- **The generated `.xcodeproj` is git-ignored.** `project.yml` is the source of truth and the thing reviewed in diffs; run `xcodegen generate` after pulling.
- **Signing lives in `Config/Shared.xcconfig`,** overridable by the git-ignored `Config/Local.xcconfig`. Target settings in `project.yml` deliberately set no signing keys, because target settings would override the xcconfig. Without a team, macOS builds are ad-hoc signed.
- **App sandbox on macOS** with only `network.client`. ATS allows local networking (`NSAllowsLocalNetworking`) because Plex servers on a LAN are often plain HTTP on an IP address; remote connections still need HTTPS.
- **PGS fixture is generated, not downloaded.** FFmpeg cannot encode PGS, so `scripts/gen_pgs.py` writes a minimal valid `.sup` stream (PCS/WDS/PDS/ODS/END segments, RLE bitmap of the text "PGS"), which FFmpeg muxes into MKV. No third-party sample, so no licence question.
- **Fixture audio is mono.** The clips exist to exercise codecs, containers and track switching; channel layouts in the UI come from Plex metadata, not from these files.
- **Boundary rules are linted** by `scripts/lint-boundaries.sh` (run by `test.sh`): Plex hosts/headers/paths only in PlexKit; AVKit/Libmpv only in PlaybackKit; GRDB only in LibraryStore; AppKit/UIKit in shared packages only under a `Platform/` directory and behind `#if os(...)`/`#if canImport(...)`; no unscrubbed tokens in `Fixtures/plex`. Dependency direction itself is enforced by the package manifests.
- **tvOS and iOS are build-only in `test.sh`** (`build-for-testing`, so test targets must compile too). Tests run on macOS. Running them in the tvOS Simulator needs a simulator runtime, which isn't installed yet.
- **M0 proves MPVKit playback headlessly.** `PlaybackKit`'s internal `MPVProbe` plays each fixture through libmpv with `vo=null`/`ao=null`/`untimed`, checking it reaches the end with the expected tracks and chapters. On-screen rendering (Metal layer) belongs to `MPVEngine` in M3.
- **PlaybackKit links system frameworks on MPVKit's behalf.** MPVKit 1.1.0's static libraries need CoreGraphics, CoreText, IOSurface, QuartzCore, and on iOS/tvOS also UIKit and OpenGLES, but its manifest does not link them there, so the iOS/tvOS link failed. PlaybackKit's `linkerSettings` adds them. This links them only; no shared source imports UIKit. Revisit when upgrading MPVKit.
- **`MPVProbe` sets `sub-auto=no`.** Otherwise mpv loads `sidecar.en.*` next to `sidecar.mp4` by itself. M3's `MPVEngine` must decide sidecar loading explicitly from Plex's stream list rather than from mpv's filename matching.

## Owner clarifications (2026-11-26)

These change the brief; later milestones follow them.

- **One Plex account, many servers.** Signing in once brings in every server the account can see (owned and shared). All of them are usable at the same time; there is no single "current server".
  - M1: `MediaBackend` splits into an account level (sign-in, the resource list) and a per-server client (libraries, items, playback). The Keychain stores the account token plus each server's `accessToken` from `/api/v2/resources`. Connection selection runs per server.
  - M2: every cached row is keyed by `(serverID, ratingKey)`, and sync runs per server.
- **Merged browsing, with a per-server view.** Home, rows and search combine all servers. The same title on several servers appears once, with several sources; it is matched on Plex's `guid` (e.g. `plex://movie/…`), and the match key must be verified against real responses in M1. The sidebar can still drill into one server's libraries. Picking a version/server at play time is part of the title page.
- **Sign-in uses the link code only** (PIN flow: show the code, the user enters it at plex.tv/link), the same on Mac and Apple TV. "SSO" here means Plex's own account login on another device; no embedded web sign-in.

## M1: sign-in (started 2026-11-26)

- **Sign-in first, so the token comes from our own code.** `PlexKit.PinSignIn` runs the link-code flow (create PIN, poll every 2 s, replace the code when it expires or disappears, tolerate brief network loss while polling, fetch the user). The Mac and TV apps use it through `AppCore.AppModel`.
- **`strong=false` PINs** (see plex-api-notes.md): short codes for plex.tv/link.
- **Keychain layout** (`AppCore.KeychainStore`, service `app.streamarr`): `plex.clientIdentifier` (generated once, kept on sign-out), `plex.accountToken`, `plex.user` (JSON, so the app opens signed in while offline). Items use `AfterFirstUnlockThisDeviceOnly`. On macOS this is the login keychain, which works with ad-hoc signing; the data-protection keychain would need a team ID.
- **On launch** the saved account is shown immediately, then re-checked with plex.tv: a 401 signs out; offline keeps the account.
- **Integration tests reuse the app's sign-in (owner request).** Tests can't read the app's Keychain item without a macOS permission prompt, and the prompt comes back after every rebuild. So **Debug** Mac builds also write `~/Library/Application Support/StreamarrDev/session.json` (token, client identifier, username; folder 0700, file 0600) on sign-in and on launch, and delete it on sign-out. `MacApp-Debug.entitlements` adds a sandbox exception for that folder only; Release uses `MacApp.entitlements` with no exceptions, and `DeveloperSession.liveDirectory` is nil outside `DEBUG && os(macOS)`. PlexKit's integration suite (`PlexIntegrationTests`, tag `integration`) runs whenever the file exists, and is skipped otherwise. `PLEX_TEST_TOKEN`/`PLEX_TEST_URL` in the environment override it. This replaces the brief's `.env`-only setup and an earlier `plex-dev` command-line tool, which was dropped.
- **Fixture scrubber** (PlexKit test support, used when `RECORD=1`) removes tokens, identifiers, names, emails, IP addresses (including the dashed form in plex.direct hostnames), plex.direct certificate hashes and geolocation. It uses stable placeholders so cross-references survive. It collects identifiers in a first pass, so one embedded in a URL is caught regardless of key order.
- **The boundary lint ignores comment lines,** so doc comments may mention plex.tv.

## M1: servers and library (2026-11-26)

- **Split API surface (multi-server decision):** `PlexAccountAPI` (plex.tv: PINs, user, `servers(token:)`), `ServerConnector` (chooses a connection per server), and `PlexServerAPI`, which conforms to the `MediaServerBackend` protocol (one server: libraries, paged items, detail, children, image/direct-play/subtitle URLs, timeline, watched). The brief's single `MediaBackend` was split this way so several servers can be used at once. Other modules depend on the protocol.
- **`ItemID` = (server machine identifier, ratingKey).** Rating keys are only unique within one server.
- **Connection choice:** probe all connections in parallel via `/identity` (3 s timeout), requiring the machine identifier to match. Return immediately on a working local connection; otherwise choose the lowest-latency remote, and relay last.
- **Shared servers use their own `accessToken`** from resources; the account token is only a fallback.
- **Lenient decoding:** every field optional; arrays decoded element by element (`Failable`), so one malformed item is skipped and the page still loads. The page offset advances by what the server returned, so a skipped item never causes an endless loop.
- **Units:** the models use seconds (`TimeInterval`) and `Date`; Plex's milliseconds and Unix seconds stay inside PlexKit.
- **Tokens in URLs:** image, direct-play and subtitle URLs carry `X-Plex-Token` in the query, because players and image loaders can't add headers. Requests made by PlexKit itself send the token as a header. Absolute (external) image URLs never get the token. None of these URLs are logged.
- **Progress tests are opt-in** (`PLEX_TEST_MUTATIONS=1`), because scrobbling leaves a play-history entry that unscrobbling doesn't remove.
- **Scrubber keeps catalogue IDs** (`imdb://`, `tmdb://`, `tvdb://`): they're public and M2 needs them for cross-server matching. It now also redacts file paths, `Location.path` and library UUIDs.
- **Chapter titles** are mapped from Plex's `tag` at the owner's request, although no file on the test server has named chapters.
- **Dynamic range is derived in PlexKit** (`MediaStream.dynamicRange`): Dolby Vision (with profile) takes precedence over HDR10+/HDR10/HLG (from `colorTrc`), otherwise SDR. `isAtmos` comes from the audio profile text. M2's HDR and audio filters and M3's engine selector use these rather than raw fields.
- **Remote-streaming refusal (owner: "guess")**: playback first does a one-byte pre-flight (`checkDirectPlay`). HTTP 403 on a remote or relay connection maps to `remoteStreamingNotAllowed`, which the app shows as a native alert ("Can't Stream Away from Home") explaining the Plex Pass / Remote Watch Pass requirement, with no retry button. Unverified; see plex-api-notes.md.
- **Error alerts**: `DesignSystem.AlertContent` plus `.errorAlert(_:retry:)` (a native SwiftUI alert, focus- and keyboard-friendly on both platforms); `AppCore` builds the content from typed errors (`AlertContent.forError`). `AppModel.alert` replaces the old string-only Keychain error.
