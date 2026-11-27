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

## Backend-neutral core (2026-11-26, after the M1 review)

- **`MediaCore` package** holds the app's own vocabulary: the models (`MediaItem`, `Library`, `MediaServer`…), `MediaError`, `ClientInfo`, `LinkCode`/`SignInEvent`, `PlaybackSource`/`PlaybackProgress`, and the two backend protocols, `AccountProvider` (sign in, refresh, list servers, connect) and `MediaServerBackend` (one server). It depends on nothing. PlexKit maps Plex into it; LibraryStore and PlaybackKit depend on MediaCore only. Dependency direction is now `Apps → AppCore → (LibraryStore, PlaybackKit, DesignSystem, PlexKit) → MediaCore`.
- **PlexKit's public surface is just `PlexAccountProvider` and `BackendKind.plex`.** DTOs, `PlexServerAPI`, `ServerConnector`, PINs and users are internal (tests use `@testable`). AppCore imports PlexKit only in `Composition/LiveBackends.swift`; the lint enforces this, and that MediaCore's code never names a backend.
- **Model changes:** `ItemID.key` (was `ratingKey`); IDs of versions, parts and streams are `String`; images are opaque `ImageRef`s (`primaryImage`, `backdrop`, `grandparentImage`, `Person.image`, `Chapter.image`) rendered by `imageURL(for:width:height:)`; `parentID`/`grandparentID` are `ItemID`s; `releaseDate` is a `CalendarDate` (no time zone, never shifts a day); `criticRating`/`audienceRating` are 0–10; watch state is `playCount`/`resumePosition`/`lastPlayedAt`; `colorTransfer` (was `colorTrc`). Plex-only strings are gone (`videoResolution` "1080", `videoFrameRate` "24p", `audioProfile`): derive from width/height and stream fields. `dynamicRange` and `isAtmos` are stored and filled in by the backend (`DynamicRange.from(colorTransfer:dolbyVision:hdr10Plus:)` is shared); Plex's Atmos text parsing stays in PlexKit. Open enums (`ItemType`, `Marker.Kind`) encode as plain strings.
- **External IDs are typed and on every item:** `MediaItem.externalIDs: [ExternalID]` (provider + value), including Plex's own `plex://` agent ID (provider `plex`) first. Listings and children send `includeGuids=1` (verified) so imdb/tmdb/tvdb are present without the detail call. Legacy agent GUIDs are normalised; `local://` is dropped. M2 matches titles across servers, and later across backends, on any shared `ExternalID`.
- **`playbackSource(for:)` replaces `directPlayURL` + `checkDirectPlay`.** It runs the one-byte pre-flight and returns URL, headers and an optional play-session ID, which is the shape other backends need (Jellyfin's PlaybackInfo). `reportProgress(_:)` with `PlaybackProgress` (carries `playSessionID`) replaces `reportTimeline`.
- **Canonical fixtures:** `Fixtures/canonical/*.json` are MediaCore models (sorted keys, ISO 8601 dates) that each recorded Plex response must map to (`CanonicalMappingTests`; `RECORD_CANONICAL=1` regenerates). A new backend records the same titles and maps to the same files. `MediaCoreTestSupport` (test-only product) loads them, so LibraryStore and PlaybackKit tests never parse server JSON.
- **Account storage:** one Keychain item `account.session` (an `AccountSession` as JSON) replaces `plex.accountToken` + `plex.user`; the client identifier moved from `plex.clientIdentifier` to `clientIdentifier` (migrated, so Plex doesn't see a new device). The old session format is not migrated: sign in once again. Sign-out also deletes the old items.

## Review fixes (2026-11-26)

- **Launch re-check no longer resurrects a signed-out session.** `AppModel` keeps the current `AccountSession`; after `refresh` returns it acts only if that session is unchanged, so a sign-out (or a different sign-in) during the check wins, including a late 401 for the old token.
- **No plain-HTTP connections by default.** `/identity` is unauthenticated and the machine identifier isn't secret, so over HTTP a device at a server's LAN address could pass the probe and receive the token. `ServerConnector` skips `http://` connections unless `PlexAccountProvider(allowInsecureConnections: true)`; a user setting for it comes with M4's settings. HTTPS `*.plex.direct` connections (local ones included) are verified by certificate.
- **Faster connect with a dead local address:** after the first remote answer, other probes get 300 ms more (not the full 3 s timeout). A working local answer still wins immediately. Cancelling a connect throws `CancellationError`, not `serverUnreachable`.
- **The direct-play pre-flight reads only the status** (`URLSession.bytes`, then cancel).
- **Base paths are kept** in player, image and subtitle URLs (servers behind a reverse proxy at `https://host/plex`), using the same URL builder as requests.
- **401 from a media server is `serverAccessDenied`,** not `unauthorized`: one revoked share doesn't sign the account out. Its alert says the server no longer accepts the account; other servers keep working.
- **Smaller fixes:** Keychain writes update in place (no delete-then-add window); the developer-session folder is re-tightened to 0700 even if it existed; decoding errors offer no pointless retry; undecodable items in a page are logged with a count.

## M2: LibraryStore (2026-11-26)

- **The cache is one SQLite file (GRDB over the system SQLite), treated as disposable.** It can live in Caches, which tvOS may purge. `LibraryStore.open(at:)` recreates it when it is missing or damaged, or was written by a newer app version (unknown migrations). Plex stays the source of truth: a lost cache costs one full sync (about 1.3 s for the owner's 1,400 items). Settings and tokens never live in it.
- **Schema (`Schema.v1`):** `server` → `library` → `item` (unique by `(serverID, key)`), with `genre`/`itemGenre`, `person`/`credit` (actor/director/writer + character), per-server `collection`/`itemCollection`, `mediaVersion` (size, resolution class, codecs, channels, dynamic range, DV profile, Atmos), `externalID`, `syncState` and the FTS5 table `itemSearch`. Deletes cascade, and a trigger removes the search row. Each item also stores its whole `MediaItem` as JSON (`payload`), which is what queries return. Watch state is also kept in columns that override the payload, so `updateWatchState` doesn't rewrite it.
- **Sync per (library, item type):** movie libraries sync movies; show libraries sync shows, seasons and episodes; music syncs artists, albums and tracks; other library types (photos) are kept as libraries only. The first sync, and any sync more than 24 h after the last full one (`fullSyncInterval`), lists everything and deletes what is gone. Otherwise it is incremental: `updatedSince` = the **latest change time seen, from the server's own timestamps** (`updatedAt`, `lastPlayedAt`), so device clock skew can't lose changes. Afterwards the server's count (`itemCount`) is compared with the cache's; a difference means a deletion or a missed change and triggers a full listing. A deleted-and-added pair (same count) or watch state cleared on another device waits for the daily full sync. A failed sync leaves the previous state, so the next one retries. Two syncs of one server at once share one run.
- **MediaCore changes for M2:** `MediaServerBackend.itemCount(in:type:)`; `updatedSince` now means "metadata **or watch state** changed" (Plex: two listings, see plex-api-notes.md); `MediaVersion.dynamicRange` (nil = unknown) and `isAtmos`, so HDR and audio filters work from listings. `DynamicRange` is `Hashable`. Canonical fixtures were regenerated for the two new fields.
- **Search:** FTS5 `trigram` over title, original title, people (cast, characters, directors, writers) and summary. Text is **folded in Swift** (case, diacritics, width) before indexing and querying, because the system SQLite's trigram tokenizer has no `remove_diacritics`. Every word must match. Words of three or more characters go through the index; shorter ones (trigrams can't match them) must appear in a title or a name. Words are quoted, so FTS operators are literal. **Ranking:** exact title or sort title, then title prefix, then all words in the title, then original title, then people, then anything else (summary); bm25 (weights 10/8/4/1) within a tier, then sort title. So title matches always beat summary matches. Seasons are excluded unless asked for.
- **Filters (`LibraryFilter`):** servers, libraries, library type, item type, watched/unwatched/in progress (shows and seasons by leaf counts), year range, decade, genres (any), person (cast/director/writer by name), runtime, resolution, dynamic range, audio codec, Atmos, added date. Everything combines with search text. **Media conditions must hold for one version** (a DTS SD copy plus an HDR10 4K copy is not "HDR10 with DTS"), and shows and seasons match through their episodes. **Resolution comes from frame size, with width counting too** (3840×1606 is 4K): 8K ≥ 6000×3600, 4K ≥ 3200×1800, 1080p ≥ 1700×1000, 720p ≥ 1200×700, otherwise SD.
- **Cross-server matching:** `otherSources(of:)` finds items of the same type on other servers sharing any `ExternalID`, including Plex's own `plex://` GUID. M4's title page uses it for the version/server picker.
- **Benchmark:** 5,000 synthetic items. The slowest of 45 searches and filtered searches took about 9 ms (target: under 50 ms).
- **The live full-sync test is in AppCoreTests** (`LibrarySyncIntegrationTests`), the one place that may combine PlexKit and LibraryStore. Like PlexKit's integration tests, it reads the Debug app's developer session and is skipped without one. AppCore's test target now depends on PlexKit and LibraryStore directly. The lint still allows PlexKit only in AppCore's `Composition/` sources.

## Owner answers after M2 (2026-11-26)

- **Sync never blocks the UI.** The app shows the cache immediately and syncs in the background: at launch, when the app comes back to the foreground (if the last sync is more than a few minutes old), and every so often while it stays open. The daily full re-list stays. **A "Sync now" button** (sidebar or library menu on Mac, settings on tvOS) runs a full sync of every server (`forceFull`), so deletions and watch state cleared on another device show up at once. The UI shows that a sync is running and when the last one finished, and a failed sync leaves the cache as it was, with a non-blocking error. Built in M4 as an AppCore sync coordinator (all servers, one at a time per server; `LibrarySync` already joins duplicate requests).
- **HDR on multi-version items in listings** (every version of a matched item is marked): accepted.
- **Episode search scope is a UI decision, still open.** Likely: home search finds series, not their episodes; a series page can search its own episodes. `LibraryFilter.types` plus a parent filter cover both, so M4/M8 picks it.

## M3: subtitles never choose the engine (owner decision, 2026-11-26)

- **The engine is chosen from the file alone** (container, video codec and tag, dynamic range, audio). The selected subtitle is not an input, so turning subtitles on never moves a Dolby Vision/Atmos file off AVPlayer. This replaces the brief's "choose MPV whenever a sidecar subtitle is selected". The audience is video enthusiasts: native DV output and Atmos passthrough come first.
- **On AVPlayer, the app draws every subtitle itself** (one style for all, needed for M5's settings): sidecar SRT and WebVTT downloaded from the server, and embedded text tracks (mov_text/tx3g, WebVTT) read through `AVPlayerItemLegibleOutput` with native rendering suppressed. **Subtitles that would need MPV (PGS, VobSub/DVD, ASS/SSA) are not offered for AVPlayer files**: they're filtered out of the track list rather than shown as unavailable. Accepted cost: the overlay doesn't appear in picture-in-picture or AirPlay.
- **Files that need MPV anyway** (MKV, DTS, TrueHD, `hev1` HEVC…) play in MPV with all their subtitles, which MPV renders itself.

## M3: PlaybackKit (2026-11-27)

- **`PlayerAdapter` is main-actor bound** (both engines are driven from the UI's actor), with async `load`/`seek`/`selectSubtitleTrack`, an `events` stream for `PlaybackSession`, and polled state for the UI. Every wait has a deadline (`ResumeOnce`: load 30 s, seek 10 s, mpv commands 30 s), so a player that stops answering fails with a typed `PlaybackError` instead of hanging.
- **`EngineSelector`** (pure function): AVPlayer for MP4/MOV/M4V with one video stream that is 8-bit H.264, HEVC tagged `hvc1`/`dvh1` (HDR10, HDR10+, HLG, Dolby Vision 5 and 8) or AV1 on devices with hardware AV1, and audio AAC/AC3/EAC3/ALAC/**MP3** (added: AVPlayer plays it). Everything else, and anything unknown, goes to MPV. The subtitle is not an input. Choosing an audio track the current engine can't play (DTS on an AVPlayer file) **reopens the file in MPV at the same position**, because hiding a DTS-HD track would be worse for this audience.
- **AVPlayer subtitles are drawn by the app** (`currentSubtitle`, `drawsSubtitles == false`): sidecar SRT/WebVTT parsed by `SubtitleParser` (italic and bold kept, other tags dropped, positioning not applied yet; UTF-8/UTF-16 with BOM, then Foundation's encoding detection, then Windows-1252), embedded mov_text/tx3g/608 through `AVPlayerItemLegibleOutput` with native rendering suppressed. The offset works for both (embedded cues are requested early and scheduled). **AVFoundation adds options that aren't tracks** (verified on macOS 27): a "Forced" copy of every text track, and an on-device speech transcription ("English (US) Transcribed") even on files without subtitles. Both are filtered out. Real forced tracks are left to M5, using the backend's `forced` flag.
- **AVPlayer can't send request headers** (no public `AVURLAsset` API), so it refuses a `PlaybackSource` with headers. Plex puts the token in the URL.
- **No audio delay on AVPlayer** (`supportsAudioDelay == false`; AVPlayer has no API for it). MPV uses `audio-delay`.
- **`MPVEngine`:** one mpv instance per engine, `keep-open=yes` (seeking back from the end works without reloading), `hr-seek=yes`, no automatic subtitles or sidecars by file name, `hwdec=auto-safe`. Sidecars are added with `sub-add … auto`. Video goes to a `CAMetalLayer` through `vo=gpu-next` and `gpu-api=vulkan` (MoltenVK); with no layer it decodes without output (tests). **On-screen output is unverified until M4's player view.** mpv's wakeup callback must be a plain nonisolated function: written as a closure inside the main-actor engine it inherits main-actor isolation and traps when mpv calls it from its thread (found in testing).
- **`PlaybackSession`:**
  - **Version and audio:** it picks the version (default: the first) and the audio track: the preferred language, else the server's selected or default stream.
  - **Track mapping:** it maps backend streams to engine tracks by position (the n-th audio stream is the engine's n-th audio track; embedded subtitles likewise among the offered ones) and sidecars by stream ID.
  - **Resume:** from the saved position unless it's in the first 5 s or the last 5 %.
  - **Progress reports:** sent on play, pause, buffering, seek, end and stop, and every 10 s while playing. Failures are logged, never shown.
  - **Prompts:** skip prompts for intro, credits and commercial markers, withdrawn in the marker's last second. The next-up prompt starts at the final credits marker, or in the last 30 s without one; when there is a next episode it replaces "skip credits".
  - **Remembering choices:** `onTrackChoice` reports the user's choices for M5 to store.
- **New fixture:** `multi_track.mp4` (H.264, AAC + AC3, two mov_text subtitles), so AVPlayer's contract tests can switch tracks.

## Native engine is next (owner, 2026-11-27)

- **Video quality, stability and freedom from bugs are the product's selling point.** Most files are MKV, so Dolby Vision, HDR and passthrough must work from MKV. Plan: `docs/native-engine-plan.md` (FFmpeg demux, then Apple's sample-buffer renderers, libdovi for DV profile 7 → 8.1, the app draws all subtitles, MPV only as a fallback).
- **Milestone order:** M3 (done) → **native engine** (starts with the go/no-go spike) → M4. The background sync coordinator stays at the start of M4.
- **Owner's test hardware:** Apple TV 4K, a Dolby Vision TV, 5.1 surround without Atmos, a Mac (M4 Pro), an iPhone 18 Pro. Atmos passthrough can be implemented, but the owner can't confirm the Atmos objects themselves.

## Playback planner (2026-11-27)

- **Conversion happens in the app, not on the server** (owner): the server only direct-plays the file's bytes, because other users' servers are unknown hardware and Plex versions. Server transcoding is only the bandwidth fallback (M5). The native sample-buffer engine is preferred over remuxing to HLS for AVPlayer (HLS can't carry TrueHD/DTS losslessly). See playback-architecture.md.
- **New `PlaybackPlanner` package** (MediaCore only; the lint forbids other imports): `PlaybackPlanner.plan` turns facts + environment + preferences + track selection into a `PlaybackPlan`. It replaces `EngineSelector` and `SubtitlePolicy` (moved in, M3 rules unchanged with today's engines) and the session's own track picking. PlaybackKit re-exports it (`@_exported import`), so `EngineChoice` etc. need no extra import.
- **The best plan wins, not the first engine:** each playable engine gets a plan; best picture, then Atmos, then channels; ties by native → AVPlayer → MPV. Found by the "more capability is never worse" property test (SDR-base Dolby Vision on an HDR display).
- ~~HEVC level correction~~ (removed the same day): the spike's level-6.1 diagnosis was wrong; the real cause was an `hvcC` without parameter sets (see "Native engine core"). `MediaStream.level` stays, as information.
- **Defaults chosen without asking (owner may change):** profile 7 → 8.1 conversion with a note; audio track = choice, then the preferred language (its selected, default, then first track), then the file's selected/default/first, without quality scoring yet; subtitles: the preferred language's non-forced track first.
- **Session fallback:** an engine that fails to open (`cannotOpen`, `unsupported`, `engine`) is excluded and the session re-plans; network errors are thrown at once. The failed player is stopped.


## Owner answers after the planner (2026-11-27)

- **Profile 7: keep converting to 8.1 by default.** It is the best picture on Apple hardware for both FEL and MEL. MPV offers nothing better, since it can't output Dolby Vision. The "base layer" setting stays as a hidden escape hatch for a file whose conversion looks wrong; no "use MPV" option.
- **Lossless audio first** (TrueHD/DTS-HD decoded to PCM over an EAC3 Atmos track) is the confirmed default.
- **Minimum Apple TV: Apple TV 4K 3rd generation (2022, A15) and later.** That model is what is tested; older ones aren't. No Apple TV decodes AV1 in hardware, so AV1 on tvOS goes to MPV (software decoding), and Dolby Vision profile 10 with it.

## Native engine core (2026-11-27)

- **Built and passing the shared contract**; details and test list in native-engine-plan.md "Step 2". Plans reach engines on `PlayerSource.plan` (optional; engines have defaults), so the contract suite didn't change.
- **`hvcC` without parameter sets is rebuilt from the first packet's in-band VPS/SPS/PPS.** This, not the HEVC level, was why the Blocks P5 file failed. The level rewriting was removed from the planner and the engine.
- **Colour extensions are required** on the format description (VideoToolbox decodes HDR10 as BT.709 without them); taken from the stream's parameter sets first, then the container.
- **`NativeFeature`** in `DeviceCapabilities` lists what the native engine can do; the planner plans only those. Built so far: none of the optional features.
- **The native engine stays off in the app** until bitmap subtitles (step 5), so PGS isn't hidden on files MPV shows it for today.
- **FFmpeg logging is limited to errors** (it writes to stderr and could print URLs with tokens).
- **Test-code lesson:** an `NSWindow` made in code is released on `close()` unless `isReleasedWhenClosed = false`; that crashed the test process.

## Native engine audio (2026-11-27, step 3)

- **AC3/EAC3 are always handed to the system compressed** on the native engine (and AVPlayer), not only when the output is a receiver: the system bitstreams or decodes them, and its decoding keeps Atmos on spatial-audio headphones. The planner's `.passthrough` now means this; notes still say when the output can't keep Atmos. `NativeFeature.built = [.passthrough]`.
- **Track switches and audio-delay changes restart only the audio**, so the picture never stops; the restarted audio starts 0.4 s ahead while playing.
- **Audio session** configured by the native engine on iOS/tvOS (see native-engine-plan.md "Step 3").
- **Native engine still off in the app** (owner, 2026-11-27: keep it off until PGS subtitles).

