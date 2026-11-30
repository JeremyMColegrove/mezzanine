# Mezzanine

A native Plex client for Apple TV, Mac and iPhone, built for people who care how their library looks and sounds.

## Why

People are using AI to build Photoshop clones overnight. Meanwhile, if you're a video enthusiast with a
library you've carefully built, you still have two choices for quality playback: Plex or Infuse.
Mezzanine is a third option. It's for anyone with Apple devices and a Plex server who wants a premium,
high-quality experience without compromise. Plex is first; more servers are coming.

## What makes it good
- **Auto quality switching** It can automatically adjust your quality on the fly (transcoding enabled servers only) to avoid buffering even when network conditions change.
- **Highest-quality playback.** It plays the original file by default. Dolby Vision (including profile 7,
  converted on the device), HDR10 and HLG are supported, audio is decoded losslessly, and the TV switches to
  the film's frame rate and dynamic range.
- **Our own playback engine.** It decodes with VideoToolbox and draws PGS, VobSub and styled ASS subtitles
  itself. AVPlayer and libmpv are there as fallbacks, so nearly any file plays.
- **Native Apple TV.** It uses real tvOS focus, Liquid Glass, Siri Remote scrubbing and Top Shelf, and
  feels like an Apple app, not a web view in a frame.
- **Fast.** Your library is cached locally, so it opens instantly and search works offline. The player
  controls stay smooth during 4K playback.
- **Simple.** Sign in once with a link code. Every server on your account is merged into one library,
  so there's no server picker and nothing to configure.
- **The details.** Skip intro and credits, a next-episode countdown, audio and subtitles remembered for each
  series, scrubbing thumbnails, a sleep timer, Plex Home users, and watch progress that syncs with the official
  Plex apps.
- **Music (coming in M9).** Gapless, lossless music playback with its own home screen for albums and artists.

## Roadmap

| Milestone | Feature | Status |
| --- | --- | --- |
| M0–M3 | Foundations: Plex integration, local library cache and search, playback engines | ✅ Done |
| M4–M5 | Mac app: player, skip intro/credits, remembered tracks, thumbnails, Plex Home, auto quality | ✅ Done |
| M5.5 | Shared redesign across Apple TV, Mac and iPhone | ✅ Done |
| M6 | Apple TV app: Top Shelf, frame rate and HDR matching, playback hardening | ✅ Done |
| M7 | Netflix-style home: genre and decade rows, collections, "Because you watched" | 🚧 In progress |
| M8 | Instant search, saved smart rows, custom collections | ⏳ Not yet completed |
| M9 | Music playback: artists, albums, playlists, gapless, Now Playing | ⏳ Not yet completed |
| M10 | iCloud settings sync, iPad layouts | ⏳ Not yet completed |
| Later | More servers (e.g. Jellyfin) | ⏳ Not yet completed |

## Contributing

Issues and pull requests are welcome. For anything large, please open an issue first so we can talk it
through.

Requires Xcode 27 with the tvOS platform, plus `brew install xcodegen ffmpeg`.

```sh
xcodegen generate              # creates Mezzanine.xcodeproj from project.yml
./scripts/make-fixtures.sh     # test media into Fixtures/media (git-ignored)
./scripts/test.sh              # builds every package for macOS/tvOS/iOS and runs all tests
```

Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` to set your signing team. To run the Plex
integration tests, run the Debug Mac app once and sign in, and the tests reuse that sign-in. The
architecture and the reasons behind it are in [`docs/`](docs/). Start with
[`decisions.md`](docs/decisions.md) and [`playback-architecture.md`](docs/playback-architecture.md).

The code is split into Swift packages. `MediaCore` holds the models, `PlexKit` is the only module that
knows Plex, and `PlaybackKit` holds the engines. Adding another backend, such as Jellyfin, means adding
a new package next to `PlexKit`.

## About me

I'm a full-time software engineer. I built Mezzanine with Claude as a pair programmer: I set the
direction, made the product and design calls, reviewed every change, and tested the results on my own
Apple TV, Mac and iPhone. It's the app I wanted for my own library.

## License

Mezzanine's own code is licensed under the [Apache License 2.0](LICENSE). Third-party libraries keep
their own licences (several are LGPL); see [`docs/licenses.md`](docs/licenses.md).

The Mezzanine name and icon are not covered by that licence: builds you distribute yourself must use a
different name and icon.
