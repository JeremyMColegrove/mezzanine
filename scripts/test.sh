#!/usr/bin/env bash
# Builds every package and app for macOS and tvOS (and iOS for the packages), runs all tests on
# macOS, and exits non-zero if anything fails. Run scripts/make-fixtures.sh first.
#
#   SKIP_IOS=1     skip the iOS Simulator package builds
#   SKIP_APPS=1    skip generating and building the app targets
#   ONLY=PlexKit   restrict package steps to one package
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LOGS="$ROOT/.build/test-logs"
DERIVED="$ROOT/.build/DerivedData"
mkdir -p "$LOGS"

PACKAGES=(MediaCore PlexKit DesignSystem LibraryStore PlaybackPlanner PlaybackKit AppCore AppUI)
[[ -n "${ONLY:-}" ]] && PACKAGES=("$ONLY")

FAILED=()
PASSED=0

# step NAME CMD... : runs CMD with output in a log; prints the log tail on failure.
step() {
  local name="$1"; shift
  local log="$LOGS/$(echo "$name" | tr ' /' '__').log"
  printf '%-52s' "$name"
  local start=$SECONDS
  if "$@" >"$log" 2>&1; then
    echo "ok    ($((SECONDS - start))s)"
    PASSED=$((PASSED + 1))
  else
    echo "FAIL  ($((SECONDS - start))s)  log: ${log#$ROOT/}"
    grep -E 'error:|✘|failed|FAIL' "$log" | grep -v '^\s*$' | head -25 | sed 's/^/    /'
    FAILED+=("$name")
  fi
}

xcbuild() {  # xcbuild DIR SCHEME DESTINATION ACTION
  (cd "$1" && xcodebuild "$4" -scheme "$2" -destination "$3" \
     -derivedDataPath "$DERIVED/$(echo "$3" | tr -c 'A-Za-z0-9' '_')" \
     -skipPackagePluginValidation -quiet CODE_SIGNING_ALLOWED=NO)
}

if ! ls "$ROOT"/Fixtures/media/*.mkv >/dev/null 2>&1; then
  echo "error: Fixtures/media is empty. Run scripts/make-fixtures.sh first." >&2
  exit 1
fi

echo "== Boundaries"
step "lint module boundaries" "$ROOT/scripts/lint-boundaries.sh"

echo "== Packages"
for pkg in "${PACKAGES[@]}"; do
  dir="$ROOT/Packages/$pkg"
  step "$pkg: test (macOS)"               bash -c "cd '$dir' && swift test --parallel"
  step "$pkg: build (tvOS Simulator)"     xcbuild "$dir" "$pkg" "generic/platform=tvOS Simulator" build-for-testing
  [[ -z "${SKIP_IOS:-}" ]] && \
  step "$pkg: build (iOS Simulator)"      xcbuild "$dir" "$pkg" "generic/platform=iOS Simulator" build-for-testing
done

if [[ -z "${SKIP_APPS:-}" && -z "${ONLY:-}" ]]; then
  echo "== Apps"
  step "xcodegen generate"                bash -c "cd '$ROOT' && xcodegen generate --quiet"
  for spec in "MacApp|generic/platform=macOS" "TVApp|generic/platform=tvOS Simulator" "iOSApp|generic/platform=iOS Simulator"; do
    scheme="${spec%%|*}"; dest="${spec#*|}"
    step "$scheme: build ($dest)" bash -c "cd '$ROOT' && xcodebuild build -project Mezzanine.xcodeproj \
      -scheme '$scheme' -destination '$dest' -derivedDataPath '$DERIVED/apps' -quiet CODE_SIGNING_ALLOWED=NO"
  done
fi

echo
if ((${#FAILED[@]})); then
  echo "FAILED ${#FAILED[@]} step(s), passed $PASSED:"
  printf '  - %s\n' "${FAILED[@]}"
  exit 1
fi
echo "All $PASSED steps passed."
