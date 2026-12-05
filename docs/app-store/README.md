# Submitting Orpheum to the App Store

The walkthrough, in order. Each step links to the page with the details or the text to paste.

| Page | What's in it |
| --- | --- |
| [metadata.md](metadata.md) | Name, subtitle, description, keywords, URLs, categories, ready to paste |
| [review-notes.md](review-notes.md) | The reviewer's demo account and server, and the notes for App Review |
| [questionnaires.md](questionnaires.md) | App Privacy, age rating, export compliance, content rights, DSA, pricing |
| [screenshots.md](screenshots.md) | Sizes per platform and the shot list |

## Already done in the code (2026-12-02)

- **Privacy manifest in all three apps.** `Apps/Shared/PrivacyInfo.xcprivacy` (it was in the Mac app
  only). It now also declares the file-timestamp and disk-space APIs that FFmpeg, mpv and SQLite
  call (found in the Release binaries' symbols). Without that, uploads fail with ITMS-91053.
- **MPVKit's 27 placeholder frameworks are removed from Release builds**
  (`scripts/strip-stub-frameworks.sh`, a build phase of each app). They contain no code, the app
  doesn't link them, and their `MinimumOSVersion 100.0` fails upload validation (ITMS-90208).
- **Export compliance** key on the Apple TV and iPhone apps too (it was on the Mac only).
- **Privacy policy:** `PRIVACY.md` (the URL for App Store Connect) and Settings > About > Privacy
  Policy in the app, kept identical by `AcknowledgementTests`. Apple requires both (guideline 5.1.1).
- **Support page:** `SUPPORT.md`.
- Already in place before: the custom EULA, the acknowledgements and the LGPL source releases
  ([licenses.md](../licenses.md)); App Sandbox and Hardened Runtime on the Mac; icons at every size;
  the local-network usage text; background audio.

## Step 0: decisions (made 2026-12-02)

1. **One App Store app for all three platforms** (universal purchase): one name, page and set of
   ratings. All three apps share the bundle ID `app.orpheum`; the Top Shelf is
   `app.orpheum.topshelf`. Never change it after launch. Side effect on your own devices: the
   apps install as new apps, so sign in once more and the library cache rebuilds.
2. **Free.** No Paid Apps agreement needed; declare *not a trader* under the EU DSA.
3. **Version 1.0.0 (1)** in every target.

## Step 1: Apple Developer account (developer.apple.com and App Store Connect)

- [ ] Membership active, and the Apple Developer Program License Agreement accepted.
- [ ] Business: Free Apps agreement active (nothing more for a free app).
- [ ] Business: Digital Services Act trader status ([questionnaires](questionnaires.md#digital-services-act-eu)).
- [ ] The app group `group.<bundle prefix>` exists (Xcode's automatic signing creates it with the
      first Apple TV archive).

## Step 2: the reviewer's demo server

- [ ] Demo account, demo library of public-domain/Creative Commons media, shared only that library,
      remote access tested from cellular. Details: [review-notes.md](review-notes.md#1-the-reviewers-account-and-server-do-this-first).

Start this early: everything below depends on the reviewer getting in.

## Step 3: final code changes

- [x] Decisions 1 and 3 applied in `project.yml` (shared bundle ID, 1.0.0 build 1 everywhere).
- [ ] Commit and push to `main`. The release workflow then tags `v1.0.0+1` and publishes the LGPL sources the EULA
      promises. Check the GitHub release exists before the app goes live.
- [ ] `xcodegen generate`.

## Step 4: create the app in App Store Connect

Apps > + > New App:
- Platforms: iOS, macOS, tvOS (all three, with one record)
- Name: `Orpheum Player` (creating the record reserves it). "Mezzanine" and "Orpheum" were both taken; the app is still called Orpheum on devices
- Primary language: English (U.S.)
- Bundle ID: `app.orpheum` (register it first if it isn't listed: developer.apple.com > Identifiers > +, or let Xcode create it with the first archive)
- SKU: `orpheum`
- User access: Full Access

## Step 5: archive and upload (in Xcode, each of MacApp, TVApp, iOSApp)

1. Scheme → destination **Any … Device (arm64)** / **Any Mac** → Product > Archive.
2. In the Organizer, right-click the archive > Show in Finder > Show Package Contents >
   Products/Applications/Orpheum.app (> Contents on the Mac): **there should be no `Frameworks`
   folder full of `Lib*.framework`** (the Mac and Apple TV may keep only what's real). If the MPVKit
   frameworks are still there, tell me: the strip phase ran before Xcode embedded them and needs
   to move.
3. **Validate App**, then **Distribute App > App Store Connect > Upload**, automatic signing.
4. Any ITMS-… error or warning email from Apple: paste it here.

## Step 6: TestFlight (strongly recommended)

Install each platform's build from TestFlight and, on cellular or away from home, sign in with the
**review account**: browse, play a 4K film, play music with the screen locked. This is exactly what
the reviewer will do, on a Release build like theirs.

## Step 7: the store page (per platform tab)

- [ ] App Information: subtitle, categories, content rights, EULA, privacy URL ([metadata](metadata.md)).
- [ ] App Privacy: Data Not Collected ([questionnaires](questionnaires.md)).
- [ ] Age rating questionnaire ([questionnaires](questionnaires.md#age-rating)).
- [ ] Pricing and availability: Free, all countries; turn off "available on Apple silicon Macs" for the iPhone app.
- [ ] Per platform: screenshots ([screenshots.md](screenshots.md)), promotional text, description,
      keywords, support URL, copyright, the build.
- [ ] App Review Information: sign-in, notes, contact ([review-notes.md](review-notes.md)).
- [ ] Version release: **Manually release this version**, so all three go live together.

## Step 8: submit

Add for Review with all three platforms in the same submission. Review usually takes one to three
days. If anything comes back, paste it here before replying.
