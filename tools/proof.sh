#!/bin/bash
# The proof's screens and UI cases, made on this Mac or a test VM: CI makes
# the proof itself (ci.yml's verify, built on Linux and run on
# GitHub's own runners), and this is a look before pushing.
#
#   tools/proof.sh                 -> .proof/ (or $PROOF_DIR)
#     ios-portrait/, ios-landscape/  the fixture's screens (screens/fixture-*.png) and the UI cases, each
#                                    recorded (tests.xcresult), on the iPhone 17 simulator with iOS 27
#
# (The Mac's screens are tools/ci/proof_mac.sh's, on a test VM.)
#
# Exits 1 when a case failed (the proof is kept all the same: it shows
# what failed).
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${PROOF_DIR:-$PWD/.proof}"
rm -rf "$OUT"
mkdir -p "$OUT"
# The simulator as CI's was: iPhone 17, iOS 27, the status bar at 9:41,
# and new (erased): another app's tests on it leave their state, such as a
# permission prompt over every screen.
runtime="$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS-27-2' | sed -n 1p)"
id="$(xcrun simctl list devices | grep -F "BAZEL_TEST_iPhone 17_27.2 (" | grep -o '[0-9A-F-]\{36\}' | sed -n 1p)"
[ -n "$id" ] || id="$(xcrun simctl create "BAZEL_TEST_iPhone 17_27.2" "iPhone 17" "$runtime")"
xcrun simctl shutdown "$id" 2>/dev/null || true
xcrun simctl erase "$id"
xcrun simctl boot "$id" 2>/dev/null || true
xcrun simctl bootstatus "$id" >/dev/null
xcrun simctl status_bar "$id" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --operatorName "" --batteryState charged --batteryLevel 100
status=0
for orientation in portrait landscape; do
  kept="$OUT/ios-$orientation"
  mkdir -p "$kept/screens"
  rm -rf /private/tmp/visor_probe
  case "$orientation" in landscape) screens=testFixtureScreensLandscape ;; *) screens=testFixtureScreens ;; esac
  VISOR_UI_CASES="VisorProbe/$screens" tools/ios_ui_tests.sh > "$kept/screens.log" 2>&1 || status=1
  VISOR_PROBE_ORIENTATION="$orientation" tools/ios_ui_tests.sh > "$kept/ui-tests.log" 2>&1 || status=1
  cp /private/tmp/visor_probe/fixture-*.png "$kept/screens/" 2>/dev/null || true
  cp -R bazel-testlogs/tests/ios_probe/visor_probe/test.outputs/tests.xcresult "$kept/" 2>/dev/null || true
  # Bazel's outputs are read-only, and xcresulttool writes as it reads.
  chmod -R u+w "$kept" 2>/dev/null || true
  echo "ios-$orientation: $(ls "$kept/screens" | wc -l | tr -d ' ') screens, $(grep -c "^Test Case '.*' passed" "$kept/ui-tests.log") cases passed, $(grep -c "^Test Case '.*' failed" "$kept/ui-tests.log") failed"
done
echo "The proof of $(git rev-parse --short HEAD) is in $OUT"
exit $status
