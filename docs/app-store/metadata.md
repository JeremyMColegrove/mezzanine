# App Store metadata (copy and paste)

The same text serves all three platforms. With one app record (universal purchase, see
[README](README.md) decision 1), App Store Connect still asks for the description, keywords,
screenshots and so on **per platform**: paste the same text into the iOS, macOS and tvOS tabs.
The number after each field is Apple's limit; the counts were checked.

## App Information (once per app record)

| Field | Value |
| --- | --- |
| Name (30) | `Mezzanine` (9). If taken: `Mezzanine Player` (16) |
| Subtitle (30) | `Movies, TV & Music for Plex` (27) |
| Primary category | Entertainment |
| Secondary category | Music |
| Content rights | Yes, it accesses third-party content, and yes, you have the rights it needs (see [questionnaires](questionnaires.md)) |
| Age rating | see [questionnaires](questionnaires.md) |
| License Agreement | Custom: paste `Packages/AppUI/Sources/AppUI/Resources/Legal/EULA.txt` |
| Privacy Policy URL | `https://github.com/JeremyMColegrove/mezzanine/blob/main/PRIVACY.md` |

"Plex" stays out of the name and keywords: Apple rejects other companies' trademarks there
(guideline 2.3.7), but "for Plex" in a subtitle is the accepted way to say what a client works with.

## Version page (per platform)

**Support URL:** `https://github.com/JeremyMColegrove/mezzanine/blob/main/SUPPORT.md`
**Marketing URL (optional):** `https://github.com/JeremyMColegrove/mezzanine`
**Copyright:** `2026 Jeremy Colegrove`

### Promotional text (170)

```
Your Plex library at its best: original quality, Dolby Vision and lossless audio, in a home that feels like a streaming service. On Apple TV, Mac and iPhone.
```

### Keywords (100, commas, no spaces)

```
media player,movies,tv shows,dolby vision,hdr,4k,lossless,flac,music,home server,mkv,subtitles
```

### Description (4000)

```
Mezzanine is a native player for your Plex library, made for people who care how their movies, shows and music look and sound.

HIGHEST QUALITY
• Plays your original files by default: no conversion, no loss.
• Dolby Vision (including profile 7), HDR10 and HLG, with frame rate and dynamic range matching on Apple TV.
• Lossless audio and gapless music playback.
• PGS, VobSub, SRT and styled ASS subtitles.
• Auto quality adjusts on the fly to avoid buffering, when your server can convert files.

A HOME THAT FEELS LIKE A STREAMING SERVICE
• Continue Watching, Up Next and rows by genre, decade and collection.
• "Because you watched" picks from your own library.
• Every server you can use merged into one library, with fast offline search.

MUSIC
• A separate Listen mode for artists, albums and your Plex playlists.
• A queue, a full-screen Now Playing and playback that keeps going in the background.

NATIVE ON EVERY DEVICE
• Apple TV: Siri Remote scrubbing with thumbnails, Top Shelf and focus that feels at home.
• Mac: a real Mac app with trackpad swipe-back and keyboard control.
• iPhone: portrait and landscape, with playback on the lock screen.

THE DETAILS
• Skip intro and credits.
• Remembers your audio and subtitle choices.
• Plex Home users with PINs, and watch progress synced with every other Plex app.

PRIVATE AND OPEN
Mezzanine has no account of its own, no ads and no tracking, and collects no data. It is open source under the Apache License 2.0.

You need a Plex account and access to a Plex Media Server. Playing away from home may need a Plex Pass or Remote Watch Pass, as Plex requires.

Mezzanine is an independent app and is not affiliated with, endorsed by or sponsored by Plex, Inc. Plex is a trademark of Plex, Inc. Dolby Vision is a trademark of Dolby Laboratories.
```

Before pasting, check every claim in the description against the build you submit: the Mac's
keyboard control and the iPhone lock-screen controls in particular. App Review rejects features
the app doesn't have (guideline 2.3.1).
