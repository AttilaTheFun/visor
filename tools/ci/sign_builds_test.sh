#!/bin/bash
# What sign_builds.sh signs nothing of: an app built without a release's
# settings, whichever is missing or empty, the iPhone's, Visor.app and Visor
# Disk Utility alike. An app with all of them gets as far as its keys, which
# aren't set here.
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
exit "$failed"
