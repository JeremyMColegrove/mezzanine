# Mezzanine

A native Plex client for Apple TV, Mac and iPhone, for movies, TV and music, built for people who care how their library looks and sounds.

## Why

People are using AI to build Photoshop clones overnight. Meanwhile, if you're a video enthusiast with a
library you've carefully built, you still have two choices for quality playback: Plex or Infuse.
Mezzanine is a third option. It's for anyone with Apple devices and a Plex server who wants a premium,
high-quality experience without compromise. Plex is first; more servers are coming.

## What makes it good
- **Auto quality.** It can automatically adjust your quality on the fly (transcoding enabled servers only) to avoid buffering even when network conditions change.
- **Highest-quality playback.** It plays the original file by default. Dolby Vision (including profile 7,
  converted on the device), HDR10 and HLG are supported, and audio is decoded losslessly.
- **Our own playback engine.** It decodes with VideoToolbox and draws PGS, VobSub and styled ASS subtitles
  itself. AVPlayer and libmpv are there as fallbacks, so nearly any file plays.
- **Native Apple TV.** It uses real tvOS focus, Liquid Glass, Siri Remote scrubbing and Top Shelf.
- **Fast.** Your library is cached locally, so it opens instantly and search works offline. The player
  controls stay smooth during 4K playback.
- **Simple.** Sign in once with a link code. Every server on your account is merged into one library,
  so there's no server picker and nothing to configure.
- **The details.** Skip intro and credits, a next-episode countdown, audio and subtitles remembered for each
  series, scrubbing thumbnails, a sleep timer, Plex Home users, and watch progress that syncs with the official
  Plex apps.
- **Watch and Listen.** The app has two modes. Watch is for movies and TV shows. Listen is a full music
  app with its own home, library and search. Switch between them from the Settings tab (or ⌘1 / ⌘2 on the Mac).
  If your account only has one kind of library, you won't see the switch.
- **Music.** Music has its own audio engine, separate from the video player. Playback is gapless and
  lossless, plays at each file's own sample rate, and handles a change of headphones or DAC without a hiccup.
  The Listen home has On Repeat, Recently Played, Mixes for You, Top Songs, Recently Added and
  Forgotten Favourites. You can browse artists, albums and songs, and use a queue with Play Next, shuffle and repeat.
  Playlists sync with Plex and can be created, edited and reordered, with Undo.
- **Now Playing.** A full-screen view built for the TV: the album cover sits over a slowly moving blur of
  its colours, and the controls fade away while music plays. There's a mini player on every device. On
  Apple TV the Siri Remote controls everything, and on iPhone you can pick AirPlay or Bluetooth
  speakers. Music keeps playing in the background.
- **One layout everywhere.** Every device uses the system tab view, drawn the way each platform
  draws it. On the Mac you can swipe back on the trackpad.

## Roadmap

| Milestone | Feature | Status |
| --- | --- | --- |
| M0–M3 | Foundations: Plex integration, local library cache and search, playback engines | ✅ Done |
| M4–M5 | Mac app: player, skip intro/credits, remembered tracks, thumbnails, Plex Home, auto quality | ✅ Done |
| M5.5 | Shared redesign across Apple TV, Mac and iPhone | ✅ Done |
| M6 | Apple TV app: Top Shelf, frame rate and HDR matching, playback hardening | ✅ Done |
| M7 | Netflix-style home: genre and decade rows, collections, "Because you watched" | ✅ Done |
| M8 | Search improvements | ✅ Done |
| M9 | Music: Watch and Listen modes, gapless playback, artists, albums, playlists, Now Playing | ✅ Done |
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
integration tests, run the Debug Mac app once and sign in, and the tests reuse that sign-in. Tests
never stream video from the server unless you set `PLEX_TEST_PLAYBACK=1`; the Dolby Vision playback
tests use half-second clips cut once with `RECORD_CLIPS=1 swift test --filter ServerClipRecorder` in
`Packages/AppCore` (into `Fixtures/clips`, git-ignored), and skip without them. The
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
