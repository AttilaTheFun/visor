#!/bin/bash
# What sign_builds.sh signs nothing of: an app built without a release's
# settings, whichever is missing or empty, the iPhone's, Visor.app and Visor
# Disk Utility alike. An app with all of them gets as far as its keys, which
# aren't set here. And what builds.json says of the state's format: Visor.app's
# number, from the code, and nothing of any other.
set -euo pipefail
sign="$PWD/tools/ci/sign_builds.sh"
work="$(mktemp -d "${TEST_TMPDIR:-/tmp}/sign_builds.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# app <package> <bundle id> [<key left out or emptied>[=]]: a package with an
# Info.plist alone. A key by itself is left out; with a "=" it's there, empty.
app() {
    python3 -I - "$@" << 'PY'
import plistlib, sys, zipfile
package, bundle, change = sys.argv[1], sys.argv[2], (sys.argv[3] if len(sys.argv) > 3 else "")
info = {"CFBundleIdentifier": bundle, "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "4", "BuildVariant": "Production",
        "UpdateKitAppGroup": "group.example", "UpdateKitApplicationsBundleIDs": ["com.example.updates"],
        "GitHubSharedClientID": "client", "GitHubSharedKeychainGroup": "TEAM.example", "GitHubSharedLockGroup": "group.example",
        "GitHubSharedKeychainService": "example", "ShireworksRepository": "example/example"}
key = change.rstrip("=")
if key and key not in info:
    sys.exit(f"no such key: {key}")
if change.endswith("="):
    info[key] = [] if isinstance(info[key], list) else ""
elif key:
    del info[key]
path = "Payload/A.app/Info.plist" if package.endswith(".ipa") else "A.app/Contents/Info.plist"
with zipfile.ZipFile(package, "w") as archive:
    archive.writestr(path, plistlib.dumps(info))
PY
}

failed=0
# expect <what> <words its refusal has> <package>
expect() {
    local said
    if said="$("$sign" --out "$work/out" "$3" 2>&1)"; then
        echo "FAILED: $1: signed"; failed=1
    elif ! grep -qF -- "$2" <<< "$said"; then
        echo "FAILED: $1: $said"; failed=1
    else
        echo "ok: $1"
    fi
}
for kind in ipa:com.example.phone zip:com.LoganShire.Visor zip:com.LoganShire.Visor.DiskUtility; do
    package="$work/A.${kind%%:*}"
    app "$package" "${kind#*:}"
    expect "$kind with every setting" "isn't set in the job's environment" "$package"
    for key in UpdateKitAppGroup UpdateKitApplicationsBundleIDs GitHubSharedClientID GitHubSharedKeychainGroup \
               GitHubSharedLockGroup GitHubSharedKeychainService ShireworksRepository; do
        for change in "$key" "$key="; do
            app "$package" "${kind#*:}" "$change"
            expect "$kind, $change" "built without a release's settings: its Info.plist has no $key" "$package"
        done
    done
done

# formatted <root> <bundle id> <platform>: a build's line of builds.json, as
# sign_builds.sh's own functions have release_assets.sh write it.
formatted() {
    ROOT="$1" bash -c '
        . "$(dirname "$1")/release_assets.sh"
        eval "$(sed -n "/^release_asset_state_format()/,/^}/p" "$1")"
        rm -rf "$2" && mkdir "$2" && echo app > "$2/a.zip"
        release_asset_record "$2" a.zip "$3" A "$4" 1.2.3 4 Production c u "" "" > /dev/null && grep file "$2/builds.json"
    ' formatted "$sign" "$work/lines" "$2" "$3" 2> /dev/null
}
number="$(formatted "$PWD" com.LoganShire.Visor macos | sed -n 's/.*,"stateFormat":\([1-9][0-9]*\)}$/\1/p')"
if [ -n "$number" ] && grep -q "public static let current = $number\$" libraries/visor_server/Sources/StateFormat.swift; then
    echo "ok: Visor.app's state format"
else
    echo "FAILED: Visor.app's state format: '$number'"; failed=1
fi
other="$(formatted "$PWD" com.LoganShire.Visor.DiskUtility macos)"
case "$other" in "" | *stateFormat*) echo "FAILED: another app's state format: $other"; failed=1 ;; *) echo "ok: none of another app's" ;; esac
if formatted /nonexistent com.LoganShire.Visor macos; then echo "FAILED: a format that can't be read"; failed=1; else echo "ok: refused where it can't be read"; fi
exit "$failed"
