#!/bin/bash
# Visor's own Linux programs for the containers it makes: visor-server, which
# is also visor-agent-host (AgentHostCommand) when run by that name, and relay-client,
# agent-proxy's end inside a relayed container (docs/agent-proxy.md), when
# run by that name (both links to it beside it), built for Linux on arm64 and
# linked fully static with Swift's Static Linux SDK (musl): it runs in any
# image, whatever its C library. One program, not three: each static
# program carries its own Swift runtime, Foundation (with ICU's data, about
# 34 MB) and BoringSSL, and a relay-client of its own was 67 MB stripped.
# Visor.app carries the folder in Contents/Resources/Linux, and every
# container has it read-only at /opt/visor/bin.
#
# And agent-wrapper (agent_protocol's, at the version Package.resolved pins,
# 0.6.0), each Sessions container session's agent (docs/containers.md), a
# static program of its own (about 70 MB stripped): agent_protocol 0.6.0
# makes it only an executable (its AgentWrapper module is no library
# product, and its main is top-level code), so visor-server can't run it
# by a name. It's built as a product of Visor's package, sharing the
# dependencies' build. Once agent_protocol exports its wrapper's main, it
# can be a link too.
#
# And box-start (applications/box_start), which the engine runs in the
# containers' VM: a small static C program. Here it only says its usage:
# what it does is for that VM's own root.
#
#   tools/linux_programs.sh <folder>
#
# On Linux with Swift 6.4.0 (Visor's agent image, a CI container): the SDK
# is installed the first time, by its checksum (285 MB), and its link needs
# lld, libc++abi and libunwind spelled out. The folder gets the program
# (visor-server, stripped: about 3x smaller, and nothing reads its symbols),
# the visor-agent-host and relay-client links, agent-wrapper (stripped too),
# checked that each runs, and nothing else.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?the folder for the programs}"
me="$(basename "$0")"

[ "$(uname -s)" = Linux ] || { echo "$me: builds on Linux (a container of Visor's agent image)" >&2; exit 1; }
# The Static Linux SDK of the Swift here, pinned: 6.4.0 (Visor's agent image) or 6.4.2 (Nimbus' `ci` image, the
# release job's; its SHA-256 from swift.org's file, 12 Dec 2026). An SDK serves only the Swift it is for.
here="$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | sed -n 1p)"
case "$here" in
    6.4 | 6.4.0) SDK_VERSION="6.4.0" SDK_SHA256="47d2fd89eebfdf9eb4d536b6710414297f755c17926cdebc4742c08982b40a9e" ;;
    6.4.2) SDK_VERSION="6.4.2" SDK_SHA256="3786b179936d9cc9e266dd506bd1654176358d7b25288e243359f4d17cc4dc5a" ;;
    *) echo "$me: no Static Linux SDK pinned for Swift ${here:-?} (6.4.0 or 6.4.2): $(swift --version 2>&1 | sed -n 1p)" >&2; exit 1 ;;
esac
SDK="swift-${SDK_VERSION}-RELEASE_static-linux-0.1.0"
SDK_URL="https://download.swift.org/swift-${SDK_VERSION}-release/static-sdk/swift-${SDK_VERSION}-RELEASE/${SDK}.artifactbundle.tar.gz"
swift sdk list 2>/dev/null | grep -x "$SDK" > /dev/null || swift sdk install "$SDK_URL" --checksum "$SDK_SHA256"

cd "$ROOT"
scratch="${VISOR_LINUX_PROGRAMS_SCRATCH:-$ROOT/.build/linux-programs}"
# gRPC's transport (agent_protocol, VisorDriver) brings NIOSSL, whose
# BoringSSL is C++: compiled against the SDK's libc++ (-stdlib=libc++, not the
# host's GNU headers), and linked with it alone. The libstdc++ the toolchain
# names for C++ targets is a link to the SDK's libc++, first on the library
# path, or the host's would be linked beside it (agent_protocol's
# tools/build_static.sh does the same).
# Where SwiftPM put the SDK: under the home it takes ($HOME, else the
# account's), in .swiftpm or the XDG config folder. A GitHub job's container
# sets HOME to /github/home while SwiftPM may use root's: the search found
# nothing there and, a missing folder failing `find` under pipefail, the job
# ended with no word of why (the 0.61.2 release run, 18 Nov 2026).
sdk_homes=("$HOME" "$(getent passwd "$(id -u)" 2> /dev/null | cut -d: -f6)")
sdk_folders=()
for home in "${sdk_homes[@]}"; do
    [ -n "$home" ] || continue
    for folder in "$home/.swiftpm/swift-sdks" "${XDG_CONFIG_HOME:-$home/.config}/swiftpm/swift-sdks"; do
        [ -d "$folder" ] && sdk_folders+=("$folder")
    done
done
libcxx=""
[ "${#sdk_folders[@]}" -eq 0 ] \
    || libcxx="$(find "${sdk_folders[@]}" -path "*${SDK}*" -path "*musl*/aarch64/usr/lib/libc++.a" 2> /dev/null | sed -n 1p || true)"
