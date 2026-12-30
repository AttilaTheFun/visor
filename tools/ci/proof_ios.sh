#!/bin/bash
# The iPhone's part of the proof (release.yml), in one orientation, in
# juicebox or on a Mac with Xcode: the app, built by the
# step before for Apple silicon's simulator with Isomer's driver in it
# (--config=drive: never a release's), on an iPhone 17 of iOS 27.2 (the
# runtime the pictures it is compared with were taken on: GitHub rolls a
# new image out over days, and its runners' older one had iOS 27.0 alone,
# whose pictures differ in most screens; downloaded where the image hasn't
# got it), made for the run, its status bar held still and keyboard
# suggestions off. The screens are pictured through Isomer's driver
# (//tests/feature_map_tests:feature_map_proof_ios, its
# proof/FeatureMapProof.swift): one launch of the fixture walking
# FEATURE_MAP.md to each screen it reaches, and a launch for each screen
# whose fixture differs; each pictured by Isomer's iOS launcher (simctl,
# masked) once the driver says the screen has settled and two pictures in a
# row are the same. The test is built here by Bazel while the simulator
# boots and the apps build.
#
# On its side, the app turns itself (its `fixture.orientation` setting: its
# delegate allows landscape alone), as the simulator has no command to
# turn the device; its picture, the device's upright frame, is turned to
# stand as the screen is read.
#
#   tools/ci/proof_ios.sh <apps> <out> [portrait|landscape]
#
# Upright, the site's screens are pictured once more in the app's dark look
# (SITE_SCREENS): the site's build takes them from the published release's
# proof (.github/actions/site).
#
# <apps> holds visor_ios.ipa (built with --config=drive). Out come
# <out>/screens/ios-<screen>.png (on its side, ios-<screen>-landscape.png; dark, ios-<screen>-dark.png),
# <out>/logs/ (the test's log and the launchers') and <out>/device.txt (the
# simulator and Xcode, for the proof's summary), and <out>/notes.txt where
# the run had to ask something twice: each line goes into the summary.
#
#   DEVELOPER_DIR       the Xcode (default: Xcode 27.2, the SDK the apps are
#                       built with, where the image has it; else its default)
#   PROOF_IOS_VERSION   the simulator's iOS (default: 27.2)
#   PROOF_BAZEL         the Bazel to build and run the test (default: bazel)
#   VISOR_PROOF_SETTLE_SECONDS
#                       how long the test gives a screen to hold still
#                       before its picture (default 30: juicebox takes
#                       several seconds a picture, and two alike are wanted)
#
# Fails when the test fails (a screen that never showed) or a screen has no
# picture.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
me="$(basename "$0")"
usage() { echo "usage: tools/ci/proof_ios.sh <apps> <out> [portrait|landscape]" >&2; exit 2; }
[ $# -ge 2 ] || usage
mkdir -p "$1" "$2"
apps="$(cd "$1" && pwd)"
out="$(cd "$2" && pwd)"
orientation="${3:-portrait}"
case "$orientation" in portrait | landscape) ;; *) usage ;; esac
DEVICE="iPhone 17"
BUNDLE_ID="com.LoganShire.Visor"
BAZEL="${PROOF_BAZEL:-bazel}"
# Its Swift packages' git fetches with the job's token (GH_TOKEN): GitHub
# limits anonymous git by address, which its runners share.
"$ROOT/tools/ci/git_auth.sh"
TEST=//tests/feature_map_tests:feature_map_proof_ios
# The fixture's screens, as the probe pictured them (tests/ios_probe's
# fixtureShots): their ids are the proof's, kept from release to release.
SCREENS="sessions machines chat question goal inspector models search connect new-session commands"
# Upright alone: an agent compacting its context, its line in the chat
# (measured: it must fit the narrowest iPhone), and its row in the list.
[ "$orientation" != portrait ] || SCREENS="$SCREENS turn-compacting sessions-compacting"
SITE_SCREENS="sessions chat question models inspector"
# Not there yet with PROOF_APPS_ARTIFACT: waited for once the simulator is up.
[ -f "$apps/visor_ios.ipa" ] || [ -n "${PROOF_APPS_ARTIFACT:-}" ] || { echo "$me: no visor_ios.ipa in $apps" >&2; exit 1; }
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode_27.2.app ]; then
    export DEVELOPER_DIR=/Applications/Xcode_27.2.app/Contents/Developer
