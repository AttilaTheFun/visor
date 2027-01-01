#!/bin/bash
# The Mac's part of the proof (release.yml), in juicebox or a macOS VM (a
# desktop session whose shell may picture the screen): Visor.app (applications/visor_mac), built by the
# step before and signed ad hoc there, opened on the screenshot
# fixture in the light look, once for each of the fixture's screens (each
# failing if the app never comes to rest), on a
# screen at least 1920 points wide (juicebox's is; a VM's own is 1024 by
# 768, made wider by displayplacer: too narrow for the sidebar, the chat and the inspector together:
# Visor's split view looped until AppKit stopped it, visor#240). Each
# is pictured once it has settled, cropped to the app's window as
# CoreGraphics' window list gives its frame (with any sheet over it): no
# menu bar, Dock or wallpaper.
#
#   tools/ci/proof_mac.sh <apps> <out>
#
# Then the app's own Settings window, clicked through Isomer's driver
# (//tests/feature_map_tests:mac_settings_test: changed, Visor started
# again, and still so), its log in <out>/logs/mac-settings.log.
#
# <apps> holds visor_mac.zip. Out come <out>/screens/mac-<screen>.png,
# <out>/logs/ (the app's output for each screen) and <out>/device.txt (the
# Mac, for the proof's summary).
#
#   VISOR_SNAPSHOT_LIMIT   seconds in which a screen must come to rest
#                          (default 60; it is pictured as soon as it has)
#   VISOR_PROOF_MAC_SCREENS  the screens, in place of all of them (a few,
#                          by hand in a VM)
#
# What the app makes in the home folder and the keychain is removed at the end,
# where it wasn't there before: a release's job opens the signed app later in
# the same macOS, and launch_check wants one where Visor was never set up.
#
# A picture that can't be taken is tried again, its window found anew each
# time (a busy Mac: "could not create image from window", once at 100% CPU).
# Fails when a screen has none after that, or another fault, after every
# screen, and its last lines name each. A picture of nearly one colour, or
# the same as another screen's, is no picture either, and after its tries the
# proof stops there: a Mac that doesn't draw draws none of them (0.117.1's release
# run counted 19 white pictures as 19 screens).
set -euo pipefail
me="$(basename "$0")"
[ $# -eq 2 ] || { echo "usage: tools/ci/proof_mac.sh <apps> <out>" >&2; exit 2; }
apps="$(cd "$1" && pwd)"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
# A screen ending in a width (chat-320) is the same screen in a window that
# many points wide (the fixture's fixture.width): at 320, the content at its
# narrowest, the sidebar collapsed and the chat or the pane in what is left.
SCREENS="${VISOR_PROOF_MAC_SCREENS:-sessions machines chat question goal inspector models search connect new-session commands settings container-waiting container-gave-up chat-320 inspector-320 turn-compacting turn-compacting-320 chat-dark}"
# chat-dark is the chat in the dark look: the site's picture, which its build
# takes from the published release's proof (.github/actions/site).
LIMIT="${VISOR_SNAPSHOT_LIMIT:-60}"
[ -f "$apps/visor_mac.zip" ] || { echo "$me: no visor_mac.zip in $apps" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
# The home Isomer's launcher gives the app it clicks (macos_launcher.sh).
clicked=""
pid=""
finished=""
screen=""
faults=()
unpictured=0
undrawn=""
evidenced=0
scrollbars_set=""
new_places=()
new_services=()
# macOS's bash (3.2) runs this with $? 0 when an unset variable stops the
# script (set -eu): an end before the last line is a failure, whatever it says.
cleanup() {
    local status=$?
    [ -n "$finished" ] || [ "$status" -ne 0 ] || status=1
    [ -n "$finished" ] || echo "::error::The Mac's proof ended early${screen:+, at $screen}"
    [ -z "$pid" ] || kill "$pid" 2> /dev/null || true
    [ -z "$scrollbars_set" ] || scrollbars_back
    leave_nothing || status=1
    rm -rf "$work" ${clicked:+"$clicked"}
    exit "$status"
}
# The fixture's app has a server of its own, as Visor has: its data, caches,
# socket and log, its settings and its keychain items. Those that weren't
# there at the start (new_places, new_services) go.
leave_nothing() {
    local left=0 service
    # Its settings, as before each screen (by `defaults`, which cfprefsd keeps them for).
    [ -z "${identifier:-}" ] || defaults delete "$identifier" > /dev/null 2>&1 || true
    [ ${#new_places[@]} -eq 0 ] || rm -rf "${new_places[@]}" || left=1
    for service in ${new_services[@]+"${new_services[@]}"}; do
        # One item a call; a service has a few.
        for _ in $(seq 1 50); do security delete-generic-password -s "$service" > /dev/null 2>&1 || break; done
        if security find-generic-password -s "$service" > /dev/null 2>&1; then left=1; fi
    done
    [ "$left" -eq 0 ] || echo "::error::The proof's app left something in the home folder or the keychain"
    return "$left"
}
trap cleanup EXIT

# What's wrong with the screen, said where it is and again at the end.
fault() {
    echo "::error::$screen: $1"
    faults+=("$screen: $1")
}
# A command ended after so many seconds (macOS has no `timeout`). Watched, not
# by an alarm: one is never delivered where the signal came blocked.
within() {
    perl -e 'use POSIX ":sys_wait_h"; my $end = time + shift; my $pid = fork // die "fork: $!\n";
        if (!$pid) { exec @ARGV or die "$ARGV[0]: $!\n" }
        while (waitpid($pid, WNOHANG) == 0) {
            if (time >= $end) { kill "KILL", $pid; waitpid $pid, 0; die "ended: it took too long\n" }
            select undef, undef, undef, 0.1;
        }
        exit($? & 127 ? 1 : $? >> 8)' "$@"
}
# What the system said as a picture failed, `$1` seconds after the capture
# began: at a screen's first failed try, for the first two such screens (35
# seconds each at most). The run's log is public: the app's own windows
# without their titles, of the others only how many, programs by name alone,
# and three of the system's processes, each line marked as quoted.
evidence() {
    [ "$evidenced" -lt 2 ] || return 0
    evidenced=$((evidenced + 1))
    echo "$screen: what the system said, $1 s after the capture began:"
    {
        uptime
        "$work/mac_windows" "$pid" seen
        echo "The busiest programs (CPU, running for, name):"
        ps -Aro pcpu,etime,comm 2> /dev/null | sed -n 2,8p | awk '{ n = split($0, p, "/"); print $1, $2, (n > 1 ? p[n] : $3) }'
        echo "The log since 5 s before it:"
        within 30 log show --last "$(($1 + 5))" --style compact --predicate 'eventType == logEvent
            AND NOT (subsystem BEGINSWITH "com.apple.xpc") AND (process == "screencapture" OR process == "replayd"
            OR (process == "WindowServer" AND messageType >= 16))' 2>&1 | tail -n 150
    } 2>&1 | sed "s#$HOME#~#g" | cut -c1-200 | sed 's/^/    | /' || true
}
# What makes the picture none of its screen, or nothing.
shows_nothing() {
    local blank other
    blank="$("$work/mac_windows" blank "$1" 2>&1)" || { echo "a picture that can't be read"; return; }
    [ "$blank" = no ] || { echo "a picture of nearly one colour: the window isn't drawn"; return; }
    for other in "$out"/screens/mac-*.png; do
        [ "$other" != "$1" ] && cmp -s "$other" "$1" || continue
        echo "the same picture as $(basename "$other" .png)'s"
        return
    done
}
# The app's window pictured in `file`, tried up to five times, two seconds
# apart, each given 20 seconds. The site's (the dark look): the window alone,
# clear around its corners. The rest: its place on the screen.
# One that shows nothing (shows_nothing) counts as a failed try, and sets
# undrawn when the last is one.
# After two screens in a row without one, each has a single try until one is
# pictured again: with none to be had, the summary still comes within the
# step's 1500 seconds.
picture() {
    undrawn=""
    local file="$1" try tries=5 frame number why="" part began
    [ "$unpictured" -lt 2 ] || tries=1
    for try in $(seq 1 "$tries"); do
        # Gone, `open` would start another, on no fixture.
        kill -0 "$pid" 2> /dev/null || { fault "the app ended before its picture"; return 1; }
        # In front again, should another window have come over it.
        open -a "$app" || true
        if [ "$try" -eq 1 ]; then sleep 1; else sleep 2; fi
        frame="$("$work/mac_windows" "$pid" || true)"
        number="$("$work/mac_windows" "$pid" number || true)"
        rm -f "$file"
        began=$SECONDS
        if [ -z "$frame" ] || [ -z "$number" ]; then
            undrawn=""
            why="no window of the app on the screen"
        else
            if [ "$look" = dark ]; then part=(-o "-l$number"); else part=("-R$frame"); fi
            if why="$(within 20 screencapture -x "${part[@]}" "$file" 2>&1)" && [ -s "$file" ]; then
                undrawn="$(shows_nothing "$file")"
                if [ -z "$undrawn" ]; then
                    echo "$screen: the window at $frame"
                    [ "$try" -eq 1 ] || echo "::warning::$screen: pictured at try $try of $tries"
                    unpictured=0
                    return 0
                fi
                why="$undrawn"
            else
                undrawn=""
                why="no picture of the window at $frame (${why:-screencapture said nothing})"
            fi
        fi
        echo "$screen: try $try of $tries: $why"
        [ "$try" -gt 1 ] || evidence "$((SECONDS - began))"
    done
    rm -f "$file"
    unpictured=$((unpictured + 1))
    fault "$why, after $tries $([ "$tries" -eq 1 ] && echo try || echo tries)"
    return 1
}

# The CPU time the app has used so far, in hundredths of a second.
used() {
    ps -o time= -p "$pid" 2> /dev/null | awk -F: 'NF { s = 0; for (i = 1; i <= NF; i++) s = s * 60 + $i; printf "%d", s * 100 + 0.5 }' || true
}

# Waits until the app is still, and fails if it never is: an app whose main
# thread spins in layout or in SwiftUI's updates (a closed loop in the chat
# column beside an inspector) fails its screen, pictured or not. How long a
# start takes is the computer's business: a busy one takes 35 seconds over
# what a quiet one does in 6, so it is asked each second. Still is 2 of them
# in a row, its window up, with a tenth or less spent working.
#
#   at_rest <least seconds>
at_rest() {
    local least="$1" began=$SECONDS was now spent figures="" still=0 window=""
    was="$(used)"
    while :; do
        sleep 1
        now="$(used)"
        if [ -z "$was" ] || [ -z "$now" ]; then
            fault "ps gave no CPU time for the app (process $pid): whether it came to rest isn't known"
            return 1
        fi
        spent=$((now - was))
        was="$now"
        figures="$figures $spent"
        [ -n "$window" ] || window="$("$work/mac_windows" "$pid" number || true)"
        if [ -n "$window" ] && [ "$spent" -le 10 ]; then still=$((still + 1)); else still=0; fi
        if [ "$still" -ge 2 ] && [ $((SECONDS - began)) -ge "$least" ]; then
            echo "$screen: at rest after $((SECONDS - began)) s (% CPU each second:$figures)"
            return 0
        fi
        if [ $((SECONDS - began)) -ge "$LIMIT" ]; then
            fault "the app never came to rest in $LIMIT s: % CPU in the last seconds $(echo "$figures" | awk '{ for (i = NF > 10 ? NF - 9 : 1; i <= NF; i++) printf "%s ", $i }')$([ -n "$window" ] || echo "(and no window)")"
            return 1
        fi
    done
}

ditto -x -k "$apps/visor_mac.zip" "$work"
app="$(find "$work" -maxdepth 1 -name '*.app' | sed -n 1p)"
[ -n "$app" ] || { echo "$me: no app in visor_mac.zip" >&2; exit 1; }
executable="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist")"
identifier="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")"
codesign --verify --verbose=1 "$app" 2>&1 | tail -2 || true
for place in "$HOME/Library/Application Support/Visor" "$HOME/Library/Application Support/$identifier" "$HOME/.visor" \
    "$HOME/Library/Logs/Visor-server.log"; do
    [ -e "$place" ] || new_places+=("$place")
done
for service in "$identifier" "$identifier.server"; do
    security find-generic-password -s "$service" > /dev/null 2>&1 || new_services+=("$service")
done
# The screen's size and the app's window (tools/ci/mac_windows.swift).
xcrun swiftc -swift-version 6 -O -o "$work/mac_windows" "$(dirname "$0")/mac_windows.swift"
screen_size="$("$work/mac_windows" screen)"
# A narrower screen made 1920 by 1080, which its modes include; said either
# way. juicebox's is 1920 by 1200.
if [ "${screen_size%% *}" -lt 1920 ]; then
    brew install displayplacer > /dev/null 2>&1 || true
    screen_id="$(displayplacer list 2> /dev/null | sed -n 's/^Persistent screen id: //p' | sed -n 1p || true)"
    if [ -z "$screen_id" ] || ! displayplacer "id:$screen_id res:1920x1080 scaling:off origin:(0,0) degree:0" > /dev/null 2>&1; then
        echo "::warning::The Mac's screen stayed as it was (displayplacer)"
    fi
    screen_size="$("$work/mac_windows" screen)"
fi
printf 'macOS %s, a screen %s points\n' "$(sw_vers -productVersion)" "$screen_size" | tee "$out/device.txt"
# No "quit unexpectedly" dialog over the screens after a crash (a crash is
# the screen's failure, and its log says so), as Shireworks' guests have.
defaults write com.apple.CrashReporter DialogType -string none

status=0
mkdir -p "$out/screens" "$out/logs"
# Scroll bars always shown, as Automatic has them on a Mac with a mouse (a
# VM) and not on one with no pointing device (juicebox); a screen may ask
# for overlay ones (`<screen>-overlay`: the same screen with scroll bars only
# while scrolling, as a Mac with a trackpad has them). The Mac's own setting
# is put back at the end.
scrollbars="$(defaults read -g AppleShowScrollBars 2> /dev/null || true)"
scrollbars_back() {
    if [ -n "$scrollbars" ]; then defaults write -g AppleShowScrollBars "$scrollbars"; else defaults delete -g AppleShowScrollBars 2> /dev/null || true; fi
}
echo "The Mac's scroll bars: ${scrollbars:-unset (Automatic)}; always shown here"
scrollbars_set=1
defaults write -g AppleShowScrollBars Always
for screen in $SCREENS; do
    echo "::group::$screen"
    width=()
    look=light
    case "$screen" in
        *-overlay) defaults write -g AppleShowScrollBars WhenScrolling; fixture="${screen%-overlay}" ;;
        *-dark) look=dark; fixture="${screen%-dark}" ;;
        *-[0-9][0-9][0-9]) fixture="${screen%-*}"; width=(-visor.fixture.width "${screen##*-}") ;;
        *) fixture="$screen" ;;
    esac
    # Each launch a first one, whatever the one before did (a crash left
    # its windows to be restored: Settings over every screen after it).
    rm -rf "$HOME/Library/Saved Application State/$identifier.savedState"
    defaults delete "$identifier" > /dev/null 2>&1 || true
    # Opened as apps are, so it comes to the front with its window key, on
    # the fixture, with no windows restored from the run before, and a text
    # field's caret held lit rather than blinking (AppKit's blink periods,
    # in milliseconds): a picture caught it lit or not from run to run
    # (visor#244). Its driver off (ISO_DRIVER=none): the app is built with
    # Isomer's (--config=drive, as the iPhone's is in the same build), but
    # nothing here drives it. Left on, it dials a hub that isn't there once
    # a second, and before each dial it reads the whole window through
    # accessibility, every menu opened: 50% of the runner's CPU on the
    # settings screen, 33% on commands (0.63's release run).
    open -n --env ISO_DRIVER=none --stdout "$out/logs/$screen.log" --stderr "$out/logs/$screen.log" "$app" --args \
        -visor.fixture snapshot -visor.fixture.screen "$fixture" -visor.fixture.appearance "$look" ${width[@]+"${width[@]}"} \
        -ApplePersistenceIgnoreState YES \
        -NSTextInsertionPointBlinkPeriodOn 100000000 -NSTextInsertionPointBlinkPeriodOff 0.001
    pid=""
    for _ in $(seq 1 30); do
        pid="$(pgrep -n -f "$app/Contents/MacOS/$executable" || true)"
        [ -z "$pid" ] || break
        sleep 1
    done
    if [ -z "$pid" ]; then
        fault "the app did not start"
        status=1
        echo "::endgroup::"
        continue
    fi
    # The search's matches in messages come a while after the rest.
    least=5
    [ "$screen" != search ] || least=24
    at_rest "$least" || status=1
    # The driver said nothing: it was off, so the CPU above is the app's own.
    if grep -q '^\[iso\] driver' "$out/logs/$screen.log" 2> /dev/null; then
        fault "Isomer's driver dialled out (ISO_DRIVER=none didn't reach the app)"
        status=1
    fi
    picture "$out/screens/mac-$screen.png" || status=1
    kill "$pid" 2> /dev/null || true
    for _ in $(seq 1 10); do
        kill -0 "$pid" 2> /dev/null || break
        sleep 1
    done
    kill -9 "$pid" 2> /dev/null || true
    pid=""
    case "$screen" in
        *-overlay) defaults write -g AppleShowScrollBars Always ;;
    esac
    echo "::endgroup::"
    [ -z "$undrawn" ] || { echo "::error::Stopped at $screen: $undrawn. The screens after it weren't tried."; break; }
done
# Settings, clicked: the app from the same build, its driver on, with its data
# in a home of its own (the launcher's, removed at the end).
screen="the Mac's Settings, clicked"
echo "::group::$screen"
clicked="/tmp/isomer-mac-home-$identifier"
"$ROOT/tools/ci/git_auth.sh"
if (cd "$ROOT" && "${PROOF_BAZEL:-bazel}" test --test_output=all --test_env=ISOMER_MAC_APP="$app" \
    //tests/feature_map_tests:mac_settings_test) > "$out/logs/mac-settings.log" 2>&1; then
    tail -n 5 "$out/logs/mac-settings.log"
else
    tail -n 80 "$out/logs/mac-settings.log"
    tail -n 40 "$clicked/app.log" 2> /dev/null || true
    fault "the test failed (logs/mac-settings.log)"
    status=1
fi
echo "::endgroup::"
count="$(find "$out/screens" -name 'mac-*.png' | wc -l | tr -d ' ')"
echo "$count Mac screens"
[ "$count" -gt 0 ] || status=1
if [ ${#faults[@]} -gt 0 ]; then
    echo "::error::The Mac's proof failed, ${#faults[@]} fault(s):"
    printf '  %s\n' "${faults[@]}"
fi
finished=1
exit "$status"
