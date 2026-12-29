#!/bin/bash
# Visor's toolchain image (tools/containers/visor-agent/Dockerfile's build
# target), built with buildah in a Linux container (arm64, as the containers
# that run it) and written as an OCI archive. It signs in nowhere and pushes
# nothing. release.yml names the image's digest (VISOR_AGENT_IMAGE) and the
# archive's SHA-256 (VISOR_AGENT_ARCHIVE), both printed here; the archive goes
# to Nimbus' served files, and the next release's run pushes it to
# ghcr.io/attilathefun/visor-agent as it is, so the digest is the same there.
#
#   tools/containers/build_agent_image.sh <out.tar>
#
# The image is of this checkout's commit (or VISOR_REF), which its build
# fetches from GitHub, so it must have been pushed. Its labels say so:
# org.opencontainers.image.revision, the commit, and .version, the release
# before it and the commit (0.105.1-1a2b3c4).
#
# On a base of your own instead of the public ones (the `based` target;
# docs/containers.md, Another image), an image to keep to yourself:
# VISOR_AGENT_BASE, the base by its digest; VISOR_BAZEL_OUTPUT, where Bazel
# keeps its output in it, a folder for that base alone; VISOR_BASE_CHECK, a
# command run last in the image, which fails the build when it fails.
#
# As root, or with sudo; in a Nimbus lease of CI's image (local/ci), which
# has buildah. Elsewhere buildah comes from the distribution's packages.
set -euo pipefail
out="${1:?usage: tools/containers/build_agent_image.sh <out.tar>}"
mkdir -p "$(dirname "$out")"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
[ ! -e "$out" ] || { echo "$(basename "$0"): $out is there already" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
commit="$(git -C "$here" rev-parse "${VISOR_REF:-HEAD}^{commit}")"
previous="$(git -C "$here" describe --tags --abbrev=0 --match 'v[0-9]*' "$commit")"
version="${previous#v}-${commit:0:7}"
image="localhost/visor-agent:$version"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

root_do() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }
# buildah, and netavark, which it asks for even with the host's network (Nimbus' ci image has buildah alone).
if ! command -v buildah > /dev/null || [ ! -x /usr/lib/podman/netavark ]; then
  root_do env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends buildah netavark > /dev/null ||
    { root_do apt-get update -qq > /dev/null &&
      root_do env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends buildah netavark > /dev/null; }
fi
buildah --version

# The kernel's overlay storage (a Nimbus container is a VM, its disk ext4),
# and chroot isolation, which needs no user namespace;
# VISOR_BUILDAH_STORAGE=vfs where overlay can't be had (slower, and every
# layer a whole copy on the disk). The host's network: a machine may reach
# the internet through a proxy on its own loopback, which a network of the
# build's own wouldn't see (the proxy's variables go in by default).
storage="${VISOR_BUILDAH_STORAGE:-overlay}"
target=(--target build)
if [ -n "${VISOR_AGENT_BASE:-}" ]; then
  case "$VISOR_AGENT_BASE" in *@sha256:*) ;; *) echo "$(basename "$0"): VISOR_AGENT_BASE names an image by its digest (…@sha256:…)" >&2; exit 1 ;; esac
  target=(--target based --build-arg BASE_IMAGE="$VISOR_AGENT_BASE"
    --build-arg BAZEL_OUTPUT="${VISOR_BAZEL_OUTPUT:?a folder for this base alone, as /var/cache/bazel/<its name>}"
    --build-arg BASE_CHECK="${VISOR_BASE_CHECK:-}" --label org.opencontainers.image.base.digest="${VISOR_AGENT_BASE##*@}")
fi
root_do buildah --storage-driver "$storage" build --isolation chroot --network host --layers "${target[@]}" \
  --build-arg VISOR_REF="$commit" --build-arg TARGETARCH=arm64 --platform linux/arm64 \
  --label org.opencontainers.image.revision="$commit" --label org.opencontainers.image.version="$version" \
  --tag "$image" --file "$here/visor-agent/Dockerfile" "$here/visor-agent"
root_do buildah --storage-driver "$storage" push --digestfile "$work/digest" "$image" "oci-archive:$out:$version"
echo "$out: Visor's agent image $version, of $commit"
echo "image digest: $(cat "$work/digest")"
echo "archive sha256: $(sha256sum "$out" | cut -d' ' -f1)"
