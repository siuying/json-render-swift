#!/usr/bin/env bash
# Screenshots of the screen fixtures and of the demo app's Screens mode, rendered by the demo app
# on an iOS simulator.
#
#   ios/scripts/screen-screenshots.sh <simulator-udid> [fixtures|mode|all]
#
# - fixtures: every fixtures/screens/*.json, rendered on its own through the app's
#   JSONRENDER_SCREEN_FIXTURE launch hook (the spec with the screen components, nothing else),
#   in light appearance, plus dark for $DARK_FIXTURES. Written at half the device resolution to
#   docs/screenshots/screens/<fixture>.png and <fixture>-dark.png.
# - mode: the Screens mode of the app itself, driven by launch arguments (see LaunchOptions.swift),
#   at full resolution like the other README screenshots: docs/screenshots/screens-mode-*.png.
#
# The status bar is overridden (9:41, full battery and signal) and the appearance is set per shot;
# both are reset at the end. Builds into its own derived data and products folder ($DERIVED_DATA),
# so it never touches Xcode's shared build location. Needs Xcode and XcodeGen-generated
# FormDemo.xcodeproj (checked in). Uses only sips for resizing.
set -euo pipefail

UDID=${1:?usage: $0 <simulator-udid> [fixtures|mode|all]}
WHAT=${2:-all}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DERIVED_DATA=${DERIVED_DATA:-/tmp/jrdocs-screenshots-dd}
WAIT=${WAIT:-3}
DARK_FIXTURES=${DARK_FIXTURES:-"dashboard tabbed-app settings profile"}
FIXTURE_DIR="$ROOT/docs/screenshots/screens"
MODE_DIR="$ROOT/docs/screenshots"
BUNDLE_ID=dev.jsonrender.FormDemo
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "Building FormDemo for ${UDID}…"
if ! xcodebuild -project "$ROOT/ios/FormDemo.xcodeproj" -scheme FormDemo -configuration Debug \
  -destination "id=$UDID" -derivedDataPath "$DERIVED_DATA" \
  SYMROOT="$DERIVED_DATA/Build/Products" OBJROOT="$DERIVED_DATA/Build/Intermediates.noindex" \
  build -quiet >"$TMP/build.log" 2>&1; then
  grep -E "error:" "$TMP/build.log" || tail -20 "$TMP/build.log"
  echo "Build failed" >&2
  exit 1
fi
APP="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/FormDemo.app"

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --operatorName "" --batteryState discharging --batteryLevel 100
cleanup() {
  xcrun simctl status_bar "$UDID" clear || true
  xcrun simctl ui "$UDID" appearance light || true
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# shoot <output.png> <max-height or 0 for full size> <appearance> <wait> [launch args…]
# The JSONRENDER_SCREEN_FIXTURE environment variable, when set, is passed to the app.
shoot() {
  local out=$1 size=$2 appearance=$3 wait=$4
  shift 4
  xcrun simctl ui "$UDID" appearance "$appearance"
  if [[ -n "${JSONRENDER_SCREEN_FIXTURE:-}" ]]; then
    SIMCTL_CHILD_JSONRENDER_SCREEN_FIXTURE="$JSONRENDER_SCREEN_FIXTURE" \
      xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" "$@" >/dev/null
  else
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" "$@" >/dev/null
  fi
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot --type=png "$TMP/shot.png" >/dev/null 2>&1
  if [[ "$size" != 0 ]]; then
    sips -Z "$size" "$TMP/shot.png" --out "$out" >/dev/null
  else
    cp "$TMP/shot.png" "$out"
  fi
  printf '%-60s %6s KB\n' "${out#"$ROOT"/}" "$(( $(stat -f %z "$out") / 1024 ))"
}

if [[ "$WHAT" == fixtures || "$WHAT" == all ]]; then
  mkdir -p "$FIXTURE_DIR"
  # Half the device's height (e.g. 1311 of 2622 on an iPhone 18 Pro).
  half=$(( $(xcrun simctl io "$UDID" screenshot --type=png "$TMP/probe.png" >/dev/null 2>&1; sips -g pixelHeight "$TMP/probe.png" | awk '/pixelHeight/ {print $2}') / 2 ))
  for spec in "$ROOT"/fixtures/screens/*.json; do
    name=$(basename "$spec" .json)
    JSONRENDER_SCREEN_FIXTURE=$(cat "$spec") shoot "$FIXTURE_DIR/$name.png" "$half" light "$WAIT"
    if [[ " $DARK_FIXTURES " == *" $name "* ]]; then
      JSONRENDER_SCREEN_FIXTURE=$(cat "$spec") shoot "$FIXTURE_DIR/$name-dark.png" "$half" dark "$WAIT"
    fi
  done
fi

if [[ "$WHAT" == mode || "$WHAT" == all ]]; then
  unset JSONRENDER_SCREEN_FIXTURE
  shoot "$MODE_DIR/screens-mode-empty.png" 0 light "$WAIT" -mode screen
  shoot "$MODE_DIR/screens-mode-dashboard.png" 0 light "$WAIT" -mode screen -screen-example dashboard
  # Mid-stream: the recorded dashboard stream plays for about 9 s after launch.
  shoot "$MODE_DIR/screens-mode-streaming.png" 0 light 6.5 -mode screen -replay dashboard
  # A screen with its own TabView runs full screen, below the demo's bar.
  shoot "$MODE_DIR/screens-mode-app.png" 0 light "$WAIT" -mode screen -screen-example tabbed-app
  shoot "$MODE_DIR/screens-mode-app-dark.png" 0 dark "$WAIT" -mode screen -screen-example settings-flow
  # The feed pages in (loadMore) while its stream replays; then the Log tab shows the calls.
  shoot "$MODE_DIR/screens-mode-log.png" 0 light 12 -mode screen -replay feed -tab log
  shoot "$MODE_DIR/screens-mode-json.png" 0 light "$WAIT" -mode screen -screen-example inbox -tab json
fi
