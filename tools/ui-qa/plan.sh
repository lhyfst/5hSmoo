#!/bin/bash
# Run from a logged-in macOS desktop with the Swift 6 toolchain: bash tools/ui-qa/plan.sh
# Builds (but never launches) QWSApp; leaves only synthetic fixtures and the preview in .build/ui-qa/.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
root="$(pwd -P)"
work="$root/.build/ui-qa"
mkdir -p "$work"
run="$(mktemp -d "$work/run.XXXXXX")"
mkdir "$run/home" "$run/smoo" "$run/codex"
fake="$root/tools/fake-codex/codex"
[[ -x "$fake" && ! -L "$fake" ]] || { echo 'Missing bundled fake Codex' >&2; exit 1; }

swift build --scratch-path "$work/build" --product QWSApp
bin="$(swift build --scratch-path "$work/build" --show-bin-path)"
# SwiftPM's executable target has a module-qualified entry point. Link the same debug objects,
# but enter our own @main instead of invoking QWSApp or its scheduler.
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" -I "$bin/Modules" \
  "$root/tools/ui-qa/PlanCheck.swift" "@$bin/QWSApp.product/Objects.LinkFileList" -o "$run/plan-check"

# No inherited credentials, runtime overrides, or real configuration. The harness also checks these paths.
env -i PATH=/usr/bin:/bin HOME="$run/home" QWS_HOME="$run/smoo" CODEX_HOME="$run/codex" \
  QWS_LANG=en QWS_CODEX="$fake" QWS_REQUIRE_FAKE=1 QWS_FAKE_LOG="$run/fake.log" QWS_FAKE_STATE="$run/fake.json" \
  "$run/plan-check" "$run"
