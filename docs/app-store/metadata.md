# App Store metadata (copy and paste)

The same text serves all three platforms. With one app record (universal purchase, see
[README](README.md) decision 1), App Store Connect still asks for the description, keywords,
screenshots and so on **per platform**: paste the same text into the iOS, macOS and tvOS tabs.
The number after each field is Apple's limit; the counts were checked.

## App Information (once per app record)

| Field | Value |
| --- | --- |
| Name (30) | `Orpheum Player` (14). Plain "Orpheum" is taken; the name under the icon stays `Orpheum` (`CFBundleDisplayName` in project.yml) |
| Subtitle (30) | `Movies, TV & Music for Plex` (27) |
| Primary category | Entertainment |
| Secondary category | Music |
| Content rights | Yes, it accesses third-party content, and yes, you have the rights it needs (see [questionnaires](questionnaires.md)) |
| Age rating | see [questionnaires](questionnaires.md) |
| License Agreement | Custom: paste `Packages/AppUI/Sources/AppUI/Resources/Legal/EULA.txt` |
| Privacy Policy URL | `https://github.com/JeremyMColegrove/orpheum/blob/main/PRIVACY.md` |

"Plex" stays out of the name and keywords: Apple rejects other companies' trademarks there
(guideline 2.3.7), but "for Plex" in a subtitle is the accepted way to say what a client works with.

## Version page (per platform)

**Support URL:** `https://github.com/JeremyMColegrove/orpheum/blob/main/SUPPORT.md`
**Marketing URL (optional):** `https://github.com/JeremyMColegrove/orpheum`
**Copyright:** `2026 Jeremy Colegrove`

### Promotional text (170)

Shown above the description; you can change it any time without a new version.

```
Everything on your server, beautifully played. Your movies, shows and music in their original quality, on Apple TV, Mac and iPhone.
```

### Keywords (100, commas, no spaces)

The App Store already searches the name and subtitle, so these leave out "player", "movies", "TV",
"music" and "Plex" and spend the space on other words people search for.

```
media,video,home theater,dolby vision,hdr,4k,lossless,flac,gapless,subtitles,library,server,mkv
```

### Description (4000)

Short paragraphs, one idea each, no lists: the way Apple writes its own App Store pages.

```
Orpheum is a beautiful way to watch and listen to your Plex library on Apple TV, Mac and iPhone.

Sign in once and everything is there: your movies, shows and music, in one place. Videos play in their original quality, with Dolby Vision, HDR and lossless audio when your files have them.

Watch
Pick up where you left off, see what's next, and browse by genre, decade or collection. Skip intros and credits with a click, and your audio and subtitle choices are remembered.

Listen
Switch to Listen for your artists, albums and playlists. Albums play without gaps, and music keeps playing when you leave the app.

At home on every device
Top Shelf and the Siri Remote on Apple TV. Keyboard shortcuts and trackpad gestures on Mac. Lock Screen controls on iPhone.

Private
No ads, no tracking and no account to create. Orpheum talks only to Plex and your own servers.

Requires a Plex account and access to a Plex Media Server. Watching away from home may require a Plex Pass or Remote Watch Pass.

Orpheum is an independent app and is not affiliated with Plex, Inc.
```

Before pasting, check every claim against the build you submit. App Review rejects features the app
doesn't have (guideline 2.3.1).
