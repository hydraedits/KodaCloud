#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ui_device="${KODA_UI_DEVICE_ID:-${1:-}}"
if [[ -z "$ui_device" ]]; then
  echo "Set KODA_UI_DEVICE_ID to an isolated iPhone simulator UDID." >&2
  exit 2
fi
ui_results="${KODA_UI_RESULT_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/koda-ui-preflight.XXXXXX")}"
ui_build="${KODA_UI_DERIVED_DATA:-$ui_results/build}"
mkdir -p "$ui_results"
# Complete first-boot setup before Xcode tries to launch the app under test.
xcrun simctl boot "$ui_device" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$ui_device" -b
xcrun simctl ui "$ui_device" appearance "${KODA_UI_APPEARANCE:-dark}"
set +e
# Loaded hosted simulators previously reached179 seconds for a passing test.
# Keep assertions intact while allowing the native transition/fixture work to finish.
xcodebuild -project Koda.xcodeproj -scheme KodaUIRegression -configuration Debug \
  -destination "platform=iOS Simulator,id=$ui_device" -derivedDataPath "$ui_build" \
  -resultBundlePath "$ui_results/results.xcresult" -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 300 \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
  test 2>&1 | tee "$ui_results/test.log"
ui_status=${PIPESTATUS[0]}
set -e
if [[ -d "$ui_results/results.xcresult" ]]; then
  if ! xcrun xcresulttool export attachments --path "$ui_results/results.xcresult" \
    --output-path "$ui_results/screenshots" --filter '*.png'; then
    [[ "$ui_status" -ne 0 ]] || ui_status=1
  fi
else
  [[ "$ui_status" -ne 0 ]] || ui_status=1
fi
printf 'UI preflight evidence: %s\n' "$ui_results"
exit "$ui_status"
