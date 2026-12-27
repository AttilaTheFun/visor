# Visor on the App Store: batteries included (design, 13 Dec 2026)

Decided 13 Dec 2026, for the sandboxed Visor.app of docs/sandboxed.md (section 6):

- **Any image:** Settings names the containers' image by URL, with an optional token, so any registry's image can be
  used, public or private.
- **The default image:** a public Visor base image that Visor publishes. It's a generic Linux with Claude Code, Codex
  and Visor's tools, and no Apple files. The App Store Visor works on defaults.
- **Native sessions:** a fully sandboxed Visor runs Claude and Codex natively, in its app container, when they're on
  the PATH, and signs them in in-app with `/login` when they aren't.
- **Containers:** the Sessions and admin containers run only on a Visor volume, made by hand (Visor says how) or by
  Visor Disk Utility (linked). Visor refuses to start them until the volume exists and Visor has access to it.
- **Custom images:** a person's own setup can swap the image, for example the owner's for Nimbus' CI image from Nimbus'
  registry with a Nimbus token. Its scope (the owner's own machines, with a key) is being confirmed.

Planned, not built: code comes after the next Visor release.

## 1. The image setting

Settings › Sessions Container › Image:

| Field | What | Kept |
| --- | --- | --- |
| Image | A full reference: `registry/name@sha256:…`, or `registry/name:tag`, resolved to its digest at the pull and shown so. Empty: the release's default (container.json). | settings |
| Token | Optional. A registry token, sent as the distribution spec asks (a bearer token, or `user:token` for basic). | keychain group, never the settings file |

- **Both containers:** the admin container uses the same image unless its own Image is set, as its digest falls back
  today.
- **The pull:** the host pulls, never the guest, through Containerization's ImageStore with the token, from any
  OCI-distribution registry (ghcr.io, Nimbus', Docker Hub, a private one). Nothing in Visor names Nimbus.
- **A new image takes effect at the container's next start** (Restart), and the old one is kept until the new one
  boots, as with today's pins. A tag is pinned to the digest it resolved to until the person pulls again (Check for a
  Newer Image), so a moving tag never changes a running setup by itself.
- **What an image must have** (any image, not only Visor's): Linux arm64; a shell and coreutils; `git`; Node 22, if
  Claude Code or Codex are to be installed in it (section 2); and `update-ca-certificates`, or a CA bundle at
  `/etc/ssl/certs/ca-certificates.crt` that Visor can add agent-proxy's authorities to. Everything else of Visor's
  (relay-client, agent-wrapper, visor-agent-host) is shared in read-only at /opt/visor/bin by the app, so it isn't in
  the image. It must not start anything of its own: Visor execs into it, with tini as process 1 if it has one.

## 2. The public base image

`ghcr.io/attilathefun/visor-base`, public, arm64, built from `tools/containers/visor-base/Dockerfile` in this
repository. Neither that file nor a script that builds it is there yet:
`tools/containers/build_agent_image.sh` builds today's `visor-agent` alone. Once there is one, the
release's container.json pins its digest as the default.

- **What's in it:** today's `visor-agent` runtime stage:
  - Ubuntu 24.04;
  - git, openssh-client, tmux, ripgrep, jq, rsync, bubblewrap, tini, curl, python3, ca-certificates;
  - Node 22;
  - `gh` at a pinned, checksummed version;
  - `IS_SANDBOX=1`, and `safe.directory '*'` (checkouts on a virtiofs share belong to another uid).
- **What isn't:** Swift, Bazel, the Android SDK, juicebox, or anything of Apple's. Those are a custom image's (section
  5), so the default stays small (about 1 GB) and redistributable. It stays generic Linux plus Visor's tools (decided
  13 Dec 2026): anything more is a person's own image, from any registry, set in Settings.
- **Claude Code and Codex:**
  - Codex is Apache-2.0 and can be baked in.
  - Claude Code's licence is Anthropic's own (not open source), so whether a public image may carry it has to be
    checked before it's baked in. Until then, the image carries neither. At a container's first boot, Visor installs
    the current `@anthropic-ai/claude-code` and `@openai/codex` with npm, through the relay, into `/usr/local` on the
    container's own root filesystem, and updates them at a restart when a newer one is out. Nothing is redistributed;
    the person's container fetches them from npm.
- **Today's `visor-agent`** (with Swift and Bazel, for building Visor itself in its container) stays as the owner's
  image, or folds into section 5's custom image.

## 3. Native sessions in the sandboxed app

The app's children inherit its sandbox (docs/sandboxed.md, the spikes), so a native Claude or Codex runs sandboxed:

- **Home:** the app's container: `HOME` and `CLAUDE_CONFIG_DIR` (and `CODEX_HOME`) are folders in the app's container,
  not `~/.claude`. A person's existing `~/.claude` isn't seen, and that's intended: their sessions are Visor's own.
