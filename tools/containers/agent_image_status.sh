#!/bin/bash
# What ghcr answers an anonymous reader, as every Mac that runs Visor is, for
# an image named by its digest: 200, or 404 where it isn't there. For
# release.yml, which pushes the agent image only where it's missing.
#
#   tools/containers/agent_image_status.sh ghcr.io/<owner>/<name>@sha256:<digest>
set -euo pipefail
image="${1:?usage: tools/containers/agent_image_status.sh ghcr.io/<owner>/<name>@sha256:<digest>}"
name="${image%@*}"
name="${name#ghcr.io/}"
pull="$(curl -fsS --retry 3 "https://ghcr.io/token?scope=repository:$name:pull" |
  python3 -I -c 'import json, sys; print(json.load(sys.stdin)["token"])')"
curl -sS --retry 3 -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $pull" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
  "https://ghcr.io/v2/$name/manifests/${image#*@}"
