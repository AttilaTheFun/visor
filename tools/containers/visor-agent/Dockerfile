# Visor's images, three targets of one file, the last two built by
# tools/containers/build_agent_image.sh:
#
# - runtime: ghcr.io/attilathefun/visor:<version>, :<MAJOR.MINOR> and
#   :latest, the image a Visor server of 0.44 to 0.49 made a session's
#   container from (sessions in containers of their own were removed in
#   0.50). What an agent works with and nothing to build with: Ubuntu,
#   Claude Code, Codex, Node, git, ssh, tmux, ripgrep, Python, and
#   Visor's own Linux programs (visor-server, visor-agent-host, this
#   image's commit's), for anyone running it on its own.
# - build (the last, so the default): ghcr.io/attilathefun/visor-agent, the
#   same with the toolchains: Swift 6.4.0 (which Bazel's Swift package rules
#   ask for on Linux; rules_applecross brings its own, 6.4.2, for the Apple
#   apps), Bazel (bazelisk), clang and lld, what Isomer's Linux apps link
#   (SDL, GL, GTK, WebKitGTK), NSS for headless Chromium, x86_64 glibc for
#   Android's tools; and OpenRouter's Ori (ori/README.md). CI's containers
#   and the co-tenant run it; it moves to
#   Shireworks' registry as visor-build once that is there.
# - based: an agent image on a base of your own, never published.
# No Xcode: Apple apps build with rules_applecross from the SDK archive a
# Shireworks server serves, and Android's x86_64 build tools run under
# Rosetta on an arm64 Mac. No sign-in is ever in the image: a Visor server
# running in a container of it (the co-tenant, Shireworks' primary
# container) gives its agents theirs from its data folder
# (agents/<kind>.env), as on any computer.

# The Swift programs below are built with the Swift runtime and Foundation
# linked in (--static-swift-stdlib; SwiftPM's native build system, as its
# newer one leaves CoreFoundation out of that link in 6.4.0), so the runtime
# image needs no toolchain: only libcurl, which FoundationNetworking opens.

# Claude Code at a version of its own, so an image says what it carries: an
# agent driven through agent-wrapper doesn't update itself, so it's the
# version every container session runs until the next image. Raise it here
# (or with --build-arg) and rebuild; it's every target's.
ARG CLAUDE_CODE_VERSION=2.1.356
# The image the `based` target starts from (below).
ARG BASE_IMAGE=docker.io/library/ubuntu:26.04

# Visor's own server and the agents' host (visor-server, visor-agent-host),
# for a container that runs a Visor server of its own,
# built from the commit the image is published for (VISOR_REF: CI's, else
# main) in a stage of their own; only the two programs come over.
FROM docker.io/library/swift:6.4.0-noble AS visor
ARG VISOR_REF=main
RUN git init -q /src && cd /src \
 && git fetch -q --depth 1 https://github.com/AttilaTheFun/visor "$VISOR_REF" && git checkout -q FETCH_HEAD \
 && swift build -c release --build-system native --static-swift-stdlib --product visor-server \
 && swift build -c release --build-system native --static-swift-stdlib --product visor-agent-host \
 && bin="$(swift build -c release --build-system native --static-swift-stdlib --show-bin-path)" \
 && install -m 755 "$bin/visor-server" "$bin/visor-agent-host" /usr/local/bin/

# The runtime image: ghcr.io/attilathefun/visor.
FROM docker.io/library/ubuntu:24.04 AS runtime
LABEL org.opencontainers.image.source="https://github.com/AttilaTheFun/visor"
LABEL org.opencontainers.image.description="Visor's image: the Linux a session's agent runs in, in a container, with Claude Code and Codex."
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git openssh-client tmux python3 unzip zip less procps ripgrep bubblewrap tini \
      jq rsync file xz-utils \
      libcurl4t64 libstdc++6 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=docker.io/library/node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/node
