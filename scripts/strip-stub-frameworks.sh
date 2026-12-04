#!/bin/sh
# Removes MPVKit's placeholder frameworks from a Release app bundle (a post-build phase of each app
# in project.yml).
#
# Every MPVKit library is a static archive linked into the app's executable (docs/licenses.md).
# Xcode still embeds one .framework per library: a dylib with no code that nothing loads, whose
# Info.plist says MinimumOSVersion 100.0. App Store Connect rejects bundles like that
# ("ITMS-90208: does not support the minimum OS Version"), and they add 1.6 MB for nothing.
#
# Only frameworks whose bundle identifier starts with com.mpvkit. and that the executable does not
# link (otool -L) are removed; anything else is left alone. Runs after the embed phase and before
# Xcode signs the app, so the signature covers the bundle as shipped. Debug builds are untouched.
set -eu

[ "${CONFIGURATION:-}" = "Release" ] || exit 0

frameworks="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
executable="${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}"
[ -d "$frameworks" ] || exit 0

linked="$(otool -L "$executable")"

for framework in "$frameworks"/*.framework; do
    [ -d "$framework" ] || continue
    name="$(basename "$framework" .framework)"
    plist="$framework/Info.plist"
    [ -f "$plist" ] || plist="$framework/Resources/Info.plist"
    identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || true)"
    case "$identifier" in
        com.mpvkit.*) ;;
        *) continue ;;
    esac
    if printf '%s\n' "$linked" | grep -q "/$name.framework/"; then
        echo "warning: keeping $name.framework: the executable links it"
        continue
    fi
    echo "Removing MPVKit placeholder $name.framework"
    rm -rf "$framework"
done
