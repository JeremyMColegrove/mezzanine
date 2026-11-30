# Third-party licences

## What ships

Checked 2026-11-29 against the tvOS Release build (`Streamarr.app`, arm64, 51 MB, unstripped). Every
MPVKit library is a **static** archive linked into the app's executable; `otool -L` shows only Apple
system libraries. Sizes are each library's share of the executable, matched symbol by symbol
(approximate; an App Store archive also strips the ~15 MB symbol table).

| Component | Version | Licence | Size | Used by |
| --- | --- | --- | --- | --- |
| FFmpeg libavcodec | n9.0.2 (MPVKit LGPL build) | LGPL-2.1+ | 10.9 MB | native engine, MPV |
| FFmpeg libavutil / libavformat / libswresample | n9.0.2 | LGPL-2.1+ | 1.7 / 1.2 / 0.1 MB | native engine, MPV |
| FFmpeg libswscale / libavfilter | n9.0.2 | LGPL-2.1+ | 1.2 / 0.5 MB | MPV only |
| [MPVKit](https://github.com/mpvkit/MPVKit) libmpv (`MPVKit` product) | 1.1.0-n9.0.2 | **LGPL-3.0** as MPVKit distributes it (its README: the bundles with libmpv and FFmpeg "are also licensed under the LGPL v3.0"); upstream mpv (`-Dgpl=false`) and FFmpeg are LGPL-2.1+ | 1.2 MB | MPV |
| MoltenVK (with SPIRV-Cross) | 1.4.2 | Apache-2.0 | 4.9 MB | MPV only (Vulkan output) |
| shaderc (glslang, SPIRV-Tools) | 2025.5.0 | Apache-2.0 (glslang: BSD-3 and others) | 3.8 MB | MPV only (libplacebo shader compiler) |
| libplacebo | 7.360.1 | LGPL-2.1+ | 0.7 MB | MPV only |
| gnutls | 3.8.11 | LGPL-2.1+ | 1.7 MB | MPV only (FFmpeg `https://` for URLs mpv opens) |
| nettle, hogweed | 3.8.11 build | LGPL-3.0+ or GPL-2.0+ | 0.5 MB | gnutls |
| gmp | 3.8.11 build | LGPL-3.0+ or GPL-2.0+ | 0.4 MB | gnutls |
| lcms2 | 2.17.0 | MIT | 0.2 MB | MPV only |
| libdovi | 3.3.2 | MIT | 0.3 MB | MPV only (see below) |
| uchardet | 0.0.8 | MPL-1.1 / GPL-2.0+ / LGPL-2.1+ | 0.2 MB | MPV only (subtitle charset) |
| libbluray | 1.4.0 | LGPL-2.1+ | 0.2 MB | MPV only |
| libass | 0.17.5 | ISC | 0.2 MB | native engine (styled ASS), MPV |
| FreeType | libass-build 0.17.5 | FTL (chosen over GPL-2.0) | 0.5 MB | libass |
| HarfBuzz | libass-build 0.17.5 | MIT ("Old MIT") | 0.9 MB | libass |
| FriBidi | libass-build 0.17.5 | LGPL-2.1+ | 0.1 MB | libass |
| libunibreak | libass-build 0.17.5 | zlib | 0.1 MB | libass |
| dav1d | 1.5.3 | BSD-2-Clause | 0.6 MB | FFmpeg (AV1 software decoding) |
| uavs3d | 1.2.1 | BSD-style (confirm) | 0.4 MB | FFmpeg (AVS3, a Chinese broadcast codec; nothing of ours needs it) |
| LuaJIT | 2.1.0 | MIT | macOS only | mpv scripting (unused) |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.0 | MIT | | LibraryStore |
| [dolby_vision / libdovi](https://github.com/quietvoid/dovi_tool) **Swift port** | 3.4.0 (port) | MIT | | `PlaybackKit/Native/DolbyVision`: our port of its RPU parsing, writing and profile 7 → 8.1 conversion. Needs its notice: "Copyright (c) 2026 quietvoid" + the MIT permission notice |

**Not in the binary:** OpenSSL (`Libssl`, `Libcrypto`: downloaded with MPVKit, 0 symbols linked; FFmpeg
uses gnutls) and `Libsmbclient` (GPL, `MPVKit-GPL` only).

**Empty stubs:** the app's `Frameworks/` folder holds 27 MPVKit `.framework` bundles (1.6 MB) whose
binaries are placeholder dylibs with no code. Xcode adds them when it embeds static xcframeworks;
nothing loads them.

## libdovi and Apple's frameworks

Apple ships no libdovi, and AVFoundation/VideoToolbox have no public API to parse or convert Dolby
Vision RPUs, so there's no system copy to use instead. Apple's frameworks *decode and output* Dolby
Vision by themselves (profiles 5 and 8 through AVPlayer and the native engine's VideoToolbox path),
and we already rely on that. Our only RPU work (profile 7 → 8.1) is the Swift port above, so the app's
own code never calls libdovi.

The libdovi binary in the app comes from MPVKit. Only libplacebo calls it
(`pl_hdr_metadata_from_dovi_rpu`: brightness metadata for tone mapping). mpv's Dolby Vision reshaping
uses FFmpeg's own RPU parser (`ff_dovi_rpu_parse`). `LibdoviReferenceTests` links libdovi as the
byte-for-byte reference for the port (tests only). libdovi is MIT, so it needs a notice but has no
other licensing cost.

## LGPL obligations (FFmpeg, libmpv, libplacebo, FriBidi, libbluray, gnutls, nettle, gmp)

**Plan (owner, 2026-11-29): the app is open source,** buildable by anyone, possibly sold on the App Store.
Publishing the app's complete source and build meets the LGPL's relinking requirement (LGPL-2.1 §6,
LGPL-3 §4): anyone can rebuild the app against a modified library and install it on their own device
(Xcode, including a free Personal Team). **So static linking stays; no dynamic frameworks or object-file
archive are needed.** For every public release we must:

1. **Licence our own code** with a `LICENSE` file at the repository root (none yet). A permissive licence (MIT, Apache-2.0) or MPL-2.0 has no conflict with the App Store. Under the GPL, contributors' code couldn't go to the App Store without their permission, so that would need a contributor agreement.
2. **Tag each App Store release in the repository,** so the exact source of every shipped build stays available.
3. **Give the source of each LGPL library:** MPVKit tag `1.1.0-n9.0.2` (its build scripts and patches) and each `*-build` release tag in the table. Mirror the source archives ourselves, since upstream release pages can disappear. LGPL-2.1 §6(c) asks for at least three years.
4. **Credit every library above** and include its licence text in the app (an Acknowledgements screen; none exists yet), with the source links and a link to our repository.
5. **Add a custom EULA in App Store Connect:** Apple's required minimum terms, plus a statement that the open-source components are under their own licences and nothing in the EULA restricts those rights (modification, and reverse engineering to debug modifications). Apple's standard EULA already exempts open-source components, but saying so ourselves is clearer. Worth a short review by an open-source licensing lawyer.
6. **LGPL-3 (MPVKit's bundles, nettle, gmp):** the "Installation Information" rule is met in practice by the published source and Xcode project. Rebuilding libmpv and FFmpeg ourselves to ship them as LGPL-2.1 is optional.
7. **Never use the `MPVKit-GPL` product:** it brings in GPL-only components (Samba), which would put the whole app under the GPL. **Checked in M3:** our linked binary contains no Samba symbols.
8. **Before making the repository public, audit its whole git history** for tokens, server addresses and personal fixtures. Every past commit becomes public.

## Tools (not shipped)

FFmpeg (used by `scripts/make-fixtures.sh`) and XcodeGen run on the developer's machine only.
