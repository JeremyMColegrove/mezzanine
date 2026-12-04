# Screenshots

Take them from the **demo library** ([review notes](review-notes.md) step 1.2), never your own:
posters and stills of commercial films in screenshots get apps rejected (guideline 5.2.1,
intellectual property). Blender's open movies and public-domain art look good and are safe.
Screenshots must show the real app: no device frames are needed, and any caption must be true.

## Sizes App Store Connect accepts (one set per platform, 1 to 10 images)

| Platform | Size to capture (pixels) | How |
| --- | --- | --- |
| iPhone | 1320 × 2868 portrait or 2868 × 1320 landscape (6.9") | Side button + volume up on an iPhone 16/17 Pro Max, or the iPhone 17 Pro Max simulator (⌘S) |
| Apple TV | 3840 × 2160 or 1920 × 1080 | Xcode > Window > Devices and Simulators > your Apple TV > Take Screenshot, or the Apple TV 4K simulator (⌘S) |
| Mac | 2880 × 1800, 2560 × 1600, 1440 × 900 or 1280 × 800 (16:10) | ⌘⇧5 on the window, then fit to 2880 × 1800 (below) |

Only the 6.9" iPhone set is required; App Store Connect scales it for smaller iPhones. The iPhone
app is iPhone-only, so no iPad screenshots are needed.

Mac window shots are rarely exactly 16:10. To fit one onto a 2880 × 1800 canvas:

```sh
sips --resampleHeightWidthMax 1800 shot.png --out tmp.png && \
sips --padToHeightWidth 1800 2880 --padColor 000000 tmp.png --out mac-01.png
```

## Shot list (same order on every platform)

1. **Home**: hero and Continue Watching, with Tears of Steel or Sintel in the hero.
2. **A film's page**: details, Dolby Vision/HDR/4K badges, Play.
3. **Playback**: a frame with the controls and scrubbing thumbnail showing.
4. **A TV show**: seasons and episodes, Up Next.
5. **Listen / Now Playing**: full-screen Now Playing with album art.
6. **Search**.
7. (Apple TV) **Top Shelf**: the Apple TV home screen with Mezzanine's Top Shelf.

Captions are optional; if you add them, keep them to a few words ("Dolby Vision, as it was made").

## App preview videos

Optional. Skip them for 1.0.
