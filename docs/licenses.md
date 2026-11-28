# Third-party licences

| Component | Version | Licence | How we use it |
| --- | --- | --- | --- |
| [MPVKit](https://github.com/mpvkit/MPVKit) (`MPVKit` product) | 1.1.0-n9.0.2 | LGPL-2.1+ (libmpv LGPL build, FFmpeg LGPL build) plus bundled libraries: libass (ISC), FreeType (FTL), HarfBuzz (MIT), FriBidi (LGPL-2.1), libplacebo (LGPL-2.1), MoltenVK (Apache-2.0), dav1d (BSD-2), OpenSSL (Apache-2.0), GnuTLS/nettle (LGPL), gmp (LGPL-3), libbluray (LGPL-2.1), uchardet (MPL-1.1), lcms2 (MIT), libdovi (MIT), and others | Linked into PlaybackKit as prebuilt binary xcframeworks |
| [dolby_vision / libdovi](https://github.com/quietvoid/dovi_tool) (ported, not linked by us) | 3.4.0 (port), 3.3.2 (MPVKit's copy, tests only) | MIT | `PlaybackKit/Native/DolbyVision` is a Swift port of its RPU parsing, writing and profile 8.1 conversion. MIT requires its notice in the app's acknowledgements: "Copyright (c) 2026 quietvoid" + the MIT permission notice |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | 7.12.0 | MIT | Local library cache (LibraryStore) |

## LGPL obligations (MPVKit / libmpv / FFmpeg)

We ship LGPL libraries inside a closed app bundle. Before any public release we must:

1. Credit the libraries and include their licence texts in the app (an Acknowledgements screen).
2. Say where to get the exact source we used (MPVKit tag `1.1.0-n9.0.2`, its build scripts and patches).
3. Let users replace the LGPL libraries with their own builds. The usual way to meet this is **dynamic linking**. **Checked in M3: every MPVKit 1.1.0 xcframework is a static library** (`ar` archives: libmpv, the FFmpeg libraries, libass, libplacebo, MoltenVK and the rest). Before a public release we must either build them as dynamic frameworks, or provide our object files for relinking. On tvOS, App Store distribution makes relinking impractical; get legal advice before shipping there.
4. Never use the `MPVKit-GPL` product. **Checked in M3:** `Libsmbclient` is downloaded with the package's artifacts but belongs only to the `_FFmpeg-GPL` target; our linked binary contains no Samba symbols. It brings in GPL-only components (Samba), which would put the whole app under the GPL.

Licence details still to be confirmed against each library's source before release.

## Tools (not shipped)

FFmpeg (used by `scripts/make-fixtures.sh`) and XcodeGen run on the developer's machine only.