fi

work="$(mktemp -d)"
udid=""
finished=""
builder=""
# macOS's bash (3.2) runs this with $? 0 when an unset variable stops the
# script (set -eu): an end before the last line is a failure, whatever it says.
cleanup() {
    local status=$?
    [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
    [ -z "$builder" ] || kill "$builder" 2> /dev/null || true
    if [ -n "$udid" ]; then
        xcrun simctl shutdown "$udid" 2> /dev/null || true
        xcrun simctl delete "$udid" 2> /dev/null || true
    fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT
mkdir -p "$out/screens" "$out/logs"
# The test, built while the simulator boots (Bazel's own server; the run
# below waits for it).
(cd "$ROOT" && "$BAZEL" build "$TEST" > "$out/logs/test-build.log" 2>&1) &
builder=$!

echo "::group::An $DEVICE"
# The runtime of that iOS that runs the device (a runtime that came with a
# new phone runs that phone alone: xcode-27's iOS 27.1, the iPhone Duo; its
# iOS 27.2 has one for the iPhone 19 beside the one for the rest).
IOS_VERSION="${PROOF_IOS_VERSION:-27.2}"
pick_runtime() {
    xcrun simctl list runtimes --json | python3 -I -c '
import json, sys
device, version = sys.argv[1:3]
runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")
            and (r["version"] == version or r["version"].startswith(version + "."))
            and any(t.get("name") == device for t in r.get("supportedDeviceTypes", []))]
runtimes.sort(key=lambda r: [int(part) for part in r["version"].split(".")])
print(runtimes[-1]["identifier"] + " " + runtimes[-1]["version"] + " (" + runtimes[-1].get("buildversion", "?") + ")" if runtimes else "")' "$DEVICE" "$IOS_VERSION"
}
runtime="$(pick_runtime)"
if [ -z "$runtime" ]; then
    echo "::warning::This image has no iOS $IOS_VERSION simulator that runs an $DEVICE: downloading it"
    xcodebuild -downloadPlatform iOS -buildVersion "$IOS_VERSION" > "$out/logs/download-platform.log" 2>&1 \
        || tail -20 "$out/logs/download-platform.log"
    # Listed a little after it is installed, once CoreSimulator has mounted it.
    for _ in $(seq 1 24); do
        runtime="$(pick_runtime)"
        [ -z "$runtime" ] || break
        sleep 5
    done
fi
[ -n "$runtime" ] || { echo "::error::No iOS $IOS_VERSION simulator that runs an $DEVICE on this runner: its pictures would not compare with the base's"; exit 1; }
version="${runtime#* }"
runtime="${runtime%% *}"
udid="$(xcrun simctl create "Visor proof" "$DEVICE" "$runtime")"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b > /dev/null
# The status bar as Shireworks holds a lease's: 9:41 on a fixed day (an
# older simctl takes the time alone), full Wi-Fi and signal, a full
# battery, no carrier. No keyboard suggestions over the keys: what they say
# is learned and comes in late. The light look, whatever the image's.
bar=(--dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4
     --operatorName "" --batteryState charged --batteryLevel 100)
still="$(python3 -I -c 'import datetime; print(datetime.datetime(2007, 1, 9, 9, 41).astimezone().isoformat(timespec="milliseconds"))')"
xcrun simctl status_bar "$udid" override --time "$still" "${bar[@]}" 2> /dev/null \
    || xcrun simctl status_bar "$udid" override --time 9:41 "${bar[@]}"
xcrun simctl spawn "$udid" defaults write com.apple.Preferences KeyboardPrediction -bool NO
xcrun simctl ui "$udid" appearance light 2> /dev/null || true
# The apps, once the simulator is up: a job that starts with its run boots
# while the build job builds (PROOF_APPS_ARTIFACT, from PROOF_APPS_JOB).
if [ ! -f "$apps/visor_ios.ipa" ]; then
    "$ROOT/tools/ci/await_artifact.sh" "$PROOF_APPS_ARTIFACT" "$apps" "${PROOF_APPS_JOB:-build-apple}"
fi
[ -f "$apps/visor_ios.ipa" ] || { echo "$me: no visor_ios.ipa in $apps" >&2; exit 1; }
# Unpacked with ditto on a Mac; with unzip in Nimbus' `ios` lease (Apple's
# simulator under Darling, agent-sim's simctl), which has no ditto.
if command -v ditto > /dev/null; then
    ditto -x -k "$apps/visor_ios.ipa" "$work/ipa"
else
    unzip -q "$apps/visor_ios.ipa" -d "$work/ipa"
fi
app="$(find "$work/ipa/Payload" -maxdepth 1 -name '*.app' | sed -n 1p)"
[ -n "$app" ] || { echo "$me: no app in visor_ios.ipa's Payload" >&2; exit 1; }
xcrun simctl install "$udid" "$app"
# Booted isn't at rest: a new simulator does its first start's work now (a
# wallpaper gallery drawn, assets fetched), and the home screen answers when
# most of it is over, 4 s on a Mac VM and up to 3 minutes in juicebox
# (docs/burndown.md there, S46). The test's launches give up after 2.
asked="$(date +%s)"
if ! xcrun simctl launch "$udid" com.apple.springboard > /dev/null; then
    # SpringBoard can end in a new simulator's first minutes in juicebox (docs/burndown.md there, S35). Its own log is
    # kept in $out/logs (the simulator's is deleted with this run) with its last lines here, and it is asked once more: a
    # second failure fails the run. Never without a word: a warning here, and a note in the proof's summary (proof_make.sh).
    echo "::warning::The simulator's home screen ended as it started ($orientation) and was asked once more: a finding for juicebox (S35), its last words below"
    echo "The simulator's home screen ended as it started ($orientation) and was asked once more (juicebox's S35)." >> "$out/notes.txt"
    words="$out/logs/springboard-ended.log"
    xcrun simctl spawn "$udid" log show --last 5m --info --debug --style compact --predicate 'process == "SpringBoard"' > "$words" 2>&1 || true
    grep -E "Terminating app|[Aa]ssertion failure|before invalidate|must have a remote target|Fatal error" "$words" | cut -c 1-600 | tail -n 20 ||
        true
    echo "The last lines of any kind, of each SpringBoard there was:"
    for pid in $(sed -n 's/.* SpringBoard\[\([0-9]*\):.*/\1/p' "$words" | sort -un); do
        grep -F "SpringBoard[$pid:" "$words" | tail -n 8 | cut -c 1-300
    done
    # What ended it, in the same file: its crash report (written some seconds after), and whether Linux ended programs
    # for lack of memory (juicebox runs in a container, whose files are under /Volumes/SystemRoot). Anyone can
    # download the file, so the report's values that identify the machine or its boot are left out.
    nameless() {
        sed -E 's/"(crashReporterKey|bootSessionUUID|sleepWakeUUID|deviceIdentifierForVendor|incident|incident_id|userID)"( *: *)("[^"]*"|[0-9]+)/"\1"\2"left out"/g' "$1"
    }
    report=""
    for _ in $(seq 10); do
        report="$(find ~/Library/Logs/DiagnosticReports -name 'SpringBoard*.ips' -mmin -10 2> /dev/null | tail -n 1 || true)"
        [ -z "$report" ] || break
        sleep 1
    done
    { echo "== memory"; grep oom_kill /Volumes/SystemRoot/proc/vmstat; grep -E 'MemTotal|MemAvailable' /Volumes/SystemRoot/proc/meminfo
      echo "== crash report: ${report:-none}"; [ -z "$report" ] || nameless "$report"; } 2> /dev/null >> "$words" || true
    echo "Its crash report: ${report:-none}; $(grep -E 'oom_kill|MemAvailable' "$words" | tr -s ' \n' ' ' || true)"
    xcrun simctl launch "$udid" com.apple.springboard > /dev/null
fi
echo "The home screen answered after $(($(date +%s) - asked)) s"
# The home screen's own picture, once its wallpaper is there: a photograph,
# 3.2 MB where Visor's screens are under 0.9 MB, so a picture more than half
# its size was taken before Visor was in front (0.108.1's proof had one, and
# passed). Without it that can't be told: no proof.
home=0
for _ in $(seq 30); do
    xcrun simctl io "$udid" screenshot --mask=black "$work/home.png" > /dev/null 2>&1 || true
    home="$(wc -c < "$work/home.png" 2> /dev/null | tr -d ' ' || true)"
    [ "${home:-0}" -lt 2500000 ] || break
    sleep 2
done
[ "${home:-0}" -ge 2500000 ] || { echo "::error::The home screen's picture is ${home:-0} bytes: too small to tell a picture of it from Visor's"; exit 1; }
echo "The home screen's picture: $home bytes"
# What pictured it: Xcode's version on a Mac; agent-sim's on Linux.
if command -v xcodebuild > /dev/null; then
    xcode="$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')"
else
    xcode="$(agent-sim --version 2> /dev/null || echo agent-sim), Linux"
fi
printf '%s, iOS %s, %s\n' "$DEVICE" "$version" "$xcode" | tee "$out/device.txt"
echo "::endgroup::"

echo "::group::The test's build"
build=0
wait "$builder" || build=$?
builder=""
tail -5 "$out/logs/test-build.log"
[ "$build" -eq 0 ] || { echo "::error::$TEST didn't build"; cat "$out/logs/test-build.log"; exit 1; }
echo "::endgroup::"

echo "::group::The screens ($orientation), through the driver"
status=0
proof="$work/proof"
# The test's run on the screens "$1", in the look "$2", its pictures into "$3" and its logs into "$4".
pictured() {
    local start logs ran=0
    start="$(date +%s)"
    mkdir -p "$4"
    # (The launcher's simctl the same Xcode's.)
    (cd "$ROOT" && "$BAZEL" test --test_output=streamed --test_env=ISOMER_SIMULATOR="$udid" ${DEVELOPER_DIR:+--test_env=DEVELOPER_DIR} \
        --test_env=ISOMER_PROOF="$3" --test_env=VISOR_PROOF_SCREENS="$1" --test_env=VISOR_PROOF_APPEARANCE="$2" \
        --test_env=VISOR_PROOF_ORIENTATION="$orientation" --test_env=VISOR_PROOF_HOME_SCREEN_BYTES="$home" \
        --test_env=VISOR_PROOF_SETTLE_SECONDS="${VISOR_PROOF_SETTLE_SECONDS:-30}" "$TEST") || ran=1
    echo "The screens took $(($(date +%s) - start)) s"
    logs="$(cd "$ROOT" && "$BAZEL" info bazel-testlogs 2> /dev/null)/tests/feature_map_tests/feature_map_proof_ios"
    cp -R "$logs/." "$4/" 2> /dev/null || true
    # Writable, as Bazel's outputs are not: the folder can be removed after.
    chmod -R u+w "$4" 2> /dev/null || true
    return $ran
}
pictured "$SCREENS" "" "$proof" "$out/logs" || status=1
if [ "$orientation" = portrait ]; then pictured "$SITE_SCREENS" dark "$work/dark" "$out/logs/dark" || status=1; fi
xcrun simctl terminate "$udid" "$BUNDLE_ID" > /dev/null 2>&1 || true
# Every picture taken, whatever the test said of it. Listed in a file:
# juicebox's macOS has no /dev/fd for a `done < <(find …)`, which passed
# over this check without failing. How many were looked at is said.
folders=("$proof")
[ "$orientation" != portrait ] || folders+=("$work/dark")
looked=0
if find "${folders[@]}" -path '*/ios/*' -name '*.png' > "$work/pictures.txt"; then
    while IFS= read -r picture; do
        looked=$((looked + 1))
        bytes="$(wc -c < "$picture" | tr -d ' ')"
        [ "${bytes:-0}" -gt "$((home / 2))" ] || continue
        echo "::error::${picture#"$work"/} is the home screen's: Visor wasn't in front when it was taken"
        status=1
    done < "$work/pictures.txt"
fi
echo "$looked pictures compared with the home screen's"
[ "$looked" -gt 0 ] || { echo "::error::No picture could be compared with the home screen's"; status=1; }
echo "::endgroup::"

# The driver's pictures (screens/ios/<device>/<screen>.png) as the proof's
# parts name them (tools/ci/proof_make.sh): ios-<screen>.png, on its side
# ios-<screen>-landscape.png, turned a quarter anticlockwise to stand as the
# screen is read (the app takes landscapeRight, as the probe's device
# turned to landscapeLeft did).
suffix=""
[ "$orientation" = portrait ] || suffix="-landscape"
for screen in $SCREENS; do
    picture="$(find "$proof/screens/ios" -name "$screen.png" 2> /dev/null | sed -n 1p)"
    if [ -z "$picture" ] || [ ! -s "$picture" ]; then
        echo "::error::no picture of $screen"
        status=1
        continue
    fi
    shot="$out/screens/ios-$screen$suffix.png"
    cp "$picture" "$shot"
    if [ "$orientation" = landscape ]; then
        python3 -I - "$shot" << 'PY'
import shutil, struct, subprocess, sys
with open(sys.argv[1], "rb") as f:
    width, height = struct.unpack(">II", f.read(24)[16:24])
if width < height:
    if shutil.which("sips"):
        subprocess.run(["sips", "-r", "270", sys.argv[1]], check=True, stdout=subprocess.DEVNULL)
    else:
        # Linux (an `ios` lease): Pillow's quarter turn anticlockwise, as
        # sips' 270 clockwise.
        from PIL import Image
        Image.open(sys.argv[1]).rotate(90, expand=True).save(sys.argv[1])
PY
    fi
done
if [ "$orientation" = portrait ]; then
    # The compacting line's words, measured in its picture: from the thread's
    # left, they must end within the narrowest iPhone's 375 points, less the
    # thread's inset (16).
    python3 -I - "$ROOT/tools/ci" "$out/screens/ios-turn-compacting.png" "$proof/line.txt" << 'PY' || { echo "::error::the compacting line wasn't measured, or doesn't fit the narrowest iPhone"; status=1; }
import sys
sys.path.insert(0, sys.argv[1])
from proof_diff import png_rgba
SCALE, LIMIT = 3, 375 - 16  # an iPhone 17's pixels a point
width, height, rows = png_rgba(open(sys.argv[2], "rb").read())
top, tall = (float(n) for n in open(sys.argv[3]).read().split())
band = rows[int(top * SCALE):int((top + tall) * SCALE)]
# Ink: a pixel clearly darker than the thread's white.
ink = [x / SCALE for x in range(width) if any(row[4 * x] < 200 for row in band)]
if not ink:
    sys.exit("nothing is drawn in the line's row")
# The words follow the spinner: they begin after the first gap of 5 points.
starts = [b for a, b in zip(ink, ink[1:]) if b - a >= 5]
if not starts:
    sys.exit("no words beside the spinner")
print("[proof] the compacting line's words: %.1f points wide, from %.1f to %.1f of at most %d" % (ink[-1] - starts[0], starts[0], ink[-1], LIMIT))
sys.exit(0 if ink[-1] <= LIMIT else 1)
PY
    for screen in $SITE_SCREENS; do
        picture="$(find "$work/dark/screens/ios" -name "$screen.png" 2> /dev/null | sed -n 1p)"
        if [ -s "$picture" ]; then cp "$picture" "$out/screens/ios-$screen-dark.png"; else echo "::error::no dark picture of $screen"; status=1; fi
    done
fi
count="$(find "$out/screens" -name 'ios-*.png' | wc -l | tr -d ' ')"
echo "$count iPhone screens"
[ "$count" -gt 0 ] || status=1
finished=1
exit "$status"