- **Working folders:** `Sessions/<Agent>/<id>` in the app's container by default. A folder the person grants (an Open
  panel, kept as a security-scoped bookmark, as the volume is) is the other place a session can work. Whether a child
  process gets the access its parent's bookmark gives has to be spiked (below); if it doesn't, granted folders need
  Visor Agent Utility.
- **Finding them:** an App Store app has no login shell's PATH, so Visor looks where installers put them:
  - `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.npm-global/bin`;
  - the person's own choice of a file, through an Open panel and a bookmark, if they're elsewhere.
  Whether the sandbox lets the app read and run them there (Claude Code is a Node script plus `node`) has to be spiked.
  If it doesn't, the fallback is Visor installing its own copies with npm into its container on first use, as in the
  image.
- **`/login`:** Visor's in-app sign-in (ClaudeSignIn: `claude auth login` with no terminal, its page shown in the app,
  the code pasted back) is how a native session signs in. On macOS, Claude Code keeps its credential in the login
  keychain, which a sandboxed child may not be able to write. If the spike says so, Visor keeps the credential in its
  own keychain group and gives it to each native agent as `CLAUDE_CODE_OAUTH_TOKEN`, as it already does for the
  containers' agents (through agent-proxy). Codex signs in with `codex login` into `CODEX_HOME`.
- **Visor Agent Utility stays optional:** it's for unsandboxed native sessions in any folder, with the person's own
  `~/.claude` (docs/sandboxed.md). The App Store Visor works without it.

## 4. Containers need the Visor volume

With no volume, or no access to it, the containers stay off and say why: no fallback into the app's container (an
image's root filesystem and caches don't belong there).

- **The volume is named exactly `Visor`** (decided 13 Dec 2026), mounted at `/Volumes/Visor`. Being Visor's by name
  makes it reserved for Visor, so Visor may make, move and delete anything inside it: sessions' folders, images,
  templates, root filesystems, caches. A volume of any other name, or a folder, isn't taken in its place, even if the
  person chooses it in the Open panel. Visor checks the chosen folder is that volume's root (its volume name and mount
  point), and says so if it isn't.
- **It's left out of Time Machine.** Visor Disk Utility does this at Create. A volume made by hand gets each top-level
  folder's own exclusion from Visor at its first start (docs/containers.md, Visor's volume). Settings shows a folder
  still backed up, with Leave Out.

Settings › Sessions Container, when it isn't ready:
1. **"Containers need the Visor volume."**
   - **Visor Disk Utility** (a link to get it, or to open it if it's installed): Create, at a size that fits. 256 GB by
     default; 600 GB to 1 TB for a custom CI image (section 5).
   - **Or by hand,** shown as text to copy:

     ```sh
     diskutil apfs addVolume disk3 "Case-sensitive APFS" Visor -reserve 256g -quota 256g
     mdutil -i off /Volumes/Visor
     ```

     Visor makes its folders on the volume and leaves them out of Time Machine itself (docs/containers.md, Visor's
     volume).
2. **"Allow Visor to use its volume…"** opens an Open panel at `/Volumes/Visor`. The bookmark is kept, and asked for
   again only if it goes stale (the volume remade).
3. Once both are done, Start is enabled. A start before that is refused with the same words, through the API too (the
   container's status, `notReady` with its reason).

The admin container needs the same volume, with its `Admin/` folder.

## 5. A custom image: the owner's CI image

Image = Nimbus' registry's reference to its CI image (juicebox, Swift 6.4.2, the Android SDK, Waydroid, Wine), and
Token = a Nimbus token. Nimbus' saved images are never served today, since they hold Apple's macOS root, Xcode and the
simulator runtime. Serving this one only to the owner's own machines, with a key, is Nimbus' change and its scope is
being confirmed. For such an image, Visor's VM needs, beside the image:
- **Rosetta** for Linux (VZ's Rosetta share), mounted and registered with binfmt_misc, for the Android build tools.
- **Nested virtualization** (M3 or later, macOS 15+) and a kernel with KVM, for juicebox's iOS simulator.
- **binder,** and cgroup v1's memcg and cpuset, for Waydroid.

These are three per-image switches in Settings (off by default), and a kernel pin: Nimbus' proven CI kernel, by URL and
sha256, set beside the image as an advanced setting. Memory: such a container wants 32 GB or more. Disk: about 200 GB
per image version on the Visor volume (layers, the unpacked template, each container's writes), twice that during an
upgrade. So the Studio's Visor volume should be 600 GB to 1 TB, and it's fixed once made.

## Spikes before the code

1. **A native Claude in the sandbox:** the sandboxed app runs `claude` and `node` from `/opt/homebrew` (or an npm
   prefix) with HOME in its container. Does it start, sign in (keychain or `CLAUDE_CODE_OAUTH_TOKEN`) and answer?
2. **Bookmarks across exec:** a folder the parent has a bookmark for: can its child read and write there?
3. **Claude Code in a public image:** whether its licence lets the base image carry it (else, installed at first boot,
   as above).
