# App Review information

Most rejections of media-player apps come from the reviewer not being able to get in, or from
what they see once they are in. This page sets both up.

## 1. The reviewer's account and server (do this first)

The reviewer needs a Plex account that can reach a server **from Apple's network** (remote access).

1. **Make a new Plex account for Apple** at plex.tv, e.g. `mezzanine.review@<your domain>`. Not your
   own account: never give Apple access to your personal library.
2. **Make a demo library on your server** with only content you have the right to show:
   - Films: Blender's open movies (Big Buck Bunny, Sintel, Tears of Steel, Spring, Cosmos
     Laundromat; Tears of Steel and others come in 4K, some in HDR) and public-domain films from
     the Internet Archive.
   - A TV show: any public-domain series from the Internet Archive (so Up Next and episodes show).
   - Music: a couple of Creative Commons albums (Free Music Archive), FLAC if you can (lossless).
   - Add a subtitle file to one film, so the reviewer can see subtitles.
   Commercial films or music in front of a reviewer get apps rejected under guideline 5.2.3
   (piracy) even when you own the discs. Use the same library for screenshots.
3. **Share only the demo library** with the review account (Plex: Settings > Manage Library Access).
4. **Remote access:** check Settings > Remote Access on the server is green, from a phone on
   cellular, signed in as the review account, in the Mezzanine iPhone app.
5. **Plex Pass:** Plex now asks for a Plex Pass on the server owner's account (or a Remote Watch Pass
   on the viewer's) to stream video remotely. The reviewer is always remote. If the step 4 test
   fails to play video, this is the reason.
6. Keep the server on and reachable until the apps are approved, and for every later update.

## 2. Sign-in information (App Store Connect > App Review)

- **Sign-in required:** Yes
- **User name:** the review account's email
- **Password:** its password

## 3. Notes (paste, with the account filled in)

```
Mezzanine is a player for the user's own Plex Media Server (an independent client; not affiliated with Plex, Inc.). It has no account or server of its own.

HOW TO SIGN IN
1. Open Mezzanine and choose "Sign in with Plex". A short code and a QR code appear.
2. On any phone or computer, go to plex.tv/link (or scan the QR code), sign in with the demo account below, and enter the code.
3. The app continues by itself. The demo account has one server with a library of public-domain and Creative Commons films, a TV series and music.

Demo account: <email> / <password>

WHAT TO TRY
- Home: Continue Watching, Up Next and genre rows. Play any film; Tears of Steel is 4K.
- Music: switch to Listen (iPhone: the headphones tab; Apple TV: the gear tab at the far left; Mac: View > Listen) and play an album; playback continues in the background.
- Settings > About: privacy policy, terms of use, open-source licences.

NOTES ON PERMISSIONS AND BACKGROUND MODES
- Local network: used to find and stream from Plex servers on the user's home network. Denying it still allows remote servers.
- Background audio (iPhone, Apple TV): music keeps playing when the app is in the background or the screen is locked.
- Sign in with Apple is not offered because Mezzanine is a client for the user's existing Plex account (guideline 4.8 exemption). The app does not create accounts.

The app's source code is public: https://github.com/JeremyMColegrove/mezzanine
```

## 4. Contact information

Your name, a phone number Apple can call, and your email. Apple uses it only if review is stuck.

## If a rejection comes back

Reply in Resolution Center rather than resubmitting blindly; paste the rejection here and we'll
answer it together. Typical asks for apps like this one, and the answer:

- **5.2.2, third-party service:** Mezzanine uses Plex's public sign-in (plex.tv/link) and API, as
  every third-party Plex client does, only with the user's own account and servers.
- **5.2.3, piracy:** the app plays only media from the user's own server; it ships no content and
  no way to find or download media from the internet.
- **2.1, can't sign in or play:** test the review account remotely (step 1.4) and reply with a
  screen recording.