COPY --from=docker.io/library/node:22-bookworm-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
# Claude Code at the version named at the top.
ARG CLAUDE_CODE_VERSION
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" @openai/codex && npm cache clean --force
ARG TARGETARCH
# GitHub's CLI, pinned and checked like bazelisk: CI's scripts (a draft
# release, a run's artifacts) and the agents' own use.
ARG GH_VERSION=2.103.3
RUN case "${TARGETARCH:-arm64}" in \
      arm64) sum=ee32df2323c8847f5fac6cb6b4b69ca75828e9329a8f22f677021f7b3306ce63 ;; \
      amd64) sum=4c806978ffce1cec70853302a56d70ac6da4f19bae7adca4e1a8ab00633dd91d ;; \
      *) echo "no gh for ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /tmp/gh.tar.gz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}.tar.gz" \
 && echo "$sum  /tmp/gh.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/gh.tar.gz -C /tmp \
 && install -m 755 "/tmp/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}/bin/gh" /usr/local/bin/gh \
 && rm -rf /tmp/gh.tar.gz "/tmp/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}"
COPY --from=visor /usr/local/bin/visor-server /usr/local/bin/visor-agent-host /usr/local/bin/
RUN git config --system --add safe.directory '*'
# Visor's programs (/opt/visor/bin, mounted from the app) and its tools
# (/opt/visor, from the server) before the image's own.
ENV PATH=/opt/visor/bin:/opt/visor:$PATH
ENV IS_SANDBOX=1
ENTRYPOINT ["/usr/bin/tini", "--"]

