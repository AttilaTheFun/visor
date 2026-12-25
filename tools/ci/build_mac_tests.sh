#!/bin/bash
# The tests that need a Mac, built for an Apple silicon Mac, in the checkout
# (CI's test job, on one of GitHub's `xcode-27` Macs, with Bazel's settings
# from tools/ci/ci_bazel.sh; or on Linux with --config=apple_on_linux):
# the .xctest bundles under tests/ (macos_unit_test: the server's Apple
# side, the client, its views, SSH), each rules_apple's .zip of its bundle
# at its package's path (what the Mac's `xcrun xctest` runs:
# tools/ci/mac_tests_run.sh), and tests.txt naming them, in one archive,
# for a Mac to run without Bazel or the tree. A bundle is
# whole: what its tests need is in its Resources (the agent host the
# server's tests run), and its run paths reach the installed Xcode's.
#
#   tools/ci/build_mac_tests.sh <archive.tar.gz> [bazel options…]
#
# Bazel's log goes to standard error.
set -euo pipefail
archive="${1:?usage: tools/ci/build_mac_tests.sh <archive.tar.gz> [bazel options…]}"
shift
# Not the manual ones (the server's Apple system's, run by hand on a Mac).
targets="$(bazel query 'kind(macos_unit_test, //tests/...) except attr(tags, "\bmanual\b", //tests/...)' 2> /dev/null)"
[ -n "$targets" ] || { echo "build_mac_tests.sh: no macos_unit_test under //tests" >&2; exit 1; }
# shellcheck disable=SC2086 # one target a word
bazel build --keep_going "$@" --macos_cpus=arm64 $targets
root="$(bazel info "$@" execution_root)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
# Each test's bundle: the .zip among its files (rules_apple's test rule
# gives its bundle's archive with its runner).
bazel cquery "$@" --macos_cpus=arm64 "set($targets)" --output=starlark \
    --starlark:expr='str(target.label) + " " + " ".join([f.path for f in target.files.to_list() if f.path.endswith(".zip")])' \
    2> /dev/null > "$stage/bundles"
mkdir "$stage/tests"
while read -r label path rest; do
    [ -n "$path" ] || { echo "build_mac_tests.sh: no bundle .zip for $label" >&2; exit 1; }
    name="${label#@@//}"
    name="${name#//}"
    name="${name/://}"
    mkdir -p "$stage/tests/$(dirname "$name")"
    cp -L "$root/$path" "$stage/tests/$name.zip"
    echo "$name" >> "$stage/tests/tests.txt"
done < "$stage/bundles"
mkdir -p "$(dirname "$archive")"
tar -czf "$archive" -C "$stage/tests" .
cat "$stage/tests/tests.txt" >&2
