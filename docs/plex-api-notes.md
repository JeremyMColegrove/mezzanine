# Plex API notes

Verified behaviour of the Plex endpoints we use, and every difference from Section 6 of the brief.
Fixtures live in `Fixtures/plex/`. To re-record: sign in with the Debug Mac app once, then run
`RECORD=1 swift test --package-path Packages/PlexKit --filter PlexIntegrationTests`.

## plex.tv account endpoints

Verified 2026-11-26 against plex.tv.

### `POST https://plex.tv/api/v2/pins`: create a sign-in PIN
- **Difference from the brief:** the brief says `?strong=true`. That returns a **25-character** code (`pin-created-strong.json`) meant for the app.plex.tv web sign-in, which plex.tv/link does not accept. For link-code sign-in we send **`strong=false`**, which returns a 4-character code such as `V8XB` (`pin-created.json`).
- HTTP **201**. Fields we use: `id` (int), `code`, `expiresAt` (ISO 8601, e.g. `2026-11-27T04:17:56Z`), `authToken` (`null` until linked).
- Other fields present: `product`, `trusted`, `qr` (a QR image URL for the code; could be used on tvOS), `clientIdentifier`, `expiresIn` (seconds: **900** for short codes, 1800 for strong), `createdAt`, `newRegistration`.
- **Privacy:** the response includes a `location` object with city, postal code and coordinates. Fixtures must remove it.

### `GET https://plex.tv/api/v2/pins/{id}`: poll a PIN
- HTTP 200, same shape as create; `authToken` becomes a string once the user links the code (`pin-pending.json`).
- **A PIN can only be polled with the same `X-Plex-Client-Identifier` that created it.** A different identifier gets 404. So the client identifier must be generated once and stored, as the brief says.
- Expired or unknown PIN: HTTP **404**, body `{"errors":[{"code":1020,"message":"Code not found or expired","status":404}]}` (`pin-not-found.json`).

### `GET https://plex.tv/api/v2/user`: the signed-in account
- Invalid token: HTTP **401**, body `{"errors":[{"code":1001,"message":"User could not be authenticated","status":401}]}` (`user-unauthorized.json`).
- Verified 2026-11-26 (`user.json`). `PlexUser` decodes `id` (int), `uuid`, `username`, `title`, `thumb`; all present as expected. `title` equals `friendlyName`.
- Also present and possibly useful later: `roles` (contains `"plexpass"`), `subscription.active`/`plan`, `home`/`homeAdmin`/`homeSize`/`maxHomeSize` (Plex Home, M5), `profile.defaultAudioLanguage`/`defaultSubtitleLanguage`/`autoSelectSubtitle` (default track choices, M5), `protected`, `twoFactorEnabled`.
- **Privacy:** the response contains `services` (third-party endpoints with per-account tokens and one plaintext `secret`), `email` and billing identifiers. The scrubber drops `services` and redacts `secret`, `email` and `paymentNotificationId`.

### Error bodies
plex.tv errors use `{"errors":[{"code", "message", "status"}]}`. PlexKit maps by HTTP status (401 → `unauthorized`, 404 → `notFound`, other → `http(status:)`); the body's `code` isn't needed yet.

