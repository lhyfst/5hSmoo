#!/bin/bash
# Assemble a local, ad-hoc signed bundle. Not a public release: no Developer ID signing, no notarization.
#
#   scripts/build_app.sh            release configuration → out/5hSmoo.app
#   scripts/build_app.sh debug      development bundle    → out/dev/5hSmoo-Dev.app
#
# The public CLI is smoo. Keep the app bundle identifier, app executable and data directory unchanged
# so upgrades keep plans, statistics and deduplication records.
#
# Development bundles are isolated from the daily app (review 12-26 v2): their own bundle id
# (…-dev), their own data directory (~/Library/Application Support/QuotaWindowScheduler-Dev), so a test build
# never reads the daily configuration, never shares its login item and never sends with its consent.
#
# The bundle is assembled in a staging directory and swapped in with `mv`, so a copy that is currently running
# is never overwritten in place. Nothing is deleted: a previous bundle is kept under <out>/.previous/ (or
# $QWS_TRASH_DIR). Restart the app afterwards to pick up the new build.
#
# Environment:
#   QWS_APP_OUT              output path of the .app (default per configuration, see above)
#   QWS_SWIFTPM_SCRATCH_PATH optional SwiftPM scratch path (default: SwiftPM's normal build directory)
#   QWS_SWIFTPM_NO_SANDBOX=1 pass --disable-sandbox to SwiftPM (needed only inside another sandbox)
#   QWS_TRASH_DIR            where to keep the previous bundle
#   SMOO_GITHUB_REPOSITORY   optional explicit owner/5hSmoo for source/issue/release links
set -euo pipefail
cd -P "$(dirname "$0")/.."

valid_repository() {
  local LC_ALL=C owner="${1%/*}"
  [[ "$1" == "$owner/5hSmoo" && ${#owner} -le 39 && "$owner" =~ ^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$ ]]
}

REPOSITORY=''
if [[ ${SMOO_GITHUB_REPOSITORY+x} ]]; then
  if ! valid_repository "$SMOO_GITHUB_REPOSITORY"; then
    echo 'Invalid SMOO_GITHUB_REPOSITORY: expected owner/5hSmoo.' >&2; exit 1
  fi
  REPOSITORY="$SMOO_GITHUB_REPOSITORY"
elif [[ ${GITHUB_ACTIONS:-} == true ]]; then
  # No link for a renamed repo, a known fork/PR from a fork, or unreadable event data.
  EVENT="${GITHUB_EVENT_PATH:-}"
  if valid_repository "${GITHUB_REPOSITORY:-}" && [[ -f "$EVENT" ]] &&
     [[ "$(plutil -extract repository.fork raw -expect bool -o - "$EVENT" 2>/dev/null)" == false ]] &&
     { [[ ${GITHUB_EVENT_NAME:-} != pull_request* ]] ||
       [[ "$(plutil -extract pull_request.head.repo.fork raw -expect bool -o - "$EVENT" 2>/dev/null)" == false ]]; }; then
    REPOSITORY="$GITHUB_REPOSITORY"
  fi
elif [[ "$(git rev-parse --show-toplevel 2>/dev/null || :)" == "$PWD" ]]; then
  # Read the checkout's literal origin only (no network, URL rewrites, or enclosing repositories).
  ORIGIN="$(git config --local --get-all remote.origin.url 2>/dev/null || :)"
  case "$ORIGIN" in
    https://github.com/*) slug="${ORIGIN#https://github.com/}" ;;
    ssh://git@github.com/*) slug="${ORIGIN#ssh://git@github.com/}" ;;
    git@github.com:*) slug="${ORIGIN#git@github.com:}" ;;
    *) slug='' ;;
  esac
  slug="${slug%/}"; slug="${slug%.git}"
  if valid_repository "$slug"; then REPOSITORY="$slug"; fi
fi

CONFIG="${1:-release}"
SWIFT_FLAGS=(-c "$CONFIG")
if [[ -n "${QWS_SWIFTPM_SCRATCH_PATH:-}" ]]; then SWIFT_FLAGS+=(--scratch-path "$QWS_SWIFTPM_SCRATCH_PATH"); fi
if [[ "${QWS_SWIFTPM_NO_SANDBOX:-0}" == "1" ]]; then SWIFT_FLAGS+=(--disable-sandbox); fi

if [[ "$CONFIG" == "debug" ]]; then
  BUNDLE_ID="local.dev.quota-window-scheduler-dev"
  DATA_DIR_NAME="QuotaWindowScheduler-Dev"
  DISPLAY_NAME="5hSmoo-Dev"
  DEFAULT_OUT="out/dev/5hSmoo-Dev.app"
else
  BUNDLE_ID="local.dev.quota-window-scheduler"
  DATA_DIR_NAME="QuotaWindowScheduler"
  DISPLAY_NAME="5hSmoo"
  DEFAULT_OUT="out/5hSmoo.app"
fi

swift build "${SWIFT_FLAGS[@]}" --product QWSApp
swift build "${SWIFT_FLAGS[@]}" --product smoo
BIN="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"

APP="${QWS_APP_OUT:-$DEFAULT_OUT}"
OUTDIR="$(dirname "$APP")"
STAMP="$(date +%Y%m%d-%H%M%S)"
STAGE="$OUTDIR/.staging/$(basename "$APP")"
KEEP="${QWS_TRASH_DIR:-$OUTDIR/.previous}"
if [[ -e "$STAGE" ]]; then mkdir -p "$KEEP"; mv "$STAGE" "$KEEP/staging-$STAMP.app"; fi
mkdir -p "$OUTDIR" "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources/bin"
cp "$BIN/QWSApp" "$STAGE/Contents/MacOS/QuotaWindowScheduler"
cp "$BIN/smoo" "$STAGE/Contents/Resources/bin/smoo"
cp Resources/Brand/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
cp LICENSE "$STAGE/Contents/Resources/LICENSE"

# One version source: Sources/QWSCore/Version.swift (three-number marketing version + pre-release label).
MARKETING="$(sed -n 's/.*static let marketing = "\(.*\)".*/\1/p' Sources/QWSCore/Version.swift)"
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>${DISPLAY_NAME}</string>
  <key>CFBundleDisplayName</key><string>${DISPLAY_NAME}</string>
  <key>CFBundleExecutable</key><string>QuotaWindowScheduler</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${MARKETING}</string>
  <key>CFBundleVersion</key><string>${STAMP//-/}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>QWSDataDirectoryName</key><string>${DATA_DIR_NAME}</string>
</dict>
</plist>
PLIST
if [[ -n "$REPOSITORY" ]]; then
  plutil -insert SmooGitHubRepository -string "$REPOSITORY" "$STAGE/Contents/Info.plist"
fi

codesign --force --sign - --timestamp=none "$STAGE/Contents/Resources/bin/smoo"
codesign --force --sign - --timestamp=none "$STAGE"

if [[ -e "$APP" ]]; then
  mkdir -p "$KEEP"
  mv "$APP" "$KEEP/$(basename "$APP" .app)-$STAMP.app"
  echo "previous bundle kept at $KEEP/$(basename "$APP" .app)-$STAMP.app"
fi
mv "$STAGE" "$APP"
echo "built $APP ($MARKETING, $CONFIG, $BUNDLE_ID, data: ~/Library/Application Support/$DATA_DIR_NAME, ad-hoc signed)"
printf 'CLI inside the app: %q\n' "$APP/Contents/Resources/bin/smoo"
