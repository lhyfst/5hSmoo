#!/bin/bash
# Maintainer-only distribution. Local builds and CI never need Apple credentials.
set -euo pipefail
export LC_ALL=C
cd -P "$(dirname "$0")/.."
usage() {
  cat <<'USAGE'
Usage: scripts/release_macos.sh --notarize X.Y.Z

Explicitly sign with your authorized Developer ID Application certificate and upload
one ZIP to Apple's notary service (not to GitHub). No arguments = help, no upload.
Set SMOO_SIGN_IDENTITY (full certificate name), SMOO_TEAM_ID (10 characters),
and SMOO_NOTARY_PROFILE (the name of your existing notarytool keychain profile).
Set SMOO_GITHUB_REPOSITORY=owner/5hSmoo unless CI/your checkout supplies that
validated repository. SMOO_RELEASE_DIR overrides the default out/releases.
Only a verified stapled ZIP and its SHA-256 are delivered to the release directory.
Use scripts/build_app.sh for a local ad-hoc app instead; do not distribute that app.
USAGE
}
die() { printf 'release: %s\n' "$*" >&2; exit 1; }
if [[ $# == 0 || ( $# == 1 && $1 == --help ) ]]; then usage; exit 0; fi
[[ $# == 2 && $1 == --notarize ]] || { usage >&2; exit 2; }
VERSION="$2"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'expected an explicit X.Y.Z release version'
TEAM="${SMOO_TEAM_ID:-}"; IDENTITY="${SMOO_SIGN_IDENTITY:-}"; PROFILE="${SMOO_NOTARY_PROFILE:-}"
[[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || die 'set SMOO_TEAM_ID to your authorized 10-character Apple Team ID'
[[ "$IDENTITY" == "Developer ID Application: "?*" ($TEAM)" && "$IDENTITY" != *[[:cntrl:]]* ]] ||
  die 'SMOO_SIGN_IDENTITY must be a full Developer ID Application name ending in the expected Team ID'
[[ -n "$PROFILE" && "$PROFILE" != -* && "$PROFILE" != *[[:cntrl:]]* ]] || die 'set an explicit SMOO_NOTARY_PROFILE'
grep -Fxq 'MIT License' LICENSE || die 'expected the project MIT license'

# Private fresh staging and SwiftPM scratch: never edit the installed app, out/5hSmoo.app or a previous archive.
mkdir -p .build
WORK="$(mktemp -d "$PWD/.build/notarize.XXXXXXXX")"
printf 'Private staging (retained for review): %s\n' "$WORK"
APP="$WORK/5hSmoo.app"
QWS_APP_OUT="$APP" QWS_TRASH_DIR="$WORK/previous" QWS_SWIFTPM_SCRATCH_PATH="$WORK/swiftpm" scripts/build_app.sh release
APP_ID=local.dev.quota-window-scheduler
CLI_PATH=Contents/Resources/bin/smoo
MAIN_PATH=Contents/MacOS/QuotaWindowScheduler
verify_contents() {
  local app="$1" plist="$1/Contents/Info.plist" repository
  repository="$(plutil -extract SmooGitHubRepository raw -expect string -o - "$plist" 2>/dev/null)" || repository=''
  [[ "$repository" =~ ^([A-Za-z0-9]+(-[A-Za-z0-9]+)*)/5hSmoo$ && ${#BASH_REMATCH[1]} -le 39 ]] ||
    die 'public releases require a valid project link; set SMOO_GITHUB_REPOSITORY=owner/5hSmoo'
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == "$APP_ID" ]] || die 'not the release bundle ID'
  [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "$VERSION" ]] || die 'app version does not match requested version'
  [[ -x "$app/$CLI_PATH" && -x "$app/$MAIN_PATH" ]] || die 'missing executable'
  cmp LICENSE "$app/Contents/Resources/LICENSE"
  [[ "$(QWS_HOME="$WORK/cli-home" CODEX_HOME="$WORK/codex-home" QWS_REQUIRE_FAKE=1 QWS_CODEX="$PWD/tools/fake-codex/codex" "$app/$CLI_PATH" --version)" == "$VERSION" ]] || die 'bundled CLI version does not match'
}
verify_contents "$APP"
ARCHS="$(lipo -archs "$APP/$MAIN_PATH")"
[[ "$ARCHS" == "$(lipo -archs "$APP/$CLI_PATH")" ]] || die 'app and CLI architectures differ'
case "$ARCHS" in
  arm64|x86_64) ARCH="$ARCHS" ;;
  'arm64 x86_64'|'x86_64 arm64') ARCH=universal2 ;;
  *) die "unsupported architectures: $ARCHS" ;;
esac
NAME="5hSmoo-$VERSION-macOS-$ARCH.zip"
DEST="${SMOO_RELEASE_DIR:-out/releases}/$VERSION-$ARCH"
[[ ! -e "$DEST" && ! -L "$DEST" ]] || die "refusing to overwrite $DEST"

# codesign accepts identity name substrings. Check the resulting leaf name AND Apple's
# Developer ID CA/leaf extensions and certified Team ID, on both code objects, before upload.
REQ="=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM\""
verify_signatures() {
  local app="$1" code details
  for code in "$app/$CLI_PATH" "$app"; do
    codesign --verify --all-architectures --strict -R "$REQ" "$code"
    details="$(codesign --display --verbose=4 "$code" 2>&1)"
    grep -Fxq "Authority=$IDENTITY" <<< "$details" || die 'signing certificate name mismatch'
    grep -Fxq "TeamIdentifier=$TEAM" <<< "$details" || die 'signing team mismatch'
    grep -Eq '^CodeDirectory .*flags=.*\([^)]*runtime' <<< "$details" || die 'missing hardened runtime'
    grep -Eq '^Timestamp=.+' <<< "$details" || die 'missing secure timestamp'
  done
  codesign --verify --deep --all-architectures --strict "$app"
}
# Signing the outer bundle signs its main executable too. Never sign nested code via --deep.
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/$CLI_PATH"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
verify_signatures "$APP"
ditto -c -k --keepParent "$APP" "$WORK/notary-submission.zip"
xcrun notarytool submit "$WORK/notary-submission.zip" --keychain-profile "$PROFILE" --wait --output-format plist > "$WORK/notary-result.plist"
[[ "$(plutil -extract status raw -o - "$WORK/notary-result.plist")" == Accepted ]] || die "not accepted; see $WORK/notary-result.plist"
xcrun stapler staple "$APP"

# Inspect the extracted delivery ZIP, not merely the pre-notarization bundle.
ditto -c -k --keepParent "$APP" "$WORK/$NAME"
ditto -x -k "$WORK/$NAME" "$WORK/unpacked"
FINAL_APP="$WORK/unpacked/5hSmoo.app"
verify_signatures "$FINAL_APP"
xcrun stapler validate "$FINAL_APP"
spctl --assess --type execute --verbose=4 "$FINAL_APP" > "$WORK/gatekeeper.log" 2>&1 || die "Gatekeeper rejected the app; see $WORK/gatekeeper.log"
grep -Fxq 'source=Notarized Developer ID' "$WORK/gatekeeper.log" || die 'Gatekeeper did not report Notarized Developer ID'
verify_contents "$FINAL_APP"
( cd "$WORK" && shasum -a 256 "$NAME" > "$NAME.sha256" && shasum -a 256 -c "$NAME.sha256" )
mkdir -p "$(dirname "$DEST")"
mkdir "$DEST" # Last, exclusive; a concurrent invocation must not overwrite another release.
mv "$WORK/$NAME" "$WORK/$NAME.sha256" "$DEST/"
printf 'Verified release: %s/%s\n' "$DEST" "$NAME"
cat "$DEST/$NAME.sha256"
