#!/bin/bash
# A proposal job's version, before its builds are made (AGENTS.md, on
# versions): the committed version, exactly (MAJOR.MINOR.N, N from 1: the
# first Info.plist's CFBundleShortVersionString, which
# //tools/ci/bump_version --check holds equal to every other place). A
# release builds what's committed, so the tag's MODULE.bazel says its own
# version. Refused, before anything is built, when that version is already
# a published release's or a tag's at another commit (not a draft's: a
# proposal again at an unpublished version replaces its draft): the line
# moves on (`bazel run
# //tools/ci/bump_version -- <MAJOR.MINOR.N+1>`) in a commit of its own
# first. A proposal run again on the same commit keeps its version. Every
# Info.plist given must say it. What makes each build its own is its build
# number: CFBundleVersion is stamped with the run's number
# (GITHUB_RUN_NUMBER, which only grows), in the checkout, never committed,
# so a proposal again at the same version (run again, or at a later commit
# while its version is unpublished) is a newer build to Applications, which
# tells builds by version and build number.
#
#   tools/ci/version_from_tags.sh <Info.plist>…
#
# From the job's environment: GH_TOKEN, the job's, GITHUB_REPOSITORY, GITHUB_SHA and GITHUB_RUN_NUMBER. bash, awk and
# gh (gh_ready.sh, beside this file).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fail() { echo "version_from_tags: $*" >&2; exit 1; }

[ $# -ge 1 ] || fail "usage: tools/ci/version_from_tags.sh <Info.plist>…"
repo="${GITHUB_REPOSITORY:?}"
commit="${GITHUB_SHA:?}"
run="${GITHUB_RUN_NUMBER:?}"
printf '%s' "$run" | grep -E '^[1-9][0-9]*$' > /dev/null || fail "GITHUB_RUN_NUMBER, \"$run\", isn't a number"
: "${GH_TOKEN:?GH_TOKEN, the job token with contents: write}"

# An Info.plist's CFBundleShortVersionString: the first <string> after its key.
plist_version() {
  awk 'BEGIN { key = "<key>CFBundleShortVersionString</key>" }
    !found && (at = index($0, key)) { found = 1; $0 = substr($0, at + length(key)) }
    found && match($0, /<string>[^<]*<\/string>/) { print substr($0, RSTART + 8, RLENGTH - 17); exit }' "$1"
}

version="$(plist_version "$1")"
printf '%s' "$version" | grep -E '^[0-9]+\.[0-9]+\.[1-9][0-9]*$' > /dev/null \
  || fail "the committed version, \"$version\", isn't MAJOR.MINOR.N with N from 1 (bazel run //tools/ci/bump_version -- --check)"
for plist in "$@"; do
  [ "$(plist_version "$plist")" = "$version" ] || fail "$plist says $(plist_version "$plist"), not $version (bazel run //tools/ci/bump_version -- --check)"
done

# shellcheck source=tools/ci/gh_ready.sh
. "$ROOT/tools/ci/gh_ready.sh"
# Apart, so a failed API call fails the script: every published release's
# tag and commit (drafts left out), and every tag's name and commit, a line
# each.
releases="$(gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[] | select(.draft | not) | "\(.tag_name)\t\(.target_commitish)"')"
tags="$(gh api --paginate "repos/$repo/tags?per_page=100" --jq '.[] | "\(.name)\t\(.commit.sha)"')"
elsewhere="$(printf '%s\n%s\n' "$releases" "$tags" | awk -F'\t' -v tag="v$version" -v commit="$commit" '$1 == tag && $2 != commit { print $2; exit }')"
[ -z "$elsewhere" ] || fail "v$version is already released or tagged at $elsewhere, not $commit: move the line on first (bazel run //tools/ci/bump_version -- <the next MAJOR.MINOR.N>), in a commit of its own"
# Each plist's CFBundleVersion: the run's number.
for plist in "$@"; do
  awk -v build="$run" 'BEGIN { key = "<key>CFBundleVersion</key>" }
    !found && (at = index($0, key)) { found = 1 }
    found && !done && match($0, /<string>[^<]*<\/string>/) { done = 1; $0 = substr($0, 1, RSTART - 1) "<string>" build "</string>" substr($0, RSTART + RLENGTH) }
    { print }
    END { exit done ? 0 : 1 }' "$plist" > "$plist.stamped" || fail "$plist has no CFBundleVersion to stamp"
  mv "$plist.stamped" "$plist"
done
echo "version_from_tags: $version, as committed, build $run, for $commit"