[ -n "$libcxx" ] || { echo "$me: no libc++.a for aarch64 in the static SDK (looked in: ${sdk_folders[*]:-no SDK folder under ${sdk_homes[*]}})" >&2; exit 1; }
# Its headers named too: clang takes those beside itself first (Ubuntu's
# libc++-dev puts some there), which don't know musl.
headers="$(dirname "$(dirname "$libcxx")")/include/c++/v1"
[ -f "$headers/locale" ] || { echo "$me: no C++ headers in the static SDK at $headers" >&2; exit 1; }
shim="$scratch-libstdcxx"
mkdir -p "$shim"
ln -sf "$libcxx" "$shim/libstdc++.a"
swift build -c release --swift-sdk aarch64-swift-linux-musl \
    -Xcxx -stdlib=libc++ -Xcxx -nostdinc++ -Xcxx -isystem -Xcxx "$headers" -Xlinker -L"$shim" \
    -Xswiftc -use-ld=lld -Xlinker -lc++abi -Xlinker -lunwind \
    --scratch-path "$scratch" --product visor-server
swift build -c release --swift-sdk aarch64-swift-linux-musl \
    -Xcxx -stdlib=libc++ -Xcxx -nostdinc++ -Xcxx -isystem -Xcxx "$headers" -Xlinker -L"$shim" \
    -Xswiftc -use-ld=lld -Xlinker -lc++abi -Xlinker -lunwind \
    --scratch-path "$scratch" --product agent-wrapper
bin="$(swift build -c release --swift-sdk aarch64-swift-linux-musl \
    -Xcxx -stdlib=libc++ -Xcxx -nostdinc++ -Xcxx -isystem -Xcxx "$headers" -Xlinker -L"$shim" \
    --scratch-path "$scratch" --show-bin-path)"

# C, with nothing of Swift's: SwiftPM would link it with the system's libraries.
sysroot="${libcxx%/usr/lib/libc++.a}"
clang --target=aarch64-swift-linux-musl --sysroot="$sysroot" -resource-dir "$sysroot/usr/lib/swift/clang" -static -fuse-ld=lld \
    -Os -Wall -Wextra -Werror applications/box_start/box_start.c -o "$bin/box-start"

readelf="$(command -v readelf || command -v llvm-readelf)" || { echo "$me: no readelf or llvm-readelf" >&2; exit 1; }
mkdir -p "$OUT"
rm -f "$OUT/visor-server" "$OUT/visor-agent-host" "$OUT/relay-client" "$OUT/agent-wrapper" "$OUT/box-start"
for program in visor-server agent-wrapper box-start; do
    cp "$bin/$program" "$OUT/$program"
    if command -v llvm-strip > /dev/null; then llvm-strip "$OUT/$program"; else strip "$OUT/$program"; fi
    chmod 755 "$OUT/$program"
    # Static.
    ! ldd "$OUT/$program" > /dev/null 2>&1 || { echo "$me: $OUT/$program is linked dynamically" >&2; exit 1; }
    # No part of it both writable and executable, as GNU ld makes of Swift's
    # metadata beside the code; lld keeps them apart.
    segments="$("$readelf" -lW "$OUT/$program")" && grep -q "^ *LOAD " <<< "$segments" \
        || { echo "$me: $readelf read no segments of $OUT/$program" >&2; exit 1; }
    ! grep -E "^ *(LOAD|GNU_STACK) .* RWE " <<< "$segments" >&2 || { echo "$me: $OUT/$program has memory both writable and executable" >&2; exit 1; }
done
ln -s visor-server "$OUT/visor-agent-host"
ln -s visor-server "$OUT/relay-client"

# Each name answers.
"$OUT/visor-agent-host" --version > /dev/null || { echo "$me: visor-agent-host does not run" >&2; exit 1; }
# mcp-headers, with no wrapper to ask (no AGENT_MCP_SOCKET), says why.
answer="$(env -u AGENT_MCP_SOCKET "$OUT/visor-agent-host" mcp-headers 2>&1 || true)"
case "$answer" in *'AGENT_MCP_SOCKET'*) ;; *) echo "$me: visor-agent-host mcp-headers answered: $answer" >&2; exit 1 ;; esac
# codex-refresh is known to it (it was not, 0.91.1 to 0.107.1): with no
# Codex folder named, it says so.
answer="$(env -u CODEX_HOME "$OUT/visor-agent-host" codex-refresh 2>&1 || true)"
case "$answer" in *'CODEX_HOME'*) ;; *) echo "$me: visor-agent-host codex-refresh answered: $answer" >&2; exit 1 ;; esac
# relay-client's usage, without the container it's for (no network set up):
# read whole before it is looked at, as grep -q, gone at its first match,
# can leave the program writing to a closed pipe (status 141, 2 runs in 100).
usage="$("$OUT/relay-client" help)" || { echo "$me: relay-client does not run" >&2; exit 1; }
grep -q "^Usage: relay-client run" <<< "$usage" || { echo "$me: relay-client answered: $usage" >&2; exit 1; }
grep -q -- "--forward <port>=<socket>" <<< "$usage" || { echo "$me: relay-client has no --forward: $usage" >&2; exit 1; }
# agent-wrapper's usage: 0.6.0 has no --help or --version, so --help is an
# unknown flag, answered with the usage and status 2, and nothing started.
status=0
wrapper="$("$OUT/agent-wrapper" --help 2>&1)" || status=$?
[ "$status" -eq 2 ] && grep -q "^Usage: agent-wrapper" <<< "$wrapper" \
    || { echo "$me: agent-wrapper does not run (status $status): $wrapper" >&2; exit 1; }
status=0
box="$("$OUT/box-start" 2>&1)" || status=$?
[ "$status" -eq 2 ] && grep -q "^Usage: box-start" <<< "$box" || { echo "$me: box-start does not run (status $status): $box" >&2; exit 1; }
ls -l "$OUT"