# OpenRouter's Ori, for the build image: its release's program by its
# SHA-256, downloaded and unpacked, with its license and notice (ori/). The
# version and both sums are raised together, here.
FROM docker.io/library/ubuntu:24.04 AS ori
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl && rm -rf /var/lib/apt/lists/*
ARG TARGETARCH
ARG ORI_RELEASE=cli-0.20.5-7dddde5b
ARG ORI_GZ_SHA256=01b77d6c37cae4c6850f197aae662ccf02220a1f3e305924194ffe3a26a9d866
ARG ORI_SHA256=28f4f8f0d36c28953177f87e59a42bd34deac9f6fe79902eedf72193203eba2e
RUN [ "${TARGETARCH:-arm64}" = arm64 ] || { echo "no ori for ${TARGETARCH}" >&2; exit 1; }; \
    curl -fsSL -o /tmp/ori.gz "https://github.com/OpenRouterLabs/ori-releases/releases/download/${ORI_RELEASE}/ori-linux-arm64.gz" \
 && echo "$ORI_GZ_SHA256  /tmp/ori.gz" | sha256sum -c - \
 && gunzip /tmp/ori.gz \
 && echo "$ORI_SHA256  /tmp/ori" | sha256sum -c - \
 && install -D -m 755 /tmp/ori /ori/usr/local/bin/ori
COPY ori/ /ori/usr/share/doc/ori/

# An agent image on a base of your own (tools/containers/build_agent_image.sh
# with VISOR_AGENT_BASE; docs/containers.md, Another image): what agents need
# beside a toolchain the base brings, so agents and CI can stand on the same
# one and share a build cache. It changes nothing of the base's: no package
# of it is upgraded, its system bazelrc is added to, and nothing that
# compiles or links is put before its own on PATH. The base brings
# Node 22 or later with npm, git, and whatever is built with; Visor's own
# programs are the app's, shared in at /opt/visor/bin.
FROM ${BASE_IMAGE} AS based
LABEL org.opencontainers.image.title="visor-agent"
LABEL org.opencontainers.image.description="Visor's agent image on a base of its owner's."
USER root
RUN apt-get update \
 && apt-get install -y --no-upgrade --no-install-recommends ca-certificates tmux ripgrep bubblewrap tini \
 && rm -rf /var/lib/apt/lists/*
# Beside the base's Node, wherever that is: on PATH here.
ENV npm_config_prefix=/usr/local
ARG CLAUDE_CODE_VERSION
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" @openai/codex && npm cache clean --force
COPY --from=ori /ori/ /
ENV ORI_TELEMETRY=0 \
    ORI_DISABLE_UPDATES=1 \
    ORI_NO_UPDATE_CHECK=1
# Bazel's output on the container's own disk, as in the build image below. A
# folder for this base: what was built on another isn't good here.
ARG BAZEL_OUTPUT=/var/cache/bazel
RUN printf '%s\n' "startup --output_user_root=${BAZEL_OUTPUT}" 'build --experimental_convenience_symlinks=ignore' >> /etc/bazel.bazelrc
ENV XDG_CACHE_HOME=/var/cache/bazel/xdg \
    BAZELISK_HOME=/var/cache/bazel/bazelisk \
    npm_config_cache=/var/cache/bazel/npm \
    GRADLE_USER_HOME=/var/cache/bazel/gradle
RUN git config --system --add safe.directory '*'
ENV PATH=/opt/visor/bin:/opt/visor:$PATH
ENV IS_SANDBOX=1
ENTRYPOINT ["/usr/bin/tini", "--"]
# The base's own check that nothing of it changed, if it has one: a command.
ARG BASE_CHECK=
RUN if [ -n "$BASE_CHECK" ]; then sh -c "$BASE_CHECK"; else echo "no check of the base asked for"; fi

# The build image: ghcr.io/attilathefun/visor-agent.

FROM docker.io/library/swift:6.4.0-noble AS build
# libnss3: headless Chromium's (blue's web checks, tools/ci/container_blue_web.sh).
# The repository the image is published from: GitHub's registry links the
# package to it, which lets the repository's own CI token push it.
LABEL org.opencontainers.image.source="https://github.com/AttilaTheFun/visor"
LABEL org.opencontainers.image.description="Visor's agent image: the Linux a session's agent runs in, in a container."
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git openssh-client tmux python3 unzip zip less procps ripgrep bubblewrap tini \
      jq rsync file xz-utils \
      libxml2 libgcc-13-dev lld clang pkg-config \
      libsdl2-dev libsdl2-ttf-dev libcurl4-openssl-dev libgl-dev libegl-dev libglvnd-dev libsqlite3-dev libgtk-3-dev libwebkit2gtk-4.1-dev \
      libnss3 \
 && rm -rf /var/lib/apt/lists/*
# On arm64, x86_64 glibc beside the system's own: Google's Linux Android SDK
# and NDK tools are x86_64 programs, run under Rosetta (the container's
# lease asks for it).
RUN if [ "${TARGETARCH:-arm64}" = arm64 ]; then \
      dpkg --add-architecture amd64 \
   && sed -i 's/^Types: deb$/Types: deb\nArchitectures: arm64/' /etc/apt/sources.list.d/ubuntu.sources \
   && printf '%s\n' 'Types: deb' 'URIs: http://archive.ubuntu.com/ubuntu/' 'Suites: noble noble-updates' 'Components: main' 'Architectures: amd64' 'Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg' '' \
        'Types: deb' 'URIs: http://security.ubuntu.com/ubuntu/' 'Suites: noble-security' 'Components: main' 'Architectures: amd64' 'Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg' > /etc/apt/sources.list.d/ubuntu-amd64.sources \
   && apt-get update \
   && apt-get install -y --no-install-recommends libc6:amd64 libstdc++6:amd64 zlib1g:amd64 \
   && rm -rf /var/lib/apt/lists/*; \
    fi
# Isomer's Linux builds compile their C with clang.
ENV CC=clang CXX=clang++
# Node 22, from Node's own image.
COPY --from=docker.io/library/node:22-bookworm-slim /usr/local/bin/node /usr/local/bin/node
COPY --from=docker.io/library/node:22-bookworm-slim /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
# Bazel through bazelisk, which fetches the version a workspace asks for.
ARG BAZELISK_VERSION=v1.30.0
RUN case "${TARGETARCH:-arm64}" in \
      arm64) sum=b2bcc040c213b44586b121bda6d983c35df121b917c3a7a66fb16f2fa0df1a4f ;; \
      amd64) sum=a248ae2b2b62b5baebb748f6fba7203bff1a27e5d01b55399a8406744cb539e8 ;; \
      *) echo "no bazelisk for ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /usr/local/bin/bazelisk "https://github.com/bazelbuild/bazelisk/releases/download/${BAZELISK_VERSION}/bazelisk-linux-${TARGETARCH:-arm64}" \
 && echo "$sum  /usr/local/bin/bazelisk" | sha256sum -c - \
 && chmod 755 /usr/local/bin/bazelisk && ln -s bazelisk /usr/local/bin/bazel
# Bazel in a mounted repository: its output on the container's own disk (a
# Mac holds a file handle for every file a container opens through a
# mount, and one output tree there ran a Mac out of them), and none of its
# convenience links in the repository, where they would replace the Mac's
# own builds' links with ones to paths only the container has.
RUN printf '%s\n' 'startup --output_user_root=/var/cache/bazel' 'build --experimental_convenience_symlinks=ignore' > /etc/bazel.bazelrc
# Every other build cache beside Bazel's output, on the cache volume, not in
# the home: in Shireworks' primary container the home is a folder of the
# Mac's, backed up with the agents' sign-ins and sessions (docs/server-proxy.md),
# and a build must never fill it. bazelisk's downloads, SwiftPM's and every
# XDG cache, npm's, Gradle's.
ENV XDG_CACHE_HOME=/var/cache/bazel/xdg \
    BAZELISK_HOME=/var/cache/bazel/bazelisk \
    npm_config_cache=/var/cache/bazel/npm \
    GRADLE_USER_HOME=/var/cache/bazel/gradle
# GitHub's CLI, pinned and checked like bazelisk: CI's scripts (a draft
# release, a run's artifacts) and the agents' own use.
ARG GH_VERSION=2.103.3
RUN case "${TARGETARCH:-arm64}" in \
      arm64) sum=ee32df2323c8847f5fac6cb6b4b69ca75828e9329a8f22f677021f7b3306ce63 ;; \
      amd64) sum=4c806978ffce1cec70853302a56d70ac6da4f19bae7adca4e1a8ab00633dd91d ;; \
      *) echo "no gh for ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /tmp/gh.tar.gz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}.tar.gz" \
 && echo "$sum  /tmp/gh.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/gh.tar.gz -C /tmp \
 && install -m 755 "/tmp/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}/bin/gh" /usr/local/bin/gh \
 && rm -rf /tmp/gh.tar.gz "/tmp/gh_${GH_VERSION}_linux_${TARGETARCH:-arm64}"
# Claude Code at the version named at the top.
ARG CLAUDE_CODE_VERSION
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" @openai/codex && npm cache clean --force
# Ori, which starts the two above with OpenRouter as their provider. For
# every process in the container, not only the agents Visor starts: no usage
# reports, no updating itself, no looking for an update.
COPY --from=ori /ori/ /
ENV ORI_TELEMETRY=0 \
    ORI_DISABLE_UPDATES=1 \
    ORI_NO_UPDATE_CHECK=1
# The server finds the agents' host beside it.
COPY --from=visor /usr/local/bin/visor-server /usr/local/bin/visor-agent-host /usr/local/bin/
# The session's folder belongs to the Mac's user, not root: git works in it.
RUN git config --system --add safe.directory '*'
# Visor's programs (/opt/visor/bin, mounted from the app) and its tools
# (/opt/visor, from the server).
ENV PATH=/opt/visor/bin:/opt/visor:$PATH
# The container is the agent's sandbox: Claude Code skips its permission
# prompts though it runs as root.
ENV IS_SANDBOX=1
# A first process that reaps. A container runs `sleep infinity`, which never
# waits for the processes it adopts, so every orphan an agent left (git's,
# an ended claude's, a restarted server) stayed a zombie for the
# container's life: the mini's co-tenant had 130 after a day. tini is the
# container's first process and the command its child; it also passes on
# the stop signal, which `sleep` as the first process ignored.
ENTRYPOINT ["/usr/bin/tini", "--"]
