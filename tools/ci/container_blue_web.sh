#!/bin/bash
# Blue Visor's web client (the client on Isomer: docs/isomer.md) on Linux
# (CI's blue-web job, GitHub's x86_64 Ubuntu in Swift's image; or a
# container of Visor's agent image): built optimized, its tests
# run, then checked in headless Chromium — the end-to-end test against the
# stand-in server on its three roads, the transcript's layout, and the
# composer typed into. Chromium is the image's when it says where
# ($CHROME), else Playwright's arm64 build at a pinned release (Chrome for
# Testing has no arm64 Linux), fetched for the run.
# Without ffmpeg the end-to-end review keeps its screens and makes no
# recording. Run with `bazel run //tools/ci:container_blue_web`.
#
#   bazel run //tools/ci:container_blue_web -- <review folder> [--build-only | --thread | --site <file>]
#
# --build-only builds the site and runs nothing, neither its tests nor
# Chromium: CI's run until the Mac Studio (Logan, 5 Nov 2026: Visor is
# iOS, macOS and Android for now; the web is kept building, not run).
# --thread builds the site and runs one check, a short one: that what a
# conversation shows stays there (tools/isomer/e2e/thread_check.js).
# --site <file> runs everything, then packs the site as
# tools/isomer/package_site.sh does (with a .nojekyll, no AppleDouble
# files) to <file>, an absolute path: a release's asset, which the site
# (site/, .github/actions/site) puts up at app/. A failed check packs nothing.
#
# The review (tools/isomer/e2e/run.py --review) is written to the folder
# given, in the checkout, for the run's `blue-web-review` artifact. The
# script fails as the first step that fails, after all ran.
set -euo pipefail
ROOT="${BUILD_WORKSPACE_DIRECTORY:-$(cd "$(dirname "$0")/../.." && pwd)}"
REVIEW="$ROOT/${1:?the review folder, in the checkout}"
RUNS=1
PACK=""
case "${2:-}" in
    "") ;;
    --build-only) RUNS=0 ;;
    --thread) RUNS=thread ;;
    --site) PACK="${3:?--site takes the path of the archive}" ;;
    *) echo "usage: container_blue_web.sh <review folder> [--build-only | --thread | --site <file>]" >&2; exit 2 ;;
esac
PLAYWRIGHT="1.64.1"

# On Linux (CI's job, or a container of the agent image): run here,
# Chromium fetched for the run.
if [ "$(uname -s)" != Linux ]; then
    echo "container_blue_web: runs on Linux (CI's blue-web job, or a container of Visor's agent image)" >&2
    exit 2
fi

steps='
root=$1 review=$2 playwright=$3 runs=$4 pack=$5
cd "$root"
failed=0
step() { echo "::group::$1"; shift; "$@" || { echo "::error::failed: $*"; failed=1; }; echo "::endgroup::"; }
if [ "$runs" = 0 ]; then
    step "Build" bazel build -c opt //applications/visor_web:visor_web_site
    exit $failed
fi
# Chromium needs NSS, which images before 0.44 lack.
if ! ldconfig -p | grep libnss3.so > /dev/null; then
    step "NSS" sh -c "apt-get update -qq && apt-get install -y -qq --no-install-recommends libnss3 >/dev/null"
fi
# Chromium from the image when it has one ($CHROME, an executable: no
# download, so CI needs no npm or Playwright egress); else Playwright builds
# it, fetched for the run.
if [ -n "${CHROME:-}" ] && [ -x "$CHROME" ]; then
    chrome="$CHROME"
    echo "Chromium: from the image, $chrome"
else
    export PLAYWRIGHT_BROWSERS_PATH=/var/cache/bazel/ms-playwright
    step "Chromium" npx -y "playwright-core@$playwright" install chromium
    chrome="$(ls -d "$PLAYWRIGHT_BROWSERS_PATH"/chromium-*/chrome-linux*/chrome | tail -1)"
fi
# As root in a container, Chromium runs only without its sandbox.
mkdir -p /tmp/ci-bin
printf "#!/bin/sh\nexec \"%s\" --no-sandbox \"\$@\"\n" "$chrome" > /tmp/ci-bin/chrome
chmod 755 /tmp/ci-bin/chrome
export CHROME=/tmp/ci-bin/chrome
step "Build" bazel build -c opt //applications/visor_web:visor_web_site
[ "$runs" = thread ] || step "Test" bazel test -c opt --test_output=errors //applications/visor_web/...
# The site by its full path: the image makes no bazel-out link in the checkout.
site="$(bazel info -c opt execution_root 2>/dev/null)/$(bazel cquery -c opt --output=files //applications/visor_web:visor_web_site 2>/dev/null)"
step "Thread" node tools/isomer/e2e/thread_check.js "$site"
[ "$runs" = thread ] && exit $failed
step "End to end" python3 tools/isomer/e2e/run.py --review "$review" "$site"
step "Page scripts" sh -c "cd applications/visor_web/page && node --test"
step "Kept in the browser" node tools/isomer/e2e/privacy_check.js "$site"
step "Loading" node tools/isomer/e2e/loading_check.js "$site"
step "Layout" node tools/isomer/e2e/transcript_layout_check.js "$site"
step "Composer" node tools/isomer/e2e/composer_check.js "$site"
if [ -n "$pack" ] && [ "$failed" -eq 0 ]; then
    work="$(mktemp -d)"
    # Never webview.html, the Isomer page for an app that shows a web view: it does as any window around it says.
    cp -RL "$site"/. "$work"/ && chmod -R u+w "$work" && touch "$work/.nojekyll" && rm -f "$work/webview.html"
    # A release says its own version ($VERSION).
    if [ -n "${VERSION:-}" ]; then
        sed -i "s/\"host.appVersion\": \"[^\"]*\"/\"host.appVersion\": \"$VERSION\"/" "$work/main.js"
        grep -q "\"host.appVersion\": \"$VERSION\"" "$work/main.js" || { echo "::error::no version in main.js"; failed=1; }
    fi
    mkdir -p "$(dirname "$pack")"
    step "Packed" tar -czf "$pack" -C "$work" .
    rm -rf "$work"
fi
exit $failed
'

cd "$ROOT"
mkdir -p "$REVIEW"
exec bash -c "$steps" container_blue_web "$ROOT" "$REVIEW" "$PLAYWRIGHT" "$RUNS" "$PACK"