### `GET https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1`: servers and connections
Verified 2026-11-26 (`resources.json`, one owned server, Plex Media Server 1.43.6 in Docker).
- A JSON **array** of devices. Server entries have `provides: "server"` (a comma-separated string, not an array), `owned` (bool), `accessToken` (per-server token), `clientIdentifier` (the server's machine identifier), `name`, `productVersion`, `presence`, `httpsRequired`, `publicAddressMatches`, `relay`, `dnsRebindingProtection`, `natLoopbackSupported`, `ownerId` (null when owned), `sourceTitle` (null when owned).
- `connections[]`: `protocol`, `address`, `port`, `uri`, `local` (bool), `relay` (bool), `IPv6` (bool). Matches the brief.
- **Remote connections can be a custom domain** (e.g. a reverse proxy on port 443), not only `*.plex.direct`. Follow `uri` exactly as returned (brief §6). The scrubber replaces such hostnames with `host-N.example.com`.
- Local connection seen as `https://<dashed-ip>.<hash>.plex.direct:32400` with `local: true`.
- No relay connection was returned for this server, even with `includeRelay=1`.

## Server endpoints

Verified 2026-11-26 against the owner's Plex Media Server 1.43.6 (Docker), through its remote connection.
Fixtures in `Fixtures/plex/server/`. Re-record with
`RECORD=1 swift test --package-path Packages/PlexKit --filter PlexServerIntegrationTests`.

### Connections and `/identity`
- `GET {connection}/identity` works **without a token**: `{"MediaContainer":{"machineIdentifier","version","claimed","apiVersion","size"}}` (`identity.json`). `ServerConnector` uses it to probe, and requires `machineIdentifier` to match the server's `clientIdentifier` from resources.
- **The advertised local connection was unreachable** from a Mac on the same network. The server runs in Docker and advertises its container-network address (192.168.112.x), while the LAN is 192.168.8.x. Fix on the server: add the host's LAN URL under Settings → Network → Custom server access URLs, or use host networking. The remote custom-domain connection answered in ~30 ms. So local connections are probed like any other, with a 3 s timeout, and never assumed to work. Cost: when local is dead, connecting waits for that timeout. M4 should remember the last working connection per server and try it first.

### `GET /library/sections`: libraries
`MediaContainer.Directory[]`: `key` (**string**, e.g. "2"), `type` (`movie`, `show`, `artist`, …), `title`, `updatedAt` (Unix seconds), `uuid`, `Location[]{id, path}` (`sections.json`).

### `GET /library/sections/{key}/all`: items
- `type` = 1 movie, 2 show, 4 episode, 8 artist (others per the brief, not yet exercised).
- **Paging:** `X-Plex-Container-Start` / `X-Plex-Container-Size` work as **query parameters or headers**. The response has `size`, `totalSize`, `offset`. We always send both Start and Size.
- **Incremental filter:** `updatedAt>=<unix seconds>` (URL-encoded `updatedAt%3E=`) is **inclusive**; `updatedAt>>=` is strictly greater; `updatedAt>` alone is **HTTP 400**. **Unknown filter fields are silently ignored** (`bogusField>>=1` returns everything), so the exact name is pinned by a unit test, and an integration test checks that a future timestamp returns nothing.
- Listing items include `Media[]` → `Part[]` (with `key`, `file`, `size`, `container`) and tag arrays `Genre`, `Country`, `Collection`, `Director`, `Writer`, `Role` (top few only), but **no `Stream[]`** and no `Guid[]`; those need the detail call.
- Movies also carry `Image[]`, `UltraBlurColors{topLeft,…}` (hex colours, useful for M7 backdrops), `chapterSource`, `primaryExtraKey` (trailer).

### `GET /library/metadata/{ratingKey}?includeMarkers=1&includeChapters=1`: detail
- Parameter names confirmed. Adds `Marker[]`, `Chapter[]`, full `Role[]` (86 for one movie, with `role` = character name and absolute `thumb` URLs on metadata-static.plex.tv), `Guid[]{id}` (`imdb://…`, `tmdb://…`, `tvdb://…`), `Rating[]`, `Producer[]`, `CommonSenseMedia`.
- `Marker`: `type`, `startTimeOffset`, `endTimeOffset` (ms), `id`, `Attributes`; credits also have `final` (bool). **Intro markers verified:** 58 of 60 sampled episodes have one (`detail-episode-intro.json`), and all have credits. `commercial` is mapped but unverified.
- `Chapter`: `id`, `index`, `startTimeOffset`, `endTimeOffset`, `thumb`, `filter`. **No file on the server has named chapters.** At the owner's request, `Chapter.title` is mapped from Plex's `tag` (community-documented); it is unverified until a file with named chapters is added.
- `Stream`: `id`, `streamType` (1 video, 2 audio, 3 subtitle), `codec`, `index`, `language`, `languageCode` (ISO 639-2), `languageTag` (BCP 47), `displayTitle`, `extendedDisplayTitle`, `default`, `selected`, plus video `bitDepth`, `colorPrimaries`, `colorTrc`, `profile` and audio `channels`, `audioChannelLayout`.
- **Sidecar subtitles** appear as subtitle streams with `key` (`/library/streams/{id}`), `format` (e.g. `srt`), **no `index`**, and "External" in `extendedDisplayTitle`. Downloading `key` with the token returns the file (served as `text/html` even for SRT).
- **HDR and Dolby Vision (verified on 21 DV files and 3 HDR10 files):** video streams carry `DOVIPresent`, `DOVIProfile` (5, 7 and 8 seen), `DOVILevel`, `DOVIBLCompatID` (0 for P5, 1 for P8.1, 6 for P7), `DOVIBLPresent`, `DOVIELPresent` (true for P7 with an enhancement layer), `DOVIRPUPresent`, `DOVIVersion`; `HDR10PlusPresent: true` on HDR10+ files; `colorTrc` `smpte2084` for HDR10 (absent on DV P5); plus `codecID`, `colorSpace`, `colorRange`, `frameRate`, `width`/`height`, `chromaSubsampling`, `level`. Fixtures: `detail-dv-p8-hdr10plus-mp4.json`, `detail-dv-p5-mkv.json`, `detail-dv-p7-truehd-atmos.json`, `detail-hdr10.json`.
- **`codecID` is the sample-entry tag:** an HDR10+/DV P8 **MP4** on the server is tagged **`hev1`**, not `hvc1`. Under the brief's rule that file goes to MPV, not AVPlayer.
- **Atmos** is reported only in text: the audio stream's `profile` (and `Media.audioProfile`) reads `dolby digital plus + dolby atmos` or `dolby truehd + dolby atmos`. There's no boolean field.
- Audio streams also have `samplingRate`, `bitrate`, loudness data (`loudness`, `lra`, `peak`, `gainOffset`), and sometimes **`title`** (e.g. "Surround 7.1"): verified.
- `Media.optimizedForStreaming` is an int (`0`) but `Part.optimizedForStreaming` is a bool (`false`). Not modelled; keep it that way or decode leniently.
- **Not seen yet; mapped as optional:** `forced` on subtitle streams.

### `GET /library/metadata/{ratingKey}/children`
Show → seasons (`type: season`, `index`, `parentRatingKey`); season → episodes (`index`, `parentIndex`, `grandparentRatingKey`, `grandparentTitle`). Verified.

### Images: `GET /photo/:/transcode?width=&height=&minSize=1&upscale=1&url={path}`
Returns `image/jpeg`. The token goes in the query (`X-Plex-Token`) so image loaders can use the URL directly. Cast photos are absolute URLs on plex.tv and are used unchanged, **without** our token.

### Direct play: `{part.key}?X-Plex-Token=…`
Byte ranges work (HTTP 206) with the token in either the header or the query; players get the query form.

### Auth
Server requests without a token get **401**.

### Progress: `/:/timeline`, `/:/scrobble`, `/:/unscrobble`
**Verified 2026-11-26** on one movie (with the owner's approval), using the parameters from the brief: `timeline` with `state=playing` then `stopped` and `time` in ms sets `viewOffset` (read back within 2 s); `scrobble` marks watched; `unscrobble` clears it. Side effects: **unscrobble resets `viewCount` to 0** (a later scrobble gives 1, not the old count), and each scrobble adds a play-history entry. Re-run with
`PLEX_TEST_MUTATIONS=1 PLEX_TEST_ITEM=<ratingKey> swift test --package-path Packages/PlexKit --filter PlexProgressIntegrationTests`.

## Not yet verified

- **Remote-streaming refusal (`remoteStreamingNotAllowed`)**: not reproducible here, because the owner has a lifetime Plex Pass. **Assumed:** HTTP 403 on a non-local connection, detected by a one-byte pre-flight request (`checkDirectPlay`) before playback. Revisit when someone hits it.
- Transcode decision and start (M5), `/api/v2/home/users` (M5), music item types 9/10, hubs/on deck (M7).
