#!/usr/bin/env bash
# Screenshots of the demo app's Form and Document modes and of Settings, taken on an iOS simulator.
#
#   ios/scripts/mode-screenshots.sh <simulator-udid> [form|document|all]
#
# - form: docs/screenshots/01-empty.png … 12-sales-review.png and form-export-*.png.
# - document: docs/screenshots/document-*.png.
#
# Every shot is a launch of the app with the arguments listed next to it below (see
# LaunchOptions.swift), at the device's full resolution. Use an iPhone 17 Pro or 18 Pro simulator
# for the 1206 x 2622 size of the checked-in files. The Screens mode and the screen fixtures have
# their own script, screen-screenshots.sh.
#
# The status bar is overridden (9:41, full battery and signal) and the appearance is light; both
# are reset at the end. The two Settings shots need a simulator with no API key saved in the
# Keychain and none in the environment. Builds into its own derived data and products folder
# ($DERIVED_DATA), so it never touches Xcode's shared build location.
set -euo pipefail

UDID=${1:?usage: $0 <simulator-udid> [form|document|all]}
WHAT=${2:-all}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DERIVED_DATA=${DERIVED_DATA:-/tmp/jrdocs-screenshots-dd}
WAIT=${WAIT:-5}
# Seconds after launch at which the two mid-stream shots are taken: the registration stream after
# 7 of its 23 patches, the statement stream after 31 patches (its next patch is a long one, so the
# count stays at 31 for about two seconds). The docs quote both counts: check them in the shots and
# adjust these on a faster or slower machine.
FORM_STREAM_WAIT=${FORM_STREAM_WAIT:-4.9}
DOCUMENT_STREAM_WAIT=${DOCUMENT_STREAM_WAIT:-21.5}
OUT="$ROOT/docs/screenshots"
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
xcrun simctl ui "$UDID" appearance light
cleanup() {
  xcrun simctl status_bar "$UDID" clear || true
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# shoot <name.png> <wait> [launch args…]
shoot() {
  local out="$OUT/$1" wait=$2
  shift 2
  xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE_ID" "$@" >/dev/null
  sleep "$wait"
  xcrun simctl io "$UDID" screenshot --type=png "$out" >/dev/null 2>&1
  printf '%-60s %6s KB\n' "${out#"$ROOT"/}" "$(( $(stat -f %z "$out") / 1024 ))"
}

if [[ "$WHAT" == form || "$WHAT" == all ]]; then
  shoot 01-empty.png "$WAIT"
  shoot 02-registration.png "$WAIT" -example registration
  shoot 03-validation.png "$WAIT" -example registration -validate
  shoot 04-event-rsvp.png "$WAIT" -example event-rsvp
  shoot 05-json.png "$WAIT" -example event-rsvp -tab json
  shoot 06-replay-streaming.png "$FORM_STREAM_WAIT" -replay
  # The whole registration stream (about 12 s), then the JSONL tab.
  shoot 07-jsonl.png 18 -replay -tab jsonl
  shoot 08-submitted.png "$WAIT" -example event-rsvp -submit
  # -provider is the app's "provider" user default, set from the argument domain.
  shoot 09-settings.png "$WAIT" -settings -provider openai
  shoot 09-settings-claude.png "$WAIT" -settings -provider anthropic
  shoot 10-shipping.png "$WAIT" -example shipping-address
  shoot 11-feedback.png "$WAIT" -example feedback-survey
  # Used by assets/header.html.
  shoot 12-sales-review.png "$WAIT" -example sales-review
  shoot form-export-pdf.png "$WAIT" -example event-rsvp -submit-pdf
  shoot form-export-fillable.png "$WAIT" -example event-rsvp -submit-fillable
fi

if [[ "$WHAT" == document || "$WHAT" == all ]]; then
  shoot document-empty.png "$WAIT" -mode document
  shoot document-invoice.png "$WAIT" -mode document -pdf-example invoice
  shoot document-json.png "$WAIT" -mode document -pdf-example statement -tab json
  shoot document-streaming.png "$DOCUMENT_STREAM_WAIT" -mode document -replay
  shoot document-fillable.png "$WAIT" -mode document -pdf-example application-form
  # -demo-fill types into the fields, then -read-values opens the sheet.
  shoot document-filled-values.png 8 -mode document -pdf-example application-form -demo-fill -read-values
fi
