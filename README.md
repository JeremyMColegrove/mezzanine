# Streamarr

A native Plex client for macOS and tvOS (iOS later). See `SCAFFOLD_INSTRUCTIONS.md` for the brief.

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
- `Packages/PlexKit`: everything that knows about Plex
- `Packages/LibraryStore`: GRDB cache, sync, FTS5 search
- `Packages/PlaybackKit`: `PlayerAdapter`, AVPlayer and libmpv engines
- `Packages/AppCore`: view models, navigation, settings
- `Packages/DesignSystem`: shared SwiftUI components
- `docs/`: API notes, decisions, licences
