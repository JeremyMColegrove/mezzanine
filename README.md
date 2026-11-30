# Streamarr

A native media-server client for macOS and tvOS (iOS later). Plex now; other backends (e.g. Jellyfin) plug in as adapters. See `SCAFFOLD_INSTRUCTIONS.md` for the brief.

## Setup

Requires Xcode 27 with the tvOS platform installed, plus `brew install xcodegen ffmpeg`.

```sh
xcodegen generate              # creates Streamarr.xcodeproj from project.yml
./scripts/make-fixtures.sh     # test media into Fixtures/media (git-ignored)
./scripts/test.sh              # builds every package for macOS/tvOS/iOS and runs all tests
```

Optional: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` for your signing team.

### Integration tests against your Plex account

Run the Mac app from Xcode (Debug) and sign in once. Debug builds share that sign-in with the tests
through `~/Library/Application Support/StreamarrDev/session.json`; after that, `./scripts/test.sh`
also runs the Plex integration tests. Re-record fixtures with
`RECORD=1 swift test --package-path Packages/PlexKit --filter PlexIntegrationTests`.

## Layout

- `Apps/MacApp`, `Apps/TVApp`: app targets (thin; platform layouts only)
- `Packages/MediaCore`: the app's own models, errors and backend protocols (`AccountProvider`, `MediaServerBackend`); knows no server API
- `Packages/PlexKit`: the Plex backend, mapping Plex's API into MediaCore; the only module that knows Plex
- `Packages/LibraryStore`: GRDB cache, sync, FTS5 search
- `Packages/PlaybackKit`: `PlayerAdapter`, AVPlayer and libmpv engines
- `Packages/AppCore`: view models, navigation, settings; `Composition/` is the one place that picks a backend
- `Packages/DesignSystem`: shared SwiftUI components
- `Fixtures/plex`: recorded, scrubbed Plex responses (wire format, for PlexKit tests only)
- `Fixtures/canonical`: what those responses must map to in MediaCore's models; other modules' tests use these
- `docs/`: API notes, decisions, licences

### Adding a backend

1. A new package (e.g. `JellyfinKit`) depending only on MediaCore, with internal DTOs mapped into MediaCore's models, and a public `AccountProvider`.
2. Record its responses into `Fixtures/<backend>/`, and test that they map to the files in `Fixtures/canonical/` (see `PlexKitTests/CanonicalMappingTests`).
3. Add its provider in `AppCore/Composition/` and an import exception in `scripts/lint-boundaries.sh`.

## License

Streamarr's own code is licensed under the [Apache License 2.0](LICENSE). Third-party libraries keep
their own licences (several are LGPL); see [`docs/licenses.md`](docs/licenses.md).

The Streamarr name and icon are not covered by that licence: builds you distribute yourself must use a
different name and icon.
