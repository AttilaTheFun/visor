# The Sessions container (from 0.64)

Each Mac's Visor runs one **Sessions container**: a Linux environment for
its sessions, on Apple's [Containerization](https://github.com/apple/containerization)
(each container its own lightweight VM, made by the framework: Visor
supplies a kernel, an init filesystem and an image, and writes no VM code
of its own). It lives in Visor's server, which from 0.72.1 is Visor.app's
own process (docs/DEVELOPMENT.md, The server in the app): quitting Visor
stops it; an update of the app, or a crash (launchd starts Visor again),
restarts it, and its sessions resume from Sessions.

This is being built in steps. What's here now: **PR 1, the assets and
settings** (the Containerization dependency, the virtualization
entitlement, the assets fetched, checked and kept, Visor's Linux programs
staged for it, its settings and Settings' readiness row), and **PR 2, the
engine** (the container booted in the server, its relay to
agent-proxy, the egress check, processes exec'd in it, the idle stop, and
its status in the API and Settings), and **PR 3, the driver link and the
Linux agent-wrapper** (Visor's driver carried in on a socket of its own,
relay-client's loopback forward to it, agent-wrapper in Visor's Linux
programs, and `ContainerEngine.startWrapper`), and **step 4's server half,
the container runner** (sessions placed in it, Move to Container and Move
Back, a new session there, their agents started again across restarts:
"Placing sessions", below), and **its clients' half** (Migrate… as one list
of these places, and the placement shown on each session).

## Requirements

- **Apple silicon and macOS 26 or later.** Visor itself still needs only
  macOS 15; the container's switch is off, and can't be turned on, unless
  this Mac is macOS 26 or later, Apple silicon, and
  `VZVirtualMachine.isSupported` (Virtualization can make a VM here: a macOS
  VM can't, as macOS doesn't nest).
- **The entitlement:** `com.apple.security.virtualization`, in
  `applications/visor_mac/app.entitlements` and `app.ci.entitlements`. It's
  unrestricted: no provisioning profile grants it, and an ad hoc build opens
  with it.
- **The Visor volume** (`/Volumes/Visor`), made by Visor Disk Utility, with
  the **Sessions** volume and, for the checkouts, **Sources** beside it
  (below). Without Visor, Visor refuses with a pointer to Visor Disk
  Utility.

## Visor's volume (0.83)

Decided 13 Dec 2026: all of Visor's files on one volume, Visor, with a folder
for each of what were separate volumes; Visor chooses which folders each
container mounts, at the paths agents always had. The volume is only for
containers: Visor with native sessions alone needs none.

    /Volumes/Visor/
      Sessions/     shared at /Volumes/Sessions (the Sessions container)
      Sources/      shared at /Volumes/Sources (the Sessions container)
      Admin/        shared at /Volumes/Admin (the admin container alone)
      Data/  Caches/  Logs/  tmp/  run/  Containers/   as below

- **The host's path and the guest's differ.** Each shared folder is a
  `SharedFolder` (host, guest): `VisorLayout` (libraries/visor_disk_volumes)
  names them, from the volumes found. Agents are told the guest's paths, and
  the sessions' store and Claude's project keys keep them; the server reads
  and writes the same files at the host's (`containerPathOnHost`,
  `SessionsContainer.onHost`): copies into and out of the admin area, Move
  Back, paging, pictures, `/api/file`. With separate volumes the two are the
  same path, as they always were.
- **Which layout:** a mounted Sessions volume keeps the separate layout (a
  Mac set up before 0.83 keeps working as it was); else a mounted Visor
  volume is the one volume. The separate volumes move into the folders with
  a move to a new Mac (docs/moving-a-server.md), never in place.
- **The admin area** is the `Admin/` folder: the admin VM mounts it alone,
  the Sessions VM never does, so it shares nothing writable with the Sessions
  container, as its own volume did. One volume has one quota: Admin's own
  100 GB cap is gone.
- **Made by Visor Disk Utility** (Create): case-sensitive, at a fixed size
  chosen once (its reserve and quota alike; 256 GB unless more is typed, up
  to the disk's free space less the Mac's margin, 64 GB or a tenth of the
  disk; an APFS quota can't be changed later), as the person (diskutil adds
  and mounts a volume as its user, no prompt), Spotlight off. Remove… deletes
  it by its UUID after the person types "delete Visor", never while Visor
  runs.
- **Left out of Time Machine,** automatically. No app may leave a
  whole volume out on macOS 27, so each top-level folder has its own
  exclusion (`VolumeFolders`: URLResourceValues' isExcludedFromBackup, the
  attribute `tmutil addexclusion` sets): Visor Disk Utility makes and marks
  them all at Create, Visor marks any folder at the top that isn't (made
  where one of its own is missing) at each start, and the window lists any
  still backed up, with Leave Out. Sessions are kept by Visor's transcript
  backup; checkouts by GitHub.

## Separate volumes (0.65 to 0.82)

A Mac set up before 0.83 has them, and Visor keeps using them there.


Visor owns three case-sensitive APFS volumes, made (or adopted as they are)
by Visor Disk Utility, which records them in `volumes.json`:

| Volume | Mounted at, and shared into the container at | What's on it |
| --- | --- | --- |
| **Sessions** | `/Volumes/Sessions` | The sessions' working folders (`Claude/<id>`, also those moved in from another computer and Super Compact's new ones), the container's Claude folder (`.claude`) and staged exports. Never erased. |
| **Sources** | `/Volumes/Sources` | The sessions' checkouts: the container's checkouts' folder unless `container.checkouts` names another. |
| **Visor** | `/Volumes/Visor` (not shared, but for `Containers/`'s parts below) | Everything else of Visor's: `Data/` (the server's data folder: server.sqlite, the sessions' store, settings, push, relay, jobs, images, backups, migrations, super-compact, agent-proxy, `run/`, `hosts/`, and `volumes.json`), `Caches/Server` and `Caches/Client` (the two `messages.sqlite`), `Logs/` (Visor-server, agent-proxy and egress, and the relaunch log), `tmp/com.LoganShire.Visor/` (Visor's own short-lived files: an export before it's saved, an update being checked, attachments' previews; emptied at every start of the app, with a line in the log that says how many items went. Links in it aren't followed, and the rest of `tmp/`, which other programs may use, is never cleaned: what sessions leave there counts towards the volume's space until they remove it. Through 0.116 every start emptied all of `tmp/`; the first start after it removes what those versions left there of their own, by name), `run/server.sock` (the server's socket file) and `Containers/` (below). It replaced 0.64's Containers volume: a `volumes.json` that says `containers` reads as `visor`. |

Each volume Visor Disk Utility makes is given to the person who made it,
as Nimbus gives its own: a volume made in the administrator prompt is
root's at its root, where Visor can't write its data, socket or sessions'
folders, so `chown <user>:staff` and `chmod 775` of its mount point follow
the `addVolume` in the same prompt. VolumeGuard lets them run exactly so,
on a role's mount point, and only for a volume made earlier in the same run
(never `-R`, never `/`, never another owner). An adopted volume that isn't
the person's says so on its card ("Owned by root: Visor can't write
here"), and its Fix (`fix-owner <role>` on the command line) runs the same
two, the guard told that volume is being fixed.

The Visor volume is left out of Time Machine and Spotlight, as Nimbus
leaves its own (Logan, 21 Nov 2026): Visor's data, caches, logs and
container aren't the person's work, and a container's root filesystem
would fill a backup disk. Sessions and Sources stay in both: they're what
is worth backing up. Visor Disk Utility turns Spotlight off on it
(`mdutil -i off /Volumes/Visor`, in the same administrator prompt as its
creation; VolumeGuard lets it run at Visor's own volume alone), and its
card says how it stands ("Not backed up by Time Machine · Not indexed by
Spotlight", from `tmutil isexcluded` and `mdutil -s`), with Leave Out of
Backups… to put back what's missing. macOS 27 lets no app leave a whole
volume out of Time Machine (`tmutil addexclusion -v` is refused to
anything an app starts, root or not: Nimbus found it so), so that part is
the person's, in Time Machine's settings (Options… › + › Visor), which the
button opens.

A Sessions or Sources made by hand before Visor Disk Utility, as plain
case-insensitive APFS, is adopted as it is and never reformatted: Visor
Disk Utility only creates the volumes and checks them (Logan, 24 Nov
2026). Its card says it should be case-sensitive and how to remake it:
move what's on it elsewhere, delete it in Apple's Disk Utility, Create it
again, and move the contents back.

The engine and the container runner take Sessions' and Sources' paths from
`volumes.json` (DiskVolumes), never a path assumed. Once the Visor volume is
there, the process about to run the server moves what was in the home
folder onto it, once, at its start (`VisorFolderMove`): the data folder (but
for its `Sessions/`, the working folders of sessions moved in before 0.65,
which the sessions' store and Claude's project keys know by their paths, and
which go with Migrate… or Move to Container; server.sqlite goes with the
files SQLite keeps beside it, all of them or none, and is put aside with them
when the volume has one; what a crash in the middle left staged is never
deleted, but kept in `moved-aside/` as `<name>.staged-<time>` when its place is
taken), the server's cache and the logs; the app moves its own cache. Not while an agent host of the old host path still answers
in the data folder's `hosts/` (an update from a release before agent-wrapper leaves those agents running): then
the data folder stays in the home folder until a start with none running (a
restart of the Mac, or Quit Visor). Without the volume, everything is where
it was. Once the data is on the volume, a start that finds it unmounted
waits a minute for it (at login it can come after Visor), and Visor
started by launchd ends rather than serve from an empty folder; launchd
starts it again.

The goal (Logan, 21 Nov 2026): set Visor up on a clean Mac, use it with
containers only, uninstall it, delete the volumes, and the Mac is as it
was. So, beside the volumes: the app's launchd agent's plist is the app
bundle's (SMAppService: docs/DEVELOPMENT.md, The server in the app), the
`authorized_keys` lines Visor adds end in `visor:<device>` (Forget This
Device, in a computer's settings over SSH, takes its own out), and, with the
container on, the server's own `claude -p` runs in it (Containers only,
below). `~/.visor/server.sock` was a link to the volume's socket file for
0.65 and 0.66, for SSH clients of 0.64; from 0.89 the server removes it. There's no Uninstall…
(Logan, 24 Nov 2026: "as long as everything is self contained they can
just delete the volumes in Disk Utility"): the apps go to the Trash, and
the three volumes are deleted in Apple's Disk Utility (docs/DEVELOPMENT.md,
No Uninstall…).

### Containers only

While the container is on, the `claude -p` the server runs for itself runs
in the container (`SessionsContainer.run`: `sh -c 'exec "$@" < <input>'`,
its input a file on Sessions in `.visor-commands/`, gone once it ends), with
`CLAUDE_CONFIG_DIR=/Volumes/Sessions/.claude`, as its sessions' agents have
it: Super Compact's calls (the container started for them if it isn't
running) and the models' `initialize` every few hours (only while it's
running: never started for it; the list held stands meanwhile). So a Mac
used with the container alone has no Claude Code of its own writing
`~/.claude`, `~/.claude.json` or the keychain's "Claude Code-credentials".

## The assets

All of them are on the Visor volume, in `Containers/`. All of it can be
thrown away and made again (the folder's contents deleted with the
container stopped; the volume, with Visor's data on it, is never erased):

| Path | What | Pinned by |
| --- | --- | --- |
| `kernel/vmlinux` | The Linux kernel: Kata Containers 3.32.0's arm64 build (`opt/kata/share/kata-containers/vmlinux-6.18.35-197-debug` in [kata-static-3.32.0-arm64.tar.zst](https://github.com/kata-containers/kata-containers/releases/download/3.32.0/kata-static-3.32.0-arm64.tar.zst)), the bytes Shireworks boots | The archive's SHA-256, `8736c054…e4b5` |
| `kernel/vmlinux.json` | What the kernel was taken from, and its own SHA-256 | |
| `store/` | Containerization's image store (`content/`, `state.json`) | |
| `store/initfs/<digest>.ext4` | The init filesystem (vminitd), unpacked from `ghcr.io/apple/containerization/vminit:0.57.0` | Its digest, `sha256:c30d5a14…e656` |
| `templates/<digest>-64.ext4` | Visor's agent image's root filesystem, unpacked once (a sparse 64 GiB ext4 file); each container start will clone it (APFS) | The image's digest |
| `tools/<visor version>/` | Visor's Linux programs, copied out of the app | The link rule, below |

- **Fetched once, checked each time.** `ContainerAssets`
  (`libraries/visor_container`) fetches what isn't there and checks it:
  - the kernel's archive by its SHA-256 before the kernel is taken out of
    it; a kept kernel only while its record names the pinned archive and its
    bytes still hash to what was recorded;
  - each image by digest: it's pulled by digest alone, and refused unless
    the store's image answers to the digest pinned. (An image pushed as one
    manifest, as Visor's agent image is, is kept under an index the store
    makes for it; it's the manifest's digest that's pinned.)
  - Each file is made beside its place and moved there once whole, so a
    file in its place is always whole.
- **The kernel and init filesystem are the build's** (`ContainerPins`, in
  `VisorContainerCore`): the init filesystem must match the Containerization
  version built in, so both change only with a Visor that builds against a
  new Containerization.
- **The agent image** is `ghcr.io/attilathefun/visor-agent`, by digest:
  - the release's, in `Visor.app/Contents/Resources/container.json`;
  - or Settings' (`container.imageDigest` in the server's settings: a digest
    only, `sha256:…`, never a tag), or **any registry's image** (Settings ›
    Sessions Container › Another image, below).
  - It has Claude Code, Codex and OpenRouter's Ori (`ori`), each on its
    PATH. Ori is its own release's program, pinned by SHA-256, its license
    and notice in `/usr/share/doc/ori`; its usage reports and updates are
    off for the whole container (the image's `ORI_TELEMETRY=0`,
    `ORI_DISABLE_UPDATES=1`, `ORI_NO_UPDATE_CHECK=1`).
  - A new image is used only when the container is idle: it's unpacked
    beside the old, and taken at the next idle restart. Anything agents
    installed in the container's root filesystem is lost then; what must
    survive is on Sessions.

### container.json

What a release pins, in `Visor.app/Contents/Resources`:

```json
{
  "containerization" : "0.57.0",
  "image" : "ghcr.io/attilathefun/visor-agent@sha256:092ad178…a152",
  "initfs" : { "digest" : "sha256:c30d5a14…e656", "repository" : "ghcr.io/apple/containerization/vminit", "tag" : "0.57.0" },
  "kernel" : { "member" : "opt/kata/share/kata-containers/vmlinux-6.18.35-197-debug", "sha256" : "8736c054…e4b5", "url" : "https://github.com/kata-containers/…/kata-static-3.32.0-arm64.tar.zst" },
  "version" : 1
}
```

`//tools/container_manifest` writes it, with this commit's kernel and init
filesystem pins and the image given (`--image`), or the image CI builds
Visor's Linux programs in (`--workflow .github/workflows/ci.yml`: the
linux-programs job's `container:`). CI's alpha and release jobs run it for
the app that carries the Linux programs; tools/ci/mac_app_linux_programs.sh seals a container.json given as
its third argument into the app beside them. A build without one (a build
to run here) has no image pinned unless Settings names one.

### Visor's Linux programs

`Contents/Resources/Linux` (visor-server, with relay-client and
visor-agent-host as links to it, agent-wrapper and box-start) is copied to `tools/<visor version>/` on
the Visor volume's `Containers/`, to be mounted read-only at `/opt/visor/bin`. A share
of the app bundle itself would go stale when the app is updated in place.
`ToolsFolder` copies it under **the link rule**, checked on the app's folder
and again on the copy:

- each entry is a regular executable, or a relative link whose target has
  no `/` and is a regular executable in the same folder;
- a dangling, absolute or escaping link, a link to a link, a file that
  isn't executable, or anything else, is refused, and so is a folder
  missing visor-server, relay-client, visor-agent-host or agent-wrapper
  (without box-start, no box is made).

**agent-wrapper** is agent_protocol's (the version Package.resolved pins,
0.6.0), a static program of its own (about 70 MB stripped) beside
visor-server, not a name of it: agent_protocol 0.6.0 makes it only an
executable (its `AgentWrapper` module is no library product, and its main is
top-level code), so visor-server can't run it by a name as it runs
relay-client. tools/linux_programs.sh builds it as a product of Visor's
package (`swift build --product agent-wrapper`, the same static SDK and
flags, the dependencies' build shared), strips it, checks it's static and
that it runs (`--help`: 0.5.0 has no `--help` or `--version`, so it answers
its usage and status 2); tools/ci/linux_programs.sh puts it in the tar,
and tools/ci/mac_app_linux_programs.sh seals it into the app. When agent_protocol exports its wrapper's main, it can become
a link to visor-server too (the link rule takes either).

A relay-client that doesn't resolve inside the mount would leave the
container with no egress: refused, the container will show "no egress"
and refuse session starts.

## Settings

`ServerSettings.container` (`ContainerSettings`), in the server's settings;
none is the defaults, off:

| Key | Default | |
| --- | --- | --- |
| `enabled` | `false` | Whether sessions may be placed in the container. It takes effect only where this Mac can run it. |
| `cpus` | 8, leaving two of this Mac's | At least 1, at most this Mac's cores. |
| `memoryGiB` | Half of what's free when it starts, at least 4, at most 24 | At least 4, at most all of this Mac's less 4 GiB. The default's cap of 24 leaves this Mac's own apps room; a setting may go past it. The Mini (32 GB) runs agents and Visor alone, with no Nimbus VMs (Logan, 26 Nov 2026), so 24 GiB of its 32 is fine there. Memory the guest frees isn't given back while it runs: the idle stop gives it back. |
| `diskGiB` | 64 | The disk its root filesystem is on, 64 to 2048: what agents install in it, and builds' output. **Another size starts it on a new, empty disk** at its next start, so nothing but a person's change of it does; Sessions, the sign-ins and the checkouts are on shared folders and stay. It takes this Mac's space only as it fills. |
| `rosetta` | `false` | Whether programs made for Intel run in it ("Programs made for Intel", below). `adminContainer` has its own. |
| `sessionMemoryGiB` | 24 | The most memory each session in it may use, 1 to 1024, or 0 for no limit ("Sessions beside each other", below). `adminContainer` has its own. |
| `idleMinutes` | 30 | Minutes with no session in it before it's stopped: 1 to 1440. |
| `imageDigest` | none | An agent image digest in place of the release's, of Visor's own repository. |
| `image` | none | Another image, by `address` (`registry.example/team/image@sha256:…`), with its registry's `user` and `authority` where it isn't a public one. Before `imageDigest`. |
| `checkouts` | the Sources volume | A folder of this Mac's (an absolute path) shared read-write at the same path, for the checkouts; none set, the Sources volume, when it's mounted. |
| `bazelrc` | none | Lines for Bazel in the container, as a bazelrc has them (a remote cache, say). In the file alone; read at the container's next start. No `import` in them: when its file isn't there, Bazel skips every line after it without a word (the certificates' lines come before these, and stay). Every agent in it can read them: never a secret. `adminContainer` has its own. |
| `agentPrograms` | none | The version of Claude Code (`claude`) or Codex (`codex`) a person chose, the one before it, and whether they went back to it on purpose ("Updating Claude Code and Codex", below). Settings' buttons write it. |

A value in the file that isn't one (a tag for `imageDigest`, a CPU count
of 0) reads as its default. One out of range that is a number is taken
within this Mac's when the container starts (a `cpus` of 64 on a Mac of
10 cores starts it with 10).

### Programs made for Intel

The container is ARM Linux. With `rosetta` on, Apple's Rosetta for Linux is
shared into its VM and Linux told to run x86-64 programs with it, from the
container's next start (`PUT /api/settings` takes `containerRosetta` and
`adminContainerRosetta`; Settings has a switch in each container's section).
A program made for Intel still needs its own x86-64 libraries in the image.

- **Off,** such a program fails with "Exec format error", Linux's own words.
- **On a Mac without Rosetta,** the container starts all the same, without
  it, and its status says so. Visor never installs Rosetta by itself:
  Settings has a button, and Apple's installer asks the person.
- `GET /api/container`'s `rosetta` is whether the running container has it.

### Boxes

Some programs have to be a whole system of their own: with files, users,
process numbers and a network no one else has. The container's agents have
no right to make that, and get none. Instead an agent asks for a **box** by
the tool `make_box`, naming it and nothing else, and Visor makes it.

- **Off unless a person turns it on** (Settings, "Let agents make boxes";
  `containerBoxes`), for the Sessions container alone. While it's off no
  agent has the tool. The setting has the folders a box sees too
  (`containerBoxesShown`; `/usr` and `/etc` unless set), read-only. A `+`
  before one (`+/opt/tool`) shows what root owns in it as the box's own
  root's, for a program that checks; what is mounted inside such a folder isn't
  shown, and a folder shared from the Mac can't be shown that way.
  `/root` can't be shown.
- **The one folder a box can write in is its own.** No setting gives it
  another. Everything in it can be changed from inside the box, also what the
  container's root owns there, so don't trust or run it as the container's.
- **box-start** makes it (applications/box_start, one of Visor's Linux
  programs), run by the engine in the container's VM, outside the container,
  with seven rights (`CAP_SYS_ADMIN`, `SYS_CHROOT`, `SYS_PTRACE`, `SETUID`,
  `SETGID`, `MKNOD`, `SETFCAP`), and gone once the box stands. It runs no
  program of the container's and follows no link in it. The copy in the
  container's `/opt/visor/bin` has no more rights than the agent running it.
  It builds the box's files where the container can't reach them.
- **A box** has its own `/tmp`, `/var/tmp`, `/var/lib` and `/work`, in
  `/var/boxes/<session>-<name>` on the container's disk; Sessions and Sources
  aren't in it unless the setting names them. Its network is its loopback
  alone. Its root is an ordinary user outside it, and the kernel's settings
  are read-only in it.
- **The agent goes in** with `nsenter`, by the process the tool's answer
  names. The program that is to be the box's first is started once, by
  writing its path and arguments to `/run/box/start` in it.
- **It counts as its session's**: its memory in the session's limit, and
  while it runs, its session as at work, so that updates and Restart When Idle wait
  for it. It ends with the container, and when its session is archived; its
  files stay until the session is deleted, and the question before that says
  how much they take (measured every ten minutes, and at the archiving).
  Deleted while the container is stopped, they go at its next start.
- **A disk that ever had a box is set aside, never deleted**, when a new
  release's image, another image or another size takes its place: Settings
  lists it, with the room it takes and its Delete….
- A container that may have boxes starts with 8192 for
  `fs.inotify.max_user_instances` (Linux's default, 128, is one whole
  system's worth or less). Turned on while it runs, that comes at its next
  start; the boxes at once. Turned off, no other box is made; one that runs
  goes on, and counts as work, until it ends.
- A session whose agent has no control group of its own can't have a box.
- **Tried for real** by `//tools/read_only_disk_trial --box`, on a Mac that can
  make a VM, in a folder of its own: off, on, what of the helper's rights can be
  had, several at once, and the container's end with boxes at work.

### Read-only disks (0.115)

A person can add disk image files on this Mac to the Sessions container,
each attached read-only at a whole path in it (`disks` in the container's
settings, `ContainerReadOnlyDisk`; the Sessions container's alone). Off (an
empty list) until a person adds one.

- **Adding** (`POST /api/container/read-only-disks` with `{path, place,
  sha256}`, Settings' Add…) gives the file's path on this Mac, where it's
  mounted in the container, and the SHA-256 the person had from whoever made
  the file. The route validates at once and the file is read in the
  background for the SHA-256, which is compared with the one given; a wrong
  one leaves the disk unadded, with both values shown. Reading the whole file
  takes far longer than a request may, so the route answers straight away and
  the reading's progress (reading, bytes done, or why it failed) is in the
  container status (`readOnlyDiskWork`), which Settings polls; it offers
  Cancel, and only one disk is read at a time. Once the checksum matches, the
  disk joins the list, there from the container's next start.
- **One reader.** The file is opened once with `O_NOFOLLOW` (a symlink in the
  file's place is refused), its descriptor `fstat`ed to take it only if it's a
  plain file, hashed through that descriptor a few MiB at a time (each chunk
  freed, so a 75 GB file doesn't stay in memory), and the path's `stat`
  checked after to be sure it still names the same file. The same reader also
  reads the ext4 superblock cheaply (see below). The server and the container
  engine share this one reader (`VisorContainerCore.ReadOnlyDiskFile`), so they
  never disagree on a file's identity, its hash, or whether it's a sound image.
- **What's kept**: the path, place, SHA-256, and the file's identity (size,
  inode and ctime in nanoseconds) as they were at the read. ctime moves when
  the inode changes and can't be set back the way the modification time can.
  Only the identity is compared at each start, exactly; the file isn't read
  again. ctime also moves on a rename, a `chmod` or a new extended attribute,
  so a file whose bytes are unchanged but which was touched that way is left
  off until Check Again reads it and confirms the SHA-256.
- **A file the container could write, or Visor rewrites, is refused** (at
  adding and at each start): a disk image under a shared folder (Sessions or
  the checkouts' folder, of either container) an agent could rewrite, or under
  Visor's own containers folder, where it keeps and rewrites the root disks and
  templates. Either would make its read-only mount no longer what was added.
  Keep the file outside those folders.
- **A changed file is left off, not the whole container.** If a disk's file
  is gone, is no longer a plain file, or its size, inode or ctime differ at a
  start, the container starts *without that disk*, and its status and Settings
  say which, and offer "Check Again" (`…/read-only-disks/check`, which reads
  the file afresh in the background and compares the SHA-256; on a match the
  identity is kept anew so it attaches next start). A container that didn't
  start would stop every session; a program that misses its files says so by
  itself.
- **A bad image is refused up front** (at adding and at each start), so it
  never reaches a boot. The ext4 superblock (1024 bytes at offset 1024) is
  read and three things checked, each with its own reason: the ext4 magic
  (`0xEF53`), else "not an ext4 disk image"; the needs-recovery feature bit is
  **not** set, else "the disk image wasn't closed cleanly; make it again or
  unmount it properly" — a disk that wasn't unmounted cleanly has a journal to
  replay, which Linux can't do on a device it can't write to, so it would
  refuse the mount; and the block count times the block size is no larger than
  the file, else "the disk image is cut short". Adding returns the reason and
  the disk isn't added; at a start the disk is left off with the reason and
  Check Again is offered. These are a few bytes from the descriptor the
  identity check already holds, so each bad disk is caught by itself — one
  dirty or truncated image no longer costs the others.
- **Attached read-only by the Mac.** The attachment itself is read-only
  (`VZDiskImageStorageDeviceAttachment`, `readOnly: true`, from the `ro`
  mount option), and the disk is mounted ext4 with `ro`, `nosuid` and
  `nodev`: no right inside the container or the VM can write to the file.
- **A mount that fails is the last resort, and drops them all.** The three
  checks above catch the common bad images up front; a disk that passes them
  yet still fails to mount (a damaged group descriptor or root inode, say)
  isn't caught until the boot. The framework mounts everything as one step of
  the start, so such a disk stops the start as a whole; the engine then starts
  once more *without every read-only disk* (not only the bad one, which it
  can't tell apart at that point) and says which weren't attached.
- **At most four**, one place each. Refused as a place: a path that isn't
  whole, or that is in or over the VM's and the container's own folders (`/`,
  `/usr`, `/etc`, `/proc`, `/sys`, `/dev`, `/run`, `/tmp`, `/root`, `/var`,
  and the rest) or the shared folders (everything under `/Volumes` and
  `/opt/visor`). Two disks' places can't be the same, nor one inside the
  other (`/opt/a` and `/opt/a/b`).
- **Remove** (`…/read-only-disks/remove`, Settings' Remove) takes a disk out
  of the list. The file stays where it is: Visor never writes, copies or
  deletes it.
- **Cancel** (`…/read-only-disks/cancel`, Settings' Cancel) stops the file
  being read now, or clears a finished one that couldn't be matched.
- **An agent** can read everything on such a disk, like any file in the
  container, but can't add, change or remove one: that's in Settings alone.

### Another image

`image` names an image of any registry. Each container has its own: a change
of one never reaches the other (until 0.113 the admin container took the
Sessions container's), and one that names none runs the release's. `PUT
/api/settings` takes it as `containerImage` or `adminContainerImage` (`null`
for the release's), and Settings has a form for it in each container's section.

- **By digest, with its registry:** a tag can move, so it's refused, and so is
  an address with no registry. Always over https.
- **The registry's key** is typed in Settings on the Mac itself, straight into
  the server's keychain service (`container-image-key/<registry>`), over no
  API: `containerImage` never has it, and no agent sees it. It's kept by the
  registry's name, so another address is never sent it. It goes straight to the
  registry, never through a proxy: with `HTTPS_PROXY` set for Visor, and the
  registry not in `NO_PROXY`, an image with a key is refused.
- **`authority`** is one certificate (PEM), then the only one trusted for that
  registry: for one with a certificate of its own. None is those this Mac
  trusts. Whoever holds that authority can also receive the registry's key,
  so give only one you trust with it.
- **Pulled by the Mac**, never in a container, linux/arm64 alone, and checked
  against the digest as any image is.
- **Taken at the next start, on another disk.** Settings asks first. Restart
  downloads and checks the image while the container runs on, and stops it only
  then: a wrong key, certificate or digest leaves it as it was, with the
  error in Settings. A container that isn't running (after Stop, the idle stop,
  or Visor's own restart) doesn't start until the image can be had, and says why.
- **The disk it had is set aside whole** (`<container>/kept/<digest>-<GiB>.ext4`)
  and comes back when the container starts on that image, at that size,
  again: its image is still in the store, so its registry isn't asked. Settings
  lists such disks, and only a person's Delete… there removes one.
- **An image's unpacked copy** (`templates/`) stays when no container starts
  from it any more. Settings says how much room those take, both containers'
  together, and a person's Clear… there deletes them. Visor does so itself once
  the images in use have been so for a day and each container that's on has
  started on its own, but for those in use just before (`templates/in-use.json`);
  where a disk's image can't be told, it removes none. The copy that a disk
  set aside was made from isn't among them: it's needed for going back. Those
  from before 0.114, without a journal, all are: none is cloned again. A
  container's disk is whole without its copy. The packed downloads (`store/`) stay.
- **Room:** a second disk needs 30 GiB free on the Visor volume, 10 once the
  image is here. With less, the change is refused before anything stops,
  saying what's needed.
- **What a new disk hasn't got:** programs and packages installed in the
  container, caches (`/root/.cache`, Bazel's), builds' output, shell history and
  whatever else is under `/root` and `/tmp`. Sessions, threads, checkouts and
  the Claude, Codex and Antigravity sign-ins are on the shared folders, and stay.
- **A release's new image after a release's** also starts an empty disk, at the
  start that follows the update, and the old one is deleted, not set
  aside, unless a box was ever made on it.
  Its release notes say so: packages and files under `/root` are lost;
  sign-ins, Sessions and Sources stay.
  While another image is set, a release changes neither image nor disk.
- **What it must have:** Linux for arm64, a shell and coreutils, `git`,
  `update-ca-certificates` or a bundle at
  `/etc/ssl/certs/ca-certificates.crt`, and the agents to be used on its PATH.
  Visor's own programs are shared in, not in the image.

**Room on Visor's volume.** At the server's start and every hour Visor looks
at what its volume has left (VolumeRoomWatch). Under a tenth, it says so once:
a push and a line in the log, with what takes the most of it (each
container's disk, the disks set aside, the copies no container starts from,
the rest of `Containers/`, and every other folder and file at the volume's
top by its own name, whoever put it there), and a row in Settings while it
lasts, which also says how much is in use beyond what's listed. It's said again only after
more than 12 % was free in between. The sizes are what each takes at most:
disks made from one another share blocks. The folders are measured when it
runs low, then once a day while it stays so. Nothing is deleted for it.

### Sessions beside each other

Every session's agent has a control group of its own in the container
(`/sys/fs/cgroup/session-<session id>`), made by agent-wrapper before the
agent starts (`AGENT_OWN_GROUP`), so one session's build doesn't take the
others' place:

- **CPUs** are shared evenly between the sessions that want them. A session
  alone has them all.
- **Memory** has a limit for each session, `sessionMemoryGiB`: what its agent
  and everything it runs use together, daemons too, and its files in memory
  (`/dev/shm`, 1 GB for the whole container). Over it, the build or tool that
  uses the most is ended, never first the agent, and the chat says which
  process, how much it had and the limit. In the agent's shell it is
  "Killed", exit status 137: run the build with fewer jobs.
- A change applies at once to the sessions that run.
- A limit that isn't below the container's own memory has no effect, and
  Settings says so: the default, 24 GiB, in a container of 24 or less.
- It is against accidents, not a wall: the sessions of a container run as
  the same user.
- Where groups can't be made, sessions run without them, the agent's log
  says so, and the wrapper looks after the limit itself, by the agent's
  process tree.

### Changing them

`PUT /api/settings` (an admin's, docs/protocol.md) changes them without
editing the file or restarting Visor: `containerEnabled`,
`containerCPUs`, `containerMemoryGiB`, `containerDiskGiB`, `containerSessionMemoryGiB` and `containerIdleMinutes`
(the admin container's with `admin` before: `adminContainerDiskGiB`), each
kept in the settings file at once. A number is checked against this
Mac's (`activeProcessorCount` and `physicalMemory`, as the engine reads
them) and the limits in the table, and one outside them is refused (400,
an `error` whose `message` says why, and nothing in the change taken),
never clamped.
`null`, or `"default"`, goes back to the default (the key left out of the
file). `GET /api/settings` says them (`settings.containerCPUs` and
`containerMemoryGiB`, `null` for the defaults, and
`containerIdleMinutes`), with `containerLimits`: the least, the most and
the default of each on this Mac, and `note`, when a change is taken.

**When a change is taken:**

- **CPUs and memory at the container's next start.** A running VM isn't
  resized, and the server never restarts the container for them, idle or
  not, so it cuts no session in it off: they're taken after the idle stop
  (`idleMinutes` with nothing in it), a Stop and Start or a Restart
  someone asks for (`POST /api/container/restart`; each ends what runs in
  it), or Visor's own restart. Until then `GET /api/container` says what
  the running container has; stopped, what it would start with now.
- **A new disk size at the container's next start,** on a new, empty disk
  (Settings asks first, and `GET /api/container`'s `diskGiB` is the running
  one's). The size goes by what the settings say alone: a release that
  brings another image starts an empty disk too, of the size set. A sound
  disk is deleted when a new size replaces it; one that's damaged, or ever
  had a box, is set aside instead (above, "Its disk, whole").
- **New Disk** (`POST /api/container/new-disk` with `{"wanted": true}` or
  `{"wanted": false}`, Settings' New Disk…): the disk the container runs on
  is deliberately replaced with a fresh, empty one at its next start, at the
  same size and image, and the one there is set aside to recover from
  (`<container>/kept/…-recovery-….ext4`), never deleted and never brought
  back by itself. A person asks for it and can call it off (`newDiskWanted`);
  the request says plainly which, so sending it twice or from a second
  client can't flip it, and a bad or missing value is refused. It's for
  starting over on a disk that's gone wrong without losing the chance to
  recover from it. The ask is tied to the disk there when it's made (by an
  id in the disk's record), so a marker left behind by a crash can't replace
  the fresh disk a second time.
- **The idle minutes at once:** the idle stop reads them each time it looks
  (every 30 seconds).
- **The switch at once:** turned off, the container is stopped.

### Restarting when idle

**Restart When Idle**, in either container's settings
(`POST /api/container/restart-idle`, `…/admin/restart-idle`), restarts it once
none of its sessions works. Only a person's click starts it.

- **Until then** its sessions finish what they do and start no new turn. What
  one is sent waits in its queue, whether the person's words, another session's
  or a wake-up's, and the session says why. `/login` and Stop work as ever.
- **What counts as work:** a turn, a question waiting for its answer, a sign-in
  under way, and anything running in the background, which a restart would end.
  When the last of that ends, its agent has ten seconds to begin the turn that
  tells it so.
  The row names each session and what it does, with **Restart Now** (which
  interrupts them, as Restart does) and **Cancel**.
- **After the restart** what waited goes to the sessions' next agents, each
  session's in the order it came.
- **It gives up after an hour,** as a session at work may be waiting for the
  answer of one that is held. What waited goes over then, the container runs on,
  and the row says who still worked and offers **Try Again**. It doesn't try
  again by itself. The same when its new image can't be fetched.
- **If Visor itself restarts meanwhile,** the container restarts with it. What
  waited is in the sessions' stored queues, and goes over once they're back.

**Settings › Sessions Container** has the switch (`PUT /api/settings
{containerEnabled}`), off and disabled unless this Mac can run it; the
**CPUs** and **Memory** pickers (`containerCPUs`, `containerMemoryGiB`:
Default, which says what it is, or a number within `containerLimits`),
with the note that they apply at the container's next start (and what it
runs with until then, when that differs); and the readiness row: macOS
26 or later, Apple silicon, Virtualization, the Visor volume, and the
assets on it (present, or what's missing: the engine fetches them when it
first starts), with the image it would run. A computer's page in the
iPhone's and the web's Settings shows only its container's Claude
credential, not these.

## The engine

`ContainerEngine` (`VisorContainerCore`, over a `ContainerBackend`:
VisorContainer's `ContainerizationMachines` on a Mac, a fake in the tests)
runs in the server (MacSessionsContainer), which from 0.72.1 is Visor.app's
own process (the server agent's, `Visor --server`, before): the VM lives in
that one process, so quitting Visor stops it, and an update or a crash of
Visor restarts it (launchd starts Visor again after a crash), and its
sessions resume from Sessions (a turn in progress interrupted). There's no
helper process of its own.

- **One container per Mac,** `visor-sessions`: Containerization's
  `LinuxContainer` with `VZVirtualMachineManager`, the kernel, the init
  filesystem read-only as the VM's `/`, and `sessions/rootfs.ext4` (an APFS
  clone of the image's template) as its root filesystem. The clone is kept
  across starts while the image is the same (what agents installed stays)
  and made again from a new image's template at the next start (the old one
  set aside where a person chose either image: "Another image"). CPUs and memory are the settings' (the VM gets
  Containerization's guest overhead on top).
- **No network interface** (`interfaces = []`). Its only way out is the
  relay, below.
- **Shares** (virtiofs): Sessions (`/Volumes/Sessions`) at the same path,
  read-write; `tools/<version>/` read-only at `/opt/visor/bin`; and the
  checkouts' folder (`container.checkouts`, else the Sources volume) at its
  own path. Nothing else.
- **Its main process** is `/opt/visor/bin/relay-client run --relay
  /run/agent-proxy/relay.sock --forward 7434=/run/visor/driver.sock --
  <a shell that waits>`, as root, with
  Containerization's init (signals forwarded, zombies reaped). Its lines go
  to `sessions/logs/relay-client.log`, the guest's console to
  `sessions/boot.log`.
- **The lifecycle:** it starts on first use (an exec, or Start), and stops
  once nothing has run in it and no session has been placed in it for
  `idleMinutes`. A server's start starts it again if a session is placed in
  it. If its main process ends, it's stopped (with the error said), and its
  next use starts it again. Turned off in Settings, it's stopped.
- **Processes:** `ContainerEngine.exec(ContainerExec)` runs one (its
  arguments, environment over the image's, working folder, and output
  appended to `sessions/logs/<id>.log`), and gives a `ContainerExecution`
  to signal and wait on. `startWrapper(session:)` runs a session's
  agent-wrapper so (below).

### Its disk, whole

A disk still mounted when its VM ends is as after a power cut. The VM ends
with Visor's process, so:
- **Every stop** (Stop, Restart, Restart When Idle, the idle stop) writes the
  disk out, ends the processes, writes out what they left, and then unmounts
  it and ends the VM. A step that fails is an error in Settings and the log,
  and the next is taken all the same.
- **A start waits for a stop under way,** so no two VMs have the disk mounted
  at once: a Restart's ended agents ask for the container again right away.
- **Each step has a limit,** and the log says how long the write-outs and the
  unmount took. A VM that hasn't ended after them (two minutes for its last
  step) may still have the disk: nothing is started on it, and Settings says
  so, until it's gone (it ends with Visor: Restart Server). One whose stop
  failed is cut off by macOS first. The same for the
  VM of a start that failed halfway.
- **An update, a relaunch and a quit** stop both containers so first, side by
  side, within about 160 seconds, nearly all of it for an unmount that is slow;
  one that isn't takes no longer than before. While they stop, Visor says so
  (a line of this launch's own in `stopping-containers`, in its data folder), and an
  update's watch gives it 240 seconds, and 15 of them at most once they're stopped; otherwise it asks the app to end after 60. **A
  TERM** (launchd's, or that watch's) has them stopped within 54, as launchd's
  KILL comes after 60 (the most it gives). At its start
  Visor asks launchd what it gives this process (`exit timeout` in
  `launchctl print`): where that isn't 60, as in one that launchd didn't
  start, they have about 25. So they have while an update's watch holds its lock:
  it kills 35 seconds after its own TERM, and the watch that takes a build back
  is the one of the build before. They aren't held: their sessions
  carry on at the next start. Before 0.114 the VM just ended, its disk mounted.
- **One stop, however many ask.** An end of Visor's during a Stop, or a TERM
  during a quit, waits for the stop under way in the times that one has: only
  the wait for its processes is shortened, never a write-out or the unmount.
  launchd still sends its KILL 60 seconds after its TERM, and an update's watch
  35 after its own.
  The app's own quit gives up after four minutes.
- **A new disk has a journal** (ext4's, ordered) from 0.114 on, for what no code can put in
  order: a crash of Visor or the Mac. The image's copies with one are in
  `templates/journaled/`; one in `templates/` itself is from before, and is
  never cloned again. A disk made before 0.114 stays as it is, without one,
  until it's replaced (another size, another image).
- **After each stop the log says how the disk was left** ("container
  visor-sessions: its disk is clean, with a journal": every line of the engine's
  names its container, as both stop side by side), read from the file's own header
  (DiskHeader), or that it isn't known: its header can't be read, or its VM is
  still there. Visor never repairs one.
- **Tried for real** by `//tools/read_only_disk_trial` on a Mac that can make
  a VM, in a folder of its own: with `--quit` each way Visor ends, the disk's
  header read before and after; without it the read-only disks.
- **While it runs** the disk is written out every half a minute, so a crash of
  Visor or the Mac loses little. One that fails is said, and tried again after
  five minutes.
- **A disk that may be damaged is said, and started all the same:** Linux has
  counted errors on it, or it has no journal and was still mounted when its VM
  last ended. A real-sized disk with no readable ext4 header at all is taken
  as damaged too (the worst there is), so it's set aside, not deleted, when
  it's replaced. The header is read before each start, after each stop and every
  five minutes; the warning is in Settings, the log and `GET /api/container`
  (`disk`, with `keptOnReplace` where replacing it sets it aside rather than
  deleting it). **A damaged disk is set aside to recover from, not deleted,
  when it's replaced** (New Disk, or another size or image): it goes to
  `<container>/kept/<digest>-<GiB>-recovery-….ext4` with its record beside it,
  and never comes back by itself — Settings lists it, to recover what matters
  from and then Delete…. Each session in it is told once, with the next words
  its agent is given.
- **Its errors are counted in Settings,** with when the first and the last
  were (`disk`'s `errors`, `firstError`, `lastError`).
- **The owner is told once,** by a notification that says which container and
  what to do: at the disk's first error, or when a start finds it wasn't
  unmounted, with a journal or without. What was said is kept in the disk's
  record (`rootfs.json`, `troubleSaid`): a restart doesn't say it again, and
  a new disk starts afresh. A disk with a journal that a failed boot of
  Visor's own left so isn't announced. A dated line goes to `container-disk.log` in the
  container's first shared folder too (Sessions, or Admin). Agents can write
  there, so Visor adds only to a plain file, never through a link.

### Its devices

A container gets only the devices it needs: null, zero, full, random, the
terminals its programs open, and the kernel's log. The guest's `/dev` is the
kernel's own (Containerization mounts a devtmpfs), so this is set as it
starts:

- **No process may make a device file:** `CAP_MKNOD` is taken out of the
  main process's rights and of every exec's. Named pipes and sockets need
  no such right. Packages or archives that hold device files don't install
  or unpack whole. Its own disk is mounted `nodev`.
- **What nothing here needs is covered** (`ContainerDevices.covered`, by
  Containerization's masked paths): block devices, consoles, vsock, fuse,
  `/dev/net`, `/dev/vfio` and the like. Their names stay; a file is
  `/dev/null` and a folder is empty. Taking a cover off needs
  `CAP_SYS_ADMIN`, which nothing in it has.
- `/dev/kmsg` stays: agent-wrapper reads there which process was ended for
  memory.
- Two minutes after a start, in the background, it's **looked at what is
  left** (`ContainerEngine+Devices`): a device that is neither one of the
  usual nor covered, or a device file on the container's own disk (not the
  shared folders), is named in Visor's log. Nothing is stopped or deleted.

### The files it keeps open

macOS keeps a file open for every shared file or folder the guest has
cached, whether it was read or only listed, until the guest forgets it, and
Linux forgets only when memory runs short. Claude Code lists its whole
session folder as it starts (`rg --files --hidden`), so a start of the
containers can hold hundreds of thousands. One process may have 245,760
open (`kern.maxfilesperproc`; a container's VM is one), and the whole Mac
491,520 (`kern.maxfiles`), after which programs all over it fail.

So the engine looks at the Mac's count every five seconds
(`ContainerEngine+OpenFiles`). Over half of what one process may have, or a
quarter of the Mac's, whichever is less, it has the guest drop its cached
files: `vm.drop_caches`, set by the VM's own init at the host's word, as
`/proc/sys` is read-only to the agents. Nothing open or unwritten is
touched. It waits 15 seconds before the next, as agents starting together
can fill the table within a minute; after one that frees little, two
minutes, and twice as long each time (an hour at most), unless the count
has risen a good deal since. A drop that fails or doesn't answer is given up on after
20 seconds. Visor's log says the count before and after.

### Egress: the relay

- `HostRelay` listens on `run/relay.sock` in Visor's data folder (a folder
  of this user's alone; a socket's path must be under 104 bytes), carried
  into the guest at `/run/agent-proxy/relay.sock`
  (`UnixSocketConfiguration(direction: .into)`).
- Each connection on it is a TCP stream to **agent-proxy's relay port** on
  loopback (in the same process: agent-proxy is folded into the server
  agent), begun with the PROXY v2 header naming the container (TLV 0xE1,
  `visor-sessions`) and proving the relay (TLV 0xE2, the relay's token,
  `agent-proxy/relay-token` in the server's secrets, read again each
  minute), then spliced both ways. agent-proxy applies the egress policy,
  the GitHub gate and the egress log.
- **The relay port:** turning the container on gives agent-proxy one when
  it has none (`agentProxy.relayPort`, kept in the settings): 7438 if it's
  free, else the first free of 7440–7498 and 7500–7599. Never Visor's own
  7433, 7434 or 7439 (nor the MCP pass-through's, if it's moved), and never
  7499, Shireworks' relay on the Mini, which may be free only while
  Shireworks is stopped. agent-proxy is started again with it at once.
- **The egress check:** before the boot, the relay-client link check
  (ToolsFolder's rule on the staged copy); after it, `relay-client check`
  run in the guest, which asks agent-proxy's health (`GET /` through the
  relay's socket: nothing resolved, nothing on the internet). Three tries.
  If either fails, or there's no relay port, the container is **no
  egress**: processes (session starts) are refused, and Start (Check Again)
  runs the check again.

### The driver link

Visor's driver (agent_protocol's `AgentDriver`, gRPC on 127.0.0.1:7434 in
the server) is carried in on **a socket of its own**, not through
agent-proxy:

- On the Mac, a `UnixBridge` (HostRelay's other half: the same accept
  loop, splice and connection cap) listens on `run/driver.sock` beside the
  relay's socket, and joins each connection to the driver's port with
  **no PROXY header**: the agents' JWTs (each wrapper's, handed over on
  its standard input, shown as `authorization: Bearer` on every call) say who they are, as on the Mac.
- It's carried into the guest at `/run/visor/driver.sock`, and started and
  stopped with the relay.
- In the guest, relay-client's `--forward 7434=/run/visor/driver.sock`
  (`LoopbackForward`) listens on **127.0.0.1:7434** and joins each
  connection to that socket. Loopback is what relay-client's nat chain never
  redirects (`ContainerNetwork.excluded`, 127.0.0.0/8, which the chain's
  `ip daddr 127.0.0.0/8 return` and the redirect listener's own refusal are
  both made from, and `ContainerNetwork.isRedirected` tests), so these
  connections never reach agent-proxy.
- So **`AGENT_DRIVER_URL=http://127.0.0.1:7434`** inside, the same as on the
  Mac, with no `*.agent.internal` name, and it **works with agent-proxy's
  relay down** (`//tools/e2e/container` checks it with agent-proxy
  stopped). A driver that doesn't answer closes the guest's connection,
  and the wrapper dials again (1 s, doubling to 30 s).

### A session's agent-wrapper

`ContainerEngine.startWrapper(session: ContainerSession)` execs
`/opt/visor/bin/agent-wrapper` in the session's working folder, its output
to `sessions/logs/<session>.log`, with the environment a runner gives it
(agent_protocol's README; Shireworks' `AgentRunner.environment` and
`ExecAgentHost`), over the image's:

| Variable | Value |
| --- | --- |
| `AGENT_ID` | `<agent uuid>@<dispatcher URL>` |
| `AGENT_JOB` | The job's JSON (WrapperOptions' keys: `agent`, `dispatcherURL`, `title`, `prompt`, `labels`, `driverURL`, and `harness`, `model`, `effort`, `workingDirectory`, `resumeSessionID`, `skipPermissions` only when set). Never the token. |
| `AGENT_DRIVER_URL` | `http://127.0.0.1:7434` |
| `AGENT_DISPATCHER_URL` | Whom it reports Started, Completed and Failed to, when it has one |
| `AGENT_RUNNER` | `visor-sessions` unless the session says |
| `AGENT_TOKEN_FD` | `0`: the agent's JWT is the wrapper's standard input (the exec writes it, then closes it), never a variable (agent_protocol#17, below) |
| `AGENT_SESSIONS_DIR` | `/Volumes/Sessions` (a job with no folder works in `<it>/Claude/<agent>`) |
| `AGENT_SOURCES_DIR` | Where a resumed session's sources are cloned, when given: never for the container runner's sessions, which are given none |
| `AGENT_WRAPPER_CLAUDE` | Only for a stand-in (a test's): the harness is the image's `claude`, on its PATH (`/usr/local/bin/claude`, npm's Claude Code) |
| `TMPDIR` | `/tmp`: the wrapper's MCP socket (`agent-mcp-*/mcp.sock`, which it hands its harness as `AGENT_MCP_SOCKET` for `agent-wrapper mcp`) on the guest's own disk, not on Sessions' share |
| `HOME` | `/root` (the image sets none; processes run as root, and the image's `IS_SANDBOX=1` lets Claude Code bypass its prompts as root) |

The session's own variables (a sign-in, `CLAUDE_CONFIG_DIR`) go in too, but
never over the `AGENT_*` contract. The wrapper is passed
`--skip-permissions` unless the job says it asks (`skipPermissions` false:
its prompts then go to the driver as `mcp__visor__approve`), as Shireworks'
container runner does. Its working folder, when it's under Sessions or the
checkouts' folder, is made on the Mac first (the guest sees it at the same
path); otherwise the exec starts in the image's folder and the wrapper makes
its own. The container runner, below, is what starts it for a session.

### Its status

`GET /api/container` (an admin's, as every REST route is) answers its state
(`off`, `starting`, `running`, `no-egress`, `stopped`), whether it's on and
whether this server can run it, its CPUs, memory and idle minutes, the
image's digest, the processes in it, the relay port, what the egress check
said, what its start is `preparing` while its image is fetched or unpacked
(minutes, with no limit), how its `disk` stands (its journal, the errors
Linux has counted), the latest errors, and, when it was stopped on purpose (Stop, or
turned off), why it's `held` stopped. `POST /api/container/start`, `/stop`
and `/restart` (stopped and started again, taking a new image if one is
pinned: what an image's update needs while sessions are in it) answer the
same after. A server without the engine (Linux, the app's own server)
answers `off`, saying why. Settings › Sessions Container shows it, with
Start, Stop and Check Again.

## Claude's sign-in

A container signs in to Claude by itself, as Claude Code is designed to:
`/login` in a session there leaves Claude Code's own credentials in the
agents' Claude folder on Sessions, which Claude Code refreshes itself. The
admin container signs in the same way, by `/login` in a session there, with
credentials of its own in its Claude folder on the Admin area: neither
container sees the other's, and all of this section holds for each. Visor
keeps no Claude credential for them, and there is no other way in.

- **Not signed in:** a Claude session in a container whose
  `<Sessions>/.claude/.credentials.json` isn't there, or has no sign-in of
  Claude's in it, starts no turn: what it's sent waits in its queue, and it
  says "The Sessions container isn't signed in to Claude. Send /login here to
  sign in; what was sent waits, and goes over then." Once the container is
  signed in, from this session or another, what waited goes over by itself. A
  session by Ori needs no such sign-in and isn't held. A sign-in Anthropic no
  longer takes is found only by using it: Claude Code then says so itself.
- **Signed in** is that file there (at its host's path) and `claude auth
  status` in the container, asked last, saying `loggedIn`. The server asks
  (at most once a minute, nothing it prints kept or logged) for Settings
  (only while the container runs), before an agent starts there while it
  isn't known (starting the container, as the agent is about to), and right
  after `/login` signs in.
- **Settings:** "Claude sign-in: Signed in", "Not signed in" (send `/login`
  in a session in the container) or, while the container is stopped,
  "Unknown" (`claudeSignedIn` in `GET /api/container`, and in
  `GET /api/container/admin` for the admin container's section).
- **On the way out:** their requests to api.anthropic.com go through the
  relay, where agent-proxy's **Anthropic interceptor** opens them with a leaf
  of its Anthropic authority (made once, beside GitHub's, as
  `agent-proxy/anthropic-ca.pem` and its key; constrained to
  api.anthropic.com alone, as GitHub's is to github.com). Each goes on as it
  came, with the container's own bearer; one without is answered 401 in
  Anthropic's own form, saying to send /login. Each is a line of the egress
  log (route `anthropic`), without its headers or body.
- **The shared token of before (0.69 to 0.108):** agent-proxy kept a `claude
  setup-token` token (or several, by name) and put it on the requests of
  agents not signed in. From 0.109 nothing reads it, sets it or says it's
  there. One kept stays with the server's secrets until it's removed:
  `agent-proxy secret-remove claude/oauth-token` (`claude/oauth-token/<name>`
  and `claude/accounts` too, where there were several).
- **The authorities in the guest:** agent-proxy's two certificates (GitHub's
  at `agentProxy.caCertificate` or `agent-proxy/ca.pem`, Anthropic's at
  `agent-proxy/anthropic-ca.pem` in the data folder; public, never a key)
  are staged at each boot in `sessions/trust/` on the Visor volume and shared
  read-only at `/opt/visor/trust`, and, before the egress check, made the
  guest's system trust (copied into `/usr/local/share/ca-certificates` and
  `update-ca-certificates`), so git and curl take the GitHub gate's leaves
  as Claude Code takes the Anthropic ones. Each is constrained to its own
  names: trusting them trusts nothing else.
- **Bazel** has a Java of its own with its own list of authorities, so
  right after that `visor-agent-host bazel-setup` (BazelSetup) writes, afresh
  at each start, a Java trust store of the system's certificates,
  `/etc/visor/cacerts.jks` (JavaTrustStore: no Java or keytool needed), and
  `/etc/visor/bazelrc`, which points Bazel at it and ends with the settings'
  own lines (`bazelrc`, under Settings). The image's `/etc/bazel.bazelrc` is
  made to `try-import` it, so a repository's and a person's bazelrc win. It
  covers what Bazel downloads itself; a program a rule starts (git, curl,
  another Java) has its own trust. A Bazel server already running before an
  authority changed needs `bazel shutdown`.
- **`/login`** in a session placed in a container signs in that
  container itself: `claude auth login` runs there (as the server's own
  `claude -p` does), with the agents' Claude folder on Sessions, or on the
  Admin area in the admin container (`CLAUDE_CONFIG_DIR`).
  Its page is shown in the session as on this computer, and the code the page
  gives is sent back to it (the command reads it from a file under
  `.visor-commands/`, made 0600 and removed after). The credentials are
  Claude Code's own, in that folder; they never pass through the server.
  Signed in, the server asks `claude auth status` again and restarts the
  session's agent on it. A Codex session in the admin container is told there is
  no Codex sign-in there yet.
- **Another account.** A container's sign-in is one file for all its
  Claude agents, but a running agent goes on with the account it started
  with. When `/login` (or `claude auth login` there) signs in to another one,
  the server notices within 30 seconds and starts each agent again on it, on
  the same conversation: an idle one at once, a working one when its turn
  ends, one with something running in the background once that has ended. A
  session that has to wait is told so. It compares the account's ids in
  `.credentials.json`, so a token's refresh restarts nothing. An agent that
  started before its container was signed in is moved onto the sign-in the same way.
  The Sessions container's Codex agents move the same way, after each `/login`
  there (the same account's too) or when `auth.json` there names another
  account; the server's own refresh of the sign-in moves nothing. A native
  session's other agents are left running: they use a new sign-in from their
  next start.
- **gh in the container** (from 0.71.1): its agents (and the server's own
  `claude -p`) have `GH_TOKEN=visor-agent-proxy`, a placeholder, so gh sends its requests without a `gh auth login`; it is
  never a GitHub credential. agent-proxy's GitHub gate (docs/agent-proxy.md)
  takes off whatever authorization gh or git sends and puts the auth token
  (`github-token`) in its place. With no token configured, reads of the
  allowed repositories go on anonymously, as reads of public repositories
  outside them always do: `git clone` and `git fetch`, `gh api` and gh's
  other REST reads of a public repository work; writes (`git push`, `gh pr
  create`, a comment) are refused, saying where the token is set. GitHub's
  GraphQL API takes no anonymous request, so gh's commands that use it (`gh
  pr view`, `gh repo view`, among others) need the token.
- **git's identity in the container** (0.72.1; Logan's container test on
  0.71.1 found `git commit` failing there: "unable to auto-detect email
  address (got root@visor-sessions.(none))"): with the GitHub App's secrets
  kept (`github-app/key` and `github-app/id`, docs/agent-proxy.md), each
  agent started in the container has `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`,
  `GIT_COMMITTER_NAME` and `GIT_COMMITTER_EMAIL` set to the App's bot,
  `<slug>[bot]` and `<id>+<slug>[bot]@users.noreply.github.com` (for
  logan-shire-agent, `logan-shire-agent[bot]`), so its commits are the
  App's on GitHub, as its pushes are. agent-proxy finds it (`GET /app` for
  the slug, `GET /users/<slug>%5Bbot%5D` for the id) once for the App's
  secrets, at its start, and the server asks it as each agent starts
  (waiting ten seconds at most). The agents carried on at the server's
  start wait for agent-proxy too, folded in just after it (0.73: before,
  they had none): the server is told before it starts that agent-proxy is
  to come, and the ten seconds cover its fold-in and its answer. Without
  the App (the auth token alone), or
  when GitHub didn't answer, none is set, as before, and agent-proxy's log
  says why, once: `agent-proxy: github: no git identity for container
  agents: <why>`; such an agent sets its own (`git config user.name` and
  `user.email`) to commit. The server's own `claude -p` there isn't given
  one; sessions on this Mac keep its user's own git config.
- **A shallow clone breaks a bare `gh pr create`:** `git clone --depth 1`
  implies `--single-branch`, so `remote.origin.fetch` covers the default
  branch alone, and after `git push -u` there is no
  `refs/remotes/origin/<branch>`: a bare `gh pr create` then says "you must
  first push the current branch". Clone with `--no-single-branch` (it keeps
  the depth), or `git config remote.origin.fetch
  '+refs/heads/*:refs/remotes/origin/*'`, or give `gh pr create --head
  <branch>`. (Found in Logan's container test on 0.71.1.)
- **Closing its own** (0.72.1, Logan's decision of 25 Nov 2026: "agents
  may close pull requests and issues they opened themselves"): with the
  App, `gh pr close` and `gh issue close` (or a REST `PATCH` with `state:
  "closed"`) go through for what its bot opened, and are refused for
  anyone else's; reopening stays Logan's (docs/agent-proxy.md, The GitHub
  App, Closing its own).
- **`--author @me` finds nothing:** with the App's installation token there
  is no user to be `@me`. Name the App: `gh pr list --author
  app/logan-shire-agent` (`app/<slug>`). (Found in the same test.)

## OpenRouter's key (0.106)

A harness that runs on OpenRouter needs a key, which no agent sees. The owner
types it in Settings › Sessions Container on the Mac: Visor asks OpenRouter
about it first (`GET /api/v1/key`), refuses one that can manage other keys,
and keeps it in the data-protection keychain or not at all
(`agent-proxy/openrouter/key`: OpenRouterKeyStore). No API sets or reads it.

In the Sessions container, `http://openrouter.agent.internal` is agent-proxy's
own (OpenRouterGateway). It speaks plain HTTP, since the stream never leaves
the Mac, and sends each request on to openrouter.ai over TLS with the key in
place of what the agent sent.

- **Who:** streams the relay proves to be the Sessions container's. The admin
  container's are refused.
- **What:** `GET` of `/api/v1/key`, `/api/v1/models`, `/api/v1/models/user` and
  `/api/v1/ori/launch-settings`; `POST` to `/api/v1/messages`,
  `/api/v1/messages/count_tokens` and `/api/v1/responses`. Any other method or
  path, however written, is refused. The key's status comes back without the
  account's ids.
- **Sent on:** without the agent's credentials, cookies and proxy headers.
  Redirects aren't followed. Answers stream; the key is masked in their
  headers and in an error's body.
- **Turned down (401):** the key rests a minute, longer each time, then one
  request asks again; the session and Settings say so. Only a request whose
  answer shows whether the key is good asks (not the list of models, say).
- **No credit (402), or a spending limit reached (403):** passed on, in words.
  A key's own limit, once spent, is a 403.
- **Logged:** a line of the egress log each, route `openrouter`: method, path
  and whether it went on.

### Ori sessions

New Session offers Ori Claude and Ori Codex in the Sessions container where
its image has `ori` and a key is kept (`routes` in the container's status,
with each one's models, asked there while it runs; Codex's once a week for an
image, as `ori codex` starts with a very small request the key pays for). They start and move in as
Claude Code and Codex do (`route: "ori"`), by the wrapper's `ori-claude` or
`ori-codex`, with `ORI_OPENROUTER_BASE_URL=http://openrouter.agent.internal`
and a placeholder for the key. Without a key, or without `ori` in the image, they are refused,
saying which, never started as plain Claude Code or Codex. In the admin
container they always are.

The agent answers with every model the key may use, some hundreds, open ones
included. Visor puts a few in front, its maker's own and the eight open models
used most, each of another maker, and the rest under All Models; each shows its
maker, its price per million tokens and whether its weights are open
(`OpenRouterModels`, from OpenRouter's public list, which the Mac asks for
without the key or anything of its own, only where there's an Ori to offer).
Search for "open weights" or "free" there. Visor adds no model the agent didn't
name, leaves its default as it is, and never switches to a model by itself.

### Who sees what an agent sends

The same model often runs at several providers, and some keep what they are
sent or train on it. agent-proxy puts OpenRouter's own preferences on every
request that runs a model (`OpenRouterPrivacy`), in place of any the agent gave:

- `data_collection: "deny"`: no provider that collects what it's sent for
  training;
- `zdr: true`: only providers that keep nothing (Zero Data Retention), for every
  model but Anthropic's and OpenAI's own. Some of those, such as Claude Opus 5.6,
  have no such provider, and they are the companies Claude Code and Codex send to
  anyway.

A model that no such provider runs isn't offered in the container (All Models
says how many, and why); asked for by name, OpenRouter answers an error. The prices shown there are the least those
providers ask. OpenRouter counts some endpoints that may keep a request to look
into abuse, never to train, as keeping nothing, unless its privacy settings
(openrouter.ai/settings/privacy) say **ZDR only**. Search and other tools that
OpenRouter runs itself aren't covered. Nor is counting a conversation's tokens
(`/api/v1/messages/count_tokens`), which carries all of it: OpenRouter doesn't
document that call, so whether it counts itself or asks a provider isn't known.

A request that agent-proxy can't read, or that names its model, models,
fallbacks or provider twice, isn't sent on: OpenRouter might read it another way.

An agent directly on a Mac talks to OpenRouter itself, and Ori has no setting for
this: there only the account's privacy settings count.

### What an agent can do with the key

Any agent in the Sessions container, by Ori or not, can send OpenRouter
requests through agent-proxy, so it can spend up to the key's limit without
asking, on any model the key may use, and what it sends goes to OpenRouter
and that model's provider. It can read how much the key has spent and has
left. It can't read the key, use it from elsewhere, or list, make or change
keys. So make a key for this alone, with a spending limit at OpenRouter;
Settings shows the limit and what is spent, and says when there's no limit.
An agent directly on a Mac uses that Mac's own OpenRouter sign-in.

## MCP in the container (0.72.1)

Logan, 25 Nov 2026: "oss should not exist anymore. we can install gh in the
container and proxy the outbound requests to github adding logan-shire-agent
auth. agents can talk to the visor and nimbus mcps as well which are proxied
through visor to authenticate them just adding the headers visor saves in its
keychain." So a container's agent has Visor's own tools (from the driver, as
before) and **Nimbus's MCP alone** of the servers this computer passes on:
`nimbus` (the MacBook's, VMs and containers) and, beside it, `nimbus-devices`
(the Mini's devices-only Nimbus, the lab's phones: its `lease` with
`platform: device`, and that lease's calls to the same server), until Nimbus
forwards device leases itself (Nimbus, 27 Nov 2026).
This replaces the 16 Nov rule (no passed-on servers in a container) for
Nimbus only. gh there is the gh CLI, through the GitHub gate with the
logan-shire-agent App's tokens ("gh in the container", above), never gh_mcp.
oss is retired, and Shireworks' MCP is Nimbus's now.

A native session gets the servers through Visor's server, which calls
agent-proxy's MCP pass-through on loopback (7439) showing the sessions' token
(`mcp/token`). A container's agent reaches Nimbus's from the pass-through
itself, through the relay, and never holds `mcp/token`, Nimbus's own header
(`mcp/nimbus/<header>`, which the pass-through adds from Visor's secrets as
it does for a native session's call), or any other credential that outlives
its agent:

- **The reach:** agent-proxy's own dial-in, `mcp.agent.internal:80`, joined
  to the pass-through's loopback port (7439, or `agentProxy.mcp.port`), made
  wherever agent-proxy runs the pass-through beside the relay
  (docs/agent-proxy.md). It reaches the pass-through alone: no other port of
  that name, and nothing else on loopback. A server is at
  `http://mcp.agent.internal/mcp/<name>` in the container (relay-client's
  redirect makes the connection a CONNECT through the relay).
- **The servers:** Nimbus's alone, and only where the pass-through serves
  it: an allowlist (`NativeMCPProxy.containerServers`, which
  ContainerClaudeMCP.served is), met with what agent-proxy's settings serve
  (an `agentProxy.mcp.upstreams` entry named `nimbus`). Never gh, oss or
  shireworks, whatever the pass-through serves; with no `nimbus` upstream
  (this Mac, until Nimbus's rename adds it), nothing. It goes where every
  Claude in the container reads it, its user MCP servers: `mcpServers` in
  its Claude folder's `.claude.json` (`<Sessions>/.claude/.claude.json`),
  where Shireworks' `shireworks` entry was. agent_protocol's wrapper starts
  its Claude with `--mcp-config` naming Visor's server (`visor`) alone, and
  a job can't add to that, so this is the place. The engine writes it at
  each boot, before anything runs in the guest (so no Claude there writes
  the file meanwhile), and only when that changes the file
  (ContainerClaudeMCP). The entry is `{"type": "http", "url": "http://mcp.agent.internal/mcp/nimbus",
  "headersHelper": "/opt/visor/bin/visor-agent-host mcp-headers"}`: no header
  of its own, no token. An entry with that helper is Visor's: set by its
  name over whatever was there, and taken out once it isn't given (so an
  entry for gh or oss written before is gone at the next boot); every other
  entry, and the rest of the file, is left as it was.
  A change to agent-proxy's settings takes a restart of the server, as
  agent-proxy's does, and so a new boot.
- **The auth:** the agent's own token. Claude runs the headersHelper as it
  connects to each server (at its start, and on a reconnect, `/mcp`'s
  among them) and keeps those headers for the connection: there is no
  refresh interval. It runs it again when a call answers 401 or 403 only
  where the helper gives the server's `Authorization`; without one, a 401
  sent it to OAuth instead (Dynamic Client Registration, which the
  pass-through refused too: "Dynamic Client Registration rejected (HTTP
  401): No sessions' token for this proxy", on the Mini, 0.72.3, an hour
  after the agent started).
  `visor-agent-host mcp-headers` asks the agent's wrapper on its MCP socket
  (`AGENT_MCP_SOCKET`, the one `agent-wrapper mcp` uses) with one JSON-RPC
  request, `visor/passThroughHeaders`. The wrapper relays it to Visor's
  driver as it does any of its harness's MCP, over the stream its own token
  opened, and the driver (DrivenMCP) answers for that agent:
  `{"headers": {"X-Visor-Proxy": "<token>", "Authorization": "Bearer <token>"}}`,
  a fresh JWT of the container runner's (`visor.runner-agent`, naming the
  session and the agent, scope `mcp` alone, so it can't open the driver's
  Connect). It lasts a week (AgentTokens.passThroughLifetime), as long as
  its agent may run, not an hour as the wrapper's own does: a token is
  checked at each call, so it is no one's once its agent ends or is let go,
  or its session isn't live, whatever its `exp`; an emergency rotation of
  the signing keys ends it at once, an ordinary one a day on, and the
  helper, run again on the 401, gets a fresh one. The `Authorization` is
  there for Claude alone: the pass-through reads `X-Visor-Proxy`, and
  sends neither on (an upstream's own `Authorization` is agent-proxy's to
  add). The helper
  prints that object, and nothing is kept: no file, no variable, no command
  line has the token. The pass-through takes `X-Visor-Proxy` as before: the
  sessions' token, or else a JWT-shaped token it asks the server about (in
  the same process: the server agent runs both). That token is taken while
  it's this server's, unexpired, allowed MCP, and names an agent the
  container runner runs now (not let go) and that agent's live session
  (ContainerRunner.passThroughSession). Its call then goes on as that
  session's, and to Nimbus's alone: a container's token on any other path
  (`/mcp/gh`, `/mcp/oss`, `/mcp/shireworks`) is refused (403). Any
  `CLIENT_ID` it sent is replaced by its session's id, an
  upstream's `$SESSION_ID` headers are filled with it, and one naming
  anything else of the session (`$SESSION_TITLE`, `$SESSION_REPOSITORY`) is
  left out; the upstream's own headers, plain and secret, are added just as
  for a native session's call. So Nimbus knows the caller by its token, not
  its word. An
  expired, forged or other session's token, a native session's, or one of an
  agent that has ended, is refused (401). The wrapper's own token (its
  job's, MCP among the rest) is taken too; the harness is given its own, for
  MCP alone. A refusal is said in agent-proxy's log (`the MCP pass-through
  refused a call to /mcp/nimbus of agent <id> (401): <why>`: no header, an
  expired token, one not this server's, one of no agent running now, or no
  answer in time), once for each agent and reason until a call of that
  agent is taken again, and never with the token.
- **What doesn't change:** a native session's MCP. It is still Visor's
  `visor` server alone, its passed-on servers through it (`gh__pr_create`,
  each of them, as before),
  with the sessions' token Visor's server holds. A container's agent's own
  Visor tools are still Visor's alone from the driver. The server's own
  `claude -p` in the container reads the same file, but has no wrapper to
  ask, so Nimbus's doesn't connect for it; it doesn't need it.
- Only the server agent (`Visor --server`, where the container runs) gives
  agent-proxy the server to ask. agent-proxy as a launchd job, or in
  visor-server on Linux, takes the sessions' token alone, as before.

## Its Claude's instructions

Every Claude in the container reads its Claude folder's CLAUDE.md
(`<Sessions>/.claude/CLAUDE.md`, CLAUDE_CONFIG_DIR's), as a user's
`~/.claude/CLAUDE.md`. At each boot, before anything runs in the guest, the
engine makes one where there's none (ContainerClaudeInstructions; Logan,
26 Nov 2026): it imports the checkouts' AGENTS.md
(`@/Volumes/Sources/AGENTS.md`, the checkouts' folder's), the rules the
agents working there keep, and says, in a few lines, that the agent runs
in the container, where its folder is, and that nothing is cloned for it:
it clones what it needs into the checkouts' folder and pushes what it does
there. One there already, or a link by that name, is never written over;
none is made while the container shares no checkouts' folder, which the
import needs.

## Searches in the Sessions folder

Claude Code (2.1.356) lists its session's whole folder at every start, with
`rg --files --hidden`: each clone's .git with it, thousands of files, each
one the VM then keeps open on the Mac. At each boot the engine makes
`<Sessions>/.ignore` where there's none (SessionsIgnore), which ripgrep
reads for every folder below: `.git/` is left out. One there already is
never written over. A search that names a .git folder still looks in it.

## Placing sessions (the container runner)

A session is **on this Mac** or **in this Mac's Sessions container**; another
Mac is another server, reached by Migrate…. `SessionInfo.placement` says
which (`host`, `container`, or `runner` for one a dispatcher's runner
claimed, deprecated), from a 0.64 server. The runner is the server's
(VisorServer+ContainerRunner, ContainerRunner): Visor starts each session's
agent in the container itself, so nothing claims a job, and the dispatcher's
queue isn't used. The driven-session code a runner's agent had is the same:
its process is the wrapper's stream (DrivenProcess: rows, mail as `@@from`
turns, approvals, interrupts), its MCP from the driver is Visor's own tools
alone (Nimbus's comes from agent-proxy's pass-through: MCP in the
container, above), and a
move back is a hand-back (agent_protocol 0.5.0's `ReturnConversation`, the
intake's containment and caps).

- **Move to Container** (`POST /api/sessions/<id>/moveToContainer`):
  refused while the container can't take sessions (off, no egress), for a
  session that's archived, mid-turn, not Claude Code's, has no conversation
  yet, or whose own folder is a repository outside the container's folders
  with work not pushed. Otherwise its agent here is ended and one is started in the
  container on the same conversation (the driver's `Conversation` sends it
  down, with Claude's memory: the project's, where Claude Code keeps it
  here, placed under the project Claude Code keeps the memory of its
  folder there under). A session working under a folder the container
  shares (Sessions, the checkouts' folder) keeps its folder; any other
  works in a folder of its own, `<Sessions>/Claude/<id>`, empty, and is
  told so. Nothing is cloned for it (Logan, 26 Nov 2026): its agent
  clones what it needs into the checkouts' folder itself. (Before, the
  repositories its transcript ran git in or edited under the home folder
  were cloned there: Overcast, moved from another Mac, was given a
  checkout of this Mac's its transcript named, isomer.) Its own folder's
  repository stays on the Mac, so one with work not pushed is refused
  until it is. Its prompts are skipped (the container is its sandbox),
  and asked again once it's back. One whose agent can't start there comes
  straight back, saying why. Answered once its agent has started.
- **A new session in the container** (`POST /api/container/sessions {title,
  model, effort, text}`): a Claude Code session in a folder of its own,
  `<Sessions>/Claude/<id>`, its first message `text`.
- **Its agent:** `agent-wrapper` exec'd by the engine (startWrapper, with
  VisorContainerRunner's `ContainerSession(agent:)`), a new agent id each
  time, with a token of its own (a JWT for `visor.runner-agent` naming the
  session and the agent, refreshed over its stream) that the driver checks
  on every call (DrivenAgentDirectory: the runner's agents, else the
  dispatcher's), its conversation (`resumeSessionID`: the one its wrapper
  last said, kept with the session's move), and `CLAUDE_CONFIG_DIR`
  `<Sessions>/.claude`: what it says survives the container, and the host
  reads it.
- **Its end**, unless it was let go (Stop Agent, Restart Agent, Move Back,
  archived or removed), starts its next agent there: the container
  restarted under it (a crash, `/restart` for an image's update) or its
  wrapper ended. Three quick ends in a row (within a minute of starting)
  stop it instead, and so does a container held stopped or unable to take
  it, each saying why; Start Agent tries again. After the container's own
  restart, or its stop and start, the next agent is told of a turn that was
  cut short, or of what it had running in the background, and gets what was
  sent meanwhile. So is one started by hand after that, and one whose agent
  ended at work by itself, with why (the memory limit, say). After three such
  ends in a row, none finishing a turn, the next isn't sent back to that work,
  and a notice says so. An agent that couldn't be
  started is tried again after 5, 30 and 120 seconds before its session
  stops, unless it was refused. An agent let go that hasn't
  ended within 10 seconds (30 after a hand-back) is sent TERM, then KILL.
- **Migrating it to another computer** is refused while it's in the
  container (`POST /api/migration/offer` answers 409: move it back first),
  as the offer reads this Mac's Claude folder and would leave its turns
  there behind.
- **Move Back** hands its conversation back into this Mac's Claude folder,
  under the folder it comes back to, and it carries on from it here. A
  session whose agent isn't running there (stopped) has one started to hand
  back. Nothing returned in time, it carries on from where it was before it
  moved, saying so.
- **A server's start** (its update, a crash: from 0.72.1 the server is
  Visor.app's process, so a crash of Visor, which launchd answers by
  starting it again, is one) takes the container down with it: once the
  engine is given, each session placed there whose agent ran
  has its next agent started, on its latest conversation, and one whose turn
  was cut short is told to pick it up, as a host session is. The sessions
  placed there keep it from its idle stop, and start it with the server
  (`placedInContainer`).

**In the clients** (visor_ui's MigratePlaces, from a session's context
menu): **Migrate…** asks where the session goes, saying where it is, and
offers each place but that one: its computer ("‹computer›": Move Back),
that computer's Sessions container ("‹computer›'s Container": Move to
Container, offered while `GET /api/container` says it takes sessions,
asked on connecting and after each move), then any other computer
connected now that migrates (the Migrate sheet, as before; for a session
in the container, shown disabled, the sheet saying to move it back first,
as the server refuses it). It's a button
and a sheet (an alert on the Mac shows three buttons at most), not a menu within the context menu, which only Apple's
SwiftUI draws. The admin container's place asks next how long the session
stays, on a sheet (AdminMoveSheet): 1, 8 or 24 hours, or until it's moved
out. Move to a Runner (the dispatcher's) is no longer
offered. A session's row marks where it runs: a box, "In the Sessions
container", for one placed there (SessionPlaceMark, from
`SessionInfo.placement`). **New Session** (ComposeSessionSheet) asks where
a new conversation runs while the computer's container takes sessions
(`compose-place`): "‹computer›", as before, or "‹computer›'s Container",
a Claude Code session with no folder to pick (the server's
`<Sessions>/Claude/<id>`), its model and effort chosen there, started by
`POST /api/container/sessions` (AgentServerConnection's
`startInContainer`). It opens once its agent has started there; the
server's refusal (the container off, without egress, its agent unable to
start) is shown in the sheet, which stays open.

**Its token, never in the agent's environment** (agent_protocol#17): every
process in the container runs as root, so any of them can read the
environment another began with (`/proc/<pid>/environ`), whatever it later
unsets: a session's harness (Claude, which a prompt can steer) could take
another session's wrapper's token from there and drive Visor as that
session. So the token goes in no environment:

- `wrapperExec` sets `AGENT_TOKEN_FD=0` and gives the exec the token as its
  input (`ContainerExec.input`), which `ContainerizationMachine` hands
  Containerization as the process's standard input (`InputBytes`: the
  bytes, then the end; Containerization closes the guest's end once its
  stream ends). The wrapper reads it to the end, and its standard input is
  /dev/null after. Containerization's exec takes no descriptors but the
  three standard ones, and a file (`AGENT_TOKEN_FILE`) would be readable by
  every root process there until the wrapper deletes it (0600 stops no
  root), so it's the standard input.
- The wrapper makes itself undumpable (`PR_SET_DUMPABLE` 0) before it
  reads it, so the others are refused its `/proc/<pid>/environ`, `fd` and
  `mem` (EACCES). That holds against root only without `CAP_SYS_PTRACE`:
  an exec has Containerization's default capabilities but `CAP_MKNOD` (the
  OCI set, which leaves it out; `CAP_NET_ADMIN` is relay-client's alone),
  and must keep them so.
- Its refresh is unchanged: the driver sends a fresh one down the stream
  (`DriverMessage.token`), which never touches the container's files.
- `hidepid=2` on the container's `/proc` (Containerization's
  `defaultMounts()` mounts it with no options; a mount of Visor's could
  replace it) would hide only what `ptrace` checks refuse, which is the
  undumpable wrapper already: with every agent root, it adds nothing until
  the harnesses run as a user of their own.

The token is the session's alone, for an hour, and only for the driver
(never the REST side). This needs agent-wrapper 0.6 (agent_protocol's
release with #17, pinned in Package.swift and
third_party/swift_packages): 0.5's ignores `AGENT_TOKEN_FD`, so its agents
would start with no token, and the driver would refuse them.

### Codex sessions

New Session in the Sessions container offers Codex beside Claude Code,
where the server's container status lists both (`agents`; a server from
before says nothing, and the sheet offers Claude Code alone).
`POST /api/container/sessions` takes `agent: "codex"`, and `route: "ori"` for
either ("Ori sessions", above).

- Its agent is agent_protocol's wrapper with the `codex` harness (`codex
  app-server`), in `<Sessions>/Codex/<id>`.
- Its Codex folder is on Sessions, `CODEX_HOME=<Sessions>/.codex`. The
  server makes it (0700) on the volume before the first start, since Codex
  refuses a `CODEX_HOME` that isn't there. It is the container's own,
  shared by its Codex sessions, never this computer's `~/.codex`.
- `AGENT_IN_CONTAINER=1`, so the wrapper gives Codex full access there:
  the container is its sandbox. It has gh's placeholder and agent-proxy's
  authorities, as Claude does.
- Its MCP servers: Visor's own, from the wrapper; and Nimbus's through
  agent-proxy's pass-through (from 0.92, with agent_protocol 0.18.0), as
  Claude's agents there have it. Codex reads no `.claude.json`, so its
  job names them (AGENT_JOB's `mcpServers`): each at its URL there,
  `http://mcp.agent.internal/mcp/<name>`, its bearer read from
  `VISOR_MCP_TOKEN`. That holds the agent's own token for the pass-through,
  minted as it starts: for MCP alone, its session's, and no longer taken
  once its agent ends.
- Signing it in is `/login` in a Codex session there (below, "Codex's
  sign-in").
- **Moving** (from 0.92; the status lists `moves`, and older servers move
  Claude Code sessions alone): Move to Container takes a Codex session's
  thread with it. Its rollout, `sessions/<year>/<month>/<day>/rollout-<stamp>-<id>.jsonl`,
  is copied from this computer's Codex folder to the same place in the
  container's, before its agent here ends; without it, the move is refused
  and nothing changes. Its agent there resumes that thread. Move Back ends
  its agent there, waits for it, copies the rollout back over this
  computer's (with what it said there), and it carries on here. The
  wrapper's own hand-over and hand-back carry Claude's files alone, so the
  server copies Codex's: both folders are on this computer's disks. Only a
  rollout Codex named, as a plain file in its sessions folder, is copied
  (0600, renamed into place). The admin container takes Claude Code
  sessions alone.

### Codex's sign-in

All the container's Codex sessions share one sign-in, the container's own,
in `<Sessions>/.codex/auth.json`. Its tokens stay there: nothing of them
comes to the server.

- **`/login`** in a Codex session in the Sessions container runs `codex
  login --device-auth` there. The session is told the page
  (auth.openai.com/codex/device) and the one-time code. Open the page on
  any device, enter the code, and Codex, which polls, signs in. Then the
  session's agent starts again on it. `/login cancel` gives it up; the code
  expires after 15 minutes. In a native Codex session it does the same for
  this computer's own Codex sign-in, which its native sessions share.
- **Not signed in** (no `auth.json` there), a Codex session there starts no
  turn: what it's sent waits, and it says to send `/login`, as Claude's
  sessions do ("Claude's sign-in").
- **Refresh ahead.** Codex refreshes its sign-in itself a few minutes
  before it expires, but it sends its refresh request before it takes its
  file lock. So two sessions at that moment can both spend the one refresh
  token, and the loser is signed out (`refresh_token_reused`). So the
  server refreshes first: every 10 minutes, while the container runs and
  has a Codex sign-in, it runs `visor-agent-host codex-refresh` there
  (CodexRefresh). It takes Codex's own `auth.lock` (flock), reads
  `auth.json`, and refreshes only when the access token expires within 30
  minutes or the last refresh is over 7 days old. The request is Codex's
  (its client id, JSON, to `<issuer>/oauth/token`). It writes the new
  tokens and `last_refresh` back (0600, renamed over the file), keeping the
  rest of the file, and lets go of the lock. Codex's sessions then always
  find fresh tokens.
- It says one JSON line: `fresh`, `refreshed`, `signedOut` or `failed`,
  with the expiry, the HTTP status and the OAuth error code. Never a token
  or the answer's body. Settings › Sessions Container shows "Codex sign-in:
  Signed in" or "Not signed in", and why the last refresh failed when it
  did. A refused refresh token there means `/login` again; anything else is
  tried again in 10 minutes. Each failure is logged once.

### Updating Claude Code and Codex

The image has a version of each. A newer one can be installed in the Sessions
container without a new image, in Settings › Sessions Container. The admin
container keeps to its image's.

- **Only by a click.** Nothing is installed by itself, and no agent can do it:
  Visor has no tool for it, and the server refuses an agent's token
  (`POST /api/container/programs/<claude|codex>/install`). The newest version's
  number is looked up only while Settings is open, at most once an hour. The
  row says which version this Visor was tested with, and when the newest is
  newer than that, before the click.
- **What's checked.** Visor downloads one package at that exact version from
  npm's registry, itself: npm doesn't run, nor any script of the package's. The
  registry's signature over the package's name, version and SHA-512 must hold
  against npm's public key, which is built into Visor, and the file must be the
  one signed. A package with a link, or a path out of its folder, is refused.
  Then the program is run once in the container, `--version` alone, with no
  sign-in or secrets handed to it, an empty home folder and a minute at most.
  Only once it has said the right version can it be used. Whatever goes wrong
  before that changes nothing, and the row says why.
- **What this doesn't prove:** that the maker's own npm account wasn't taken
  over. The signature shows that npm published exactly this file. Building an
  image with npm has the same limit today. And the first run, `--version`, is
  as the container's root, as its agents are: no sign-in is handed to it, but
  it could read one there.
- **Where it is.** `Containers/sessions/agents/<claude|codex>/<version>` on the
  Visor volume, shared read-only at `/opt/visor/agents`. A container started by
  an older Visor has no such folder until it's restarted. What's left of a
  broken-off download goes at the container's next start. The chosen version is
  first on the PATH of what's started in the container from then on; a login
  shell that sets a PATH of its own may find the image's. Sign-ins and settings
  stay where they are.
- **Which agents run it.** Those started from then on. One that runs keeps its
  version until it starts again. **Restart Idle Agents** first tries the version
  in a session of its own, a whole turn (a message sent, an answer read, the
  turn's end seen), which uses a little of the account's limits. If that fails,
  no agent is restarted and the session stays to be looked at: it says why
  itself, so a phone or another Mac shows it too, and Settings has a button that
  opens it. Otherwise the idle
  agents start again one at a time, on the same conversation, each once the one
  before runs, and the rest are left alone if one doesn't come back. An agent at
  work, waiting for an answer, or with something in the background isn't
  touched: it moves when its turn ends.
- **The way back.** Change Version has the version before and the image's. Both
  are on this computer already, so it works offline. After a new image Visor uses
  whichever is newer, unless a person went back on purpose. Visor keeps the
  chosen version, the one before it and any an agent runs, and removes the
  others it downloaded.

### Antigravity

Google's coding agent (`agy`), for sessions in the Sessions container only:
never on the Mac itself, nor in the admin container.

- **Installing.** It isn't in the image. Settings › Sessions Container ›
  Antigravity › Install… runs Google's own installer
  (`https://antigravity.google/cli/install.sh`) in the container, as the user
  its agents run as (`POST /api/container/antigravity/install`). It works in
  `<Sessions>/.antigravity/installing`, and the program moves to
  `<Sessions>/.antigravity/bin/agy` only once it has said its version there. An
  install that fails or is broken off counts for nothing. What the installer
  said stays in `<Sessions>/.antigravity/install.log`; it runs signed out, so
  no sign-in is in it.
- **Updates.** It updates itself. Settings shows the version it says it is.
- **Removing.** Remove… takes the program away, or its sign-in, settings and
  conversations. Its sessions' agents are stopped first, by the person.
- **Its files.** `~/.gemini` in the container leads to
  `<Sessions>/.antigravity/gemini`, so its sign-in and conversations outlive the
  container's image. The folder is its owner's alone (0700). **Any agent in the
  Sessions container runs as that user, so it can read the sign-in and could
  change the program.**
- **Signing in.** `/login` in one of its sessions runs
  `agy login --no-browser`: its page opens on the person's device, and the code
  the page shows goes back. Visor never reads the sign-in, and agent-proxy
  neither opens nor adds to what `agy` sends. What a session is sent before
  there is a sign-in waits for it.
- **Its agent.** agent-wrapper's `antigravity` harness: `agy acp`, a process for
  each session, its telemetry off. Models and efforts are those it says the
  account has.
- **Limits.** It gets no MCP server that needs a token, as it would be handed
  the token itself. Its sessions don't move to the Mac or another computer, and
  can't branch from the middle. It has no log Visor reads, so the server keeps
  a conversation's last 1,000 rows itself.

Google's addresses it uses, as seen signed out with version 1.6.4. The
container's way out is open, so this list isn't enforced:

| For | Address |
| --- | --- |
| Installing | `antigravity.google` |
| Updates | `antigravity-cli-auto-updater-974169037036.us-central1.run.app` |
| Signing in | `accounts.google.com` |
| Models | `daily-cloudcode-pa.googleapis.com` |

## The admin container (0.79)

A second VM beside the Sessions container, for the sessions its owner approves
to act with admin credentials (the admin-container design; approval and the
credentials come later). Settings › Admin Container has its own switch,
CPUs, memory and idle stop; either container may be on, or both (a Mac with
room for one VM at a time runs the admin one alone).

- **Its own VM:** named `visor-admin` (the hostname, Containerization's, and
  its agents' `AGENT_RUNNER`), its root filesystem, boot log and logs in
  `Containers/admin/` on the Visor volume; the kernel, image store,
  templates and Linux programs are shared with the Sessions container's.
  Its image is the release's unless it names its own ("Another image", above).
- **Its own relay:** sockets `relay-a.sock` and `driver-a.sock` beside the
  Sessions container's; its HostRelay stamps `visor-admin` in each stream's
  PROXY v2 header, with its own relay token
  (`agent-proxy/relay-token/visor-admin`, in the data-protection keychain).
  agent-proxy admits a stream only with the token of the lease it names, so
  a stream from the Sessions container can't pass for the admin one. One
  relay port serves both; turning either container on gives agent-proxy one.
- **Settings:** `containers.default` and `containers.admin` in the server's
  settings (a file from before, with `container`, reads it as the default's).
  The default's is written under `container` too, for a release or two, so a
  server rolled back to 0.78 still finds its Sessions container on. Over `PUT /api/settings`:
  `adminContainerEnabled`, `adminContainerCPUs`, `adminContainerMemoryGiB`,
  `adminContainerIdleMinutes`, as the Sessions container's are, and
  `adminContainerGitEmail` ("GitHub as the owner", below).
- **Its status:** `GET /api/container/admin`, and `POST
  /api/container/admin/start`, `/stop` and `/restart`, as the Sessions
  container's. Its Claude sign-in is its own ("Claude's sign-in", above).
- **No session is placed in it yet:** it starts from Settings and stops after
  its idle minutes. Approval, the moves in and out, and the credentials
  attached to its streams alone follow.

### Admin sessions

A session is **moved** into the admin container; nothing asks for it. Its
agent's GitHub and Nimbus calls there act with the owner's rights (attached
by agent-proxy on the admin lease's streams alone, never the guest's).

- **Movers:** the owner's signed-in clients (the password, or a token from
  it), the admin token, and an agent already in the admin container, with
  Visor's `move_into_admin` and `move_out_of_admin` tools: the server takes
  it as a mover only if it started that agent (by the token its wrapper
  dialled in with) in the admin container for a session with a current
  placement, never by anything the agent says, and never for a session that
  is working. The trail names it "an admin session (<title>)". Agent and
  runner tokens are refused on every REST route. There is no technical
  barrier against a native agent that holds the password: the owner relies on
  instructions there (a decision of 2026-12-06).
- **In:** `POST /api/sessions/<id>/moveToContainer {"container": "admin",
  "hours": n}`, from this computer or from the Sessions container (its
  conversation copied into the admin area as data). `hours` (1 to 168,
  optional): moved back by itself after that long. Its agent is told as it
  moves in: with hours, to call `release_admin` once its task is done;
  without, that it lives there and leaves only when the owner asks. Either
  way it asks the owner before each admin action, unless the owner has already
  given a standing OK for that kind.
- **Out:** `POST /api/sessions/<id>/moveOutOfAdmin` by any mover, or the
  session's own `release_admin`, or its hours running out: its agent there
  let go at once, then it carries on in the Sessions container if that takes
  sessions, else on this computer with its conversation taken from the
  admin area by the server.
- **The record:** each placement (who moved it in, when, until) in the data
  folder's `admin.json`, each move in `admin-audit.jsonl` (append-only);
  `GET /api/admin-sessions` lists both, of the trail the last 50 of each
  kind of call (GitHub, Nimbus, tool servers) and the last 200 of all else,
  so that many calls push no move out of sight. No agent starts in the admin
  container without a current placement, at a move, a restart or a server's
  start. `visor-admin` and `visor-sessions` are reserved: no job, runner or
  move from outside names them.

### Sessions that administer Visor

**May Administer Visor**, a switch on each session under Admin Sessions, is
off until the owner turns it on, and ends with the session's placement.

- **What it gives:** the agent's `restart_agent` restarts any idle agent of
  this computer's, though nothing of it is behind, or with `all_idle` every
  idle one, one after another; and `manage_session` changes another session's
  name, model, effort and archived state. Two more:
  - `tool_servers` lists and checks agent-proxy's entries, and makes an MCP
    server's reach smaller: fewer places, sessions off its list, more tools
    withheld, or removed (one with a list or withheld tools is the owner's to
    remove). It adds one only for the admin container, with no token, under
    no name Visor holds, at a host and port no other has; its calls never
    reach this computer itself (`elsewhereOnly`).
  - `visor_settings` shows the settings, a secret, an address or a file only as
    set or not, and sets two: whether clients keep messages, and Super
    Compact's models and sizes.
  - `visor_logs` reads Visor's own logs, by name, and changes nothing: the
    server's, agent-proxy's, the egress log, the relauncher's, and each
    container's boot and processes' (below).

  For every other agent `restart_agent` stays as it was, and the others aren't
  listed.
- **Who sets it:** the owner alone, `POST /api/sessions/<id>/mayAdminister
  {"on": true}` from Visor on this computer, with the password, or through a
  front that vouches. The admin token and every agent's token are refused,
  and no tool sets it. It is looked at in each call, beside the check that the
  asker's agent runs in the admin container.
- **What is refused:** its own session, and any other admin session; a
  restart, or archiving, of a session that is working, waits for an approval,
  has messages waiting, work in the background or a goal; a second restart
  within a minute; archiving a session with wake-ups, unless the call says to
  drop them; a new model or effort for a session that is working (it holds
  from the next turn, and leaves the permission mode alone), or together with
  archiving. One that means starting the agent again is refused for whatever a
  restart is, and never starts a stopped agent. Every start of an agent counts
  toward the minute, the owner's too. `all_idle` stops when two agents in a
  row don't come back, and its session is told how it went.
- **The record:** the switch, each call and each refusal are in the trail.
- **What it can't do:** agents in one container run as the same user and can
  read each other's files, tokens among them. The switch guards against
  mistakes; it is no wall between them.

**What `visor_logs` takes out.** The server reads the files on the Mac and
answers with text; no log's file or folder is shared with a container. Lines
are cleared first (`LogFilter`) and searched after, so a search never says
whether part of a secret is there. `[taken out]` stands for:

1. every secret Visor keeps, and every token in use that it holds in memory
   alone (a signed-in client's, say), by value (`LogSecrets`), encoded too,
   12 characters of one being enough. If one can't be read now, no log is
   given;
2. what has a credential's shape: a token of a known service, a JWT, a PEM
   block, whatever follows `Bearer`, `Basic` or `token`;
3. what stands beside a name with token, secret, password, authorization,
   cookie or credential in it; beside one with key, code or signature, a run
   of 8 characters or 4 digits, but for exit, status and error codes;
4. an address's user, password, query and fragment, and connection codes;
5. any other run of 20 or more that mixes letters and digits, unless it's a
   UUID, a session's id, a `sha256:` digest, or 40 hex digits right after
   commit, head, sha or revision.

A line that isn't text, is over 8 KB, or is in a PEM block is left out whole.
A PEM block with no end ends at the next line that begins with a time, but for
lines of base64 alone after it. Names,
hosts and folders stay, so nothing from a log belongs in a public place. The
trail has which log and which times, never what was searched for.

**Its limit:** a password or token replaced since isn't known by value any
more in an older log. The other rules take out most, but not a short old
password that stands alone, or an old sign-in token, which has a UUID's form.

### GitHub as the owner

The admin container's streams to GitHub's hosts (`api.github.com`,
`github.com`'s git, `uploads.github.com`) go on with the owner's own token,
attached by agent-proxy on the admin lease alone (the relay proves the
lease: its PROXY header is written on this computer, with that lease's own
relay token). Every other egress from the admin container follows the
Sessions container's rules.

- **The token:** the owner's apps' shared GitHub sign-in (an OAuth sign-in
  by device flow, `repo workflow`), read from the data protection keychain
  with the access group Visor.app's entitlements already list. Visor never
  signs in or out of it; signing out there signs the admin container out
  within a minute. It never reaches the guest, a file, an environment or a
  log; what's said of it is "present, scope ok" or why not.
- **A personal token instead** (0.105, optional): a classic personal access
  token of the owner's, pasted in Settings › Admin Container on the Mac
  itself (over no API), for repositories whose organization doesn't allow
  the shared sign-in's app. While one is kept it is the credential of every
  GitHub request from the admin container, and of no other.
  - Taken only once GitHub says it is the signed-in account's, with the
    `repo` and `workflow` scopes, and when it ends (asked of the owner where
    GitHub names no end). A fine-grained one is refused: it gives an outside
    collaborator nothing.
  - Kept in the data-protection keychain or not at all.
  - Ended, turned down by GitHub or unreadable, it is never passed over for
    the shared sign-in: requests are refused. One GitHub turned down isn't
    sent again for a minute, then once, twice as long each time (an hour at
    most), so a revoked one doesn't get the account limited.
    Remove goes back to the shared sign-in.
  - The owner's devices are told 14 and 3 days before it ends, and once it
    has. Admin Sessions says which credential is used and until when, and
    each write in the trail names it ("shireworks" or "personal token").
- **No gate rules:** whatever its scopes allow goes on (pushes to any ref,
  `.github/` files, pull request reviews and merges): the owner's decision of
  2026-12-06. The owner relies on instructions: agents there ask before each
  admin action, unless the owner has already given a standing OK for that
  kind.
- **Any path on those hosts:** an admin agent's calls go on to whatever path
  of them it asks for. A browser's sign-in flow (`github.com/login/…`,
  `/session`, OAuth authorizations) isn't something an admin agent should
  drive, and gains it nothing: the token is attached on the way out and
  never shown to the guest (masked should GitHub's answer echo it).
- **Never the bot's:** without the owner's token (signed out, a scope
  missing, a build without the shared sign-in) the admin container's GitHub
  requests are refused, saying why, never sent with the gate's token.
- **Commits as the owner:** the admin container's agents get the owner's
  name and the account's noreply email as git's identity (GitHub's `/user`);
  the Sessions container's keep the bot's. A check that goes by the commit's
  email (a contributor agreement's) needs the owner's own address: set it as
  "Commit email" in Settings › Admin Container (`adminContainerGitEmail` over
  `PUT /api/settings`, empty for the noreply one). It isn't read from GitHub,
  as the shared sign-in's scopes don't cover the account's addresses. An
  agent takes it at its next start, and it's never logged. A commit pushed
  with it shows it to whoever can read the repository.
- **Every write in the trail:** each REST call other than a read, each
  GraphQL mutation and each push's ref updates, with GitHub's status, is a
  `githubWrite` line of the trail, naming the sessions placed in the admin
  container then (a stream can't be pinned to one of them). Never a header,
  a body or the token.
- **In Settings › Admin Sessions:** "GitHub as You" says whom the admin
  container acts as (`GET /api/admin-sessions`' `github`: the account, or
  why it can't) and lists its latest writes.

### Nimbus as the admin

The admin container's agents reach Nimbus as every container agent does,
through agent-proxy's MCP pass-through (`/mcp/nimbus`), each call with its
agent's own token. Where that token is an admin container agent's (the agent
this server started in the admin container for a session placed there now:
never what the guest says), its calls to the MacBook's `nimbus` go on with
Nimbus' admin key in place of the ordinary credential.

- **The key:** an admin-scope Nimbus API key minted for Visor, revocable on
  its own, piped into `Visor agent-proxy secret-set admin/nimbus/authorization`
  (its value the key alone; sent as `Authorization: Bearer <key>`). On a Mac
  it's kept in the data-protection keychain alone (refused on a build that
  has none), read on this computer at a call, never shown to the guest, an
  environment, a file or a log.
- **Without it:** an admin agent's Nimbus calls go on with the ordinary
  credential, as any container agent's, and Settings says there's no key.
- **Every admin call in the trail:** each tool called with the admin key is a
  `nimbusCall` line of the trail, the session whose token made it (exact),
  the tools' names and Nimbus' status. Never the arguments (a secret's value
  goes as one), a header or the key. Settings › Admin Sessions shows them
  under "Nimbus as Admin".
- **Other tool servers:** each tool an admin session calls on an MCP server
  whose entry is for the admin container alone is a `toolCall` line of the
  trail in the same way: the session, the server, the tools' names, and the
  HTTP status, "the tool failed", or why the call never went. Never the
  arguments, the answer or a token. An answer over 256 KB isn't looked at for
  a failure. Shown under "Tool Servers". A server that other sessions reach
  too isn't recorded.

### The computer's apps (0.106)

An admin session can look at, and reopen, the apps of the Mac that its owner
names, with the tool `mac_app`. Visor names none itself: they are listed in
`admin-apps.json` in the data folder, which no container sees. Without that
file no agent has the tool. It is read at each call; an agent that was
running when it was first written gets the tool when it next starts.

```json
[{"name": "halo", "bundle": "com.example.Halo",
  "agent": "com.example.Halo.agent", "repository": "example/halo",
  "health": "http://127.0.0.1:8080/health", "reopen": "ifNotRunning"}]
```

`name` is what agents call it, and `bundle` its bundle identifier. The rest
may be left out: `agent`, its background agent's launchd label;
`repository`, where its releases are published; `health`, an address of its
own on 127.0.0.1 that answers 200 while it is well; `reopen`, what may be done
with it: nothing while it's left out or `false` (it's only shown), `true`, or
`"ifNotRunning"`. Quitting an app can end work that others count on, such as a
server in the same process, so the owner allows it for each app.

- **`show`:** whether the app and its background agent run, since when, the
  installed and the newest published version (read with the shared GitHub
  sign-in), and whether it answers. Not in the trail.
- **`reopen`:** with `true`, asks the app to quit if it runs, waits up to a
  minute, and opens it. With `"ifNotRunning"`, only opens it, and is refused
  while any process of it runs, its background agent alone too. One that doesn't quit is left as it is, never forced. Its
  background agent isn't restarted. Each one, and each refused, is a
  `macApp` line of the trail.
- **Who:** only an agent the server started in the admin container, as for
  `move_into_admin`. It gives a name from the list, never a path or a
  command. Nothing is installed.

### The admin area

The admin container shares nothing writable with the Sessions container: a
non-admin session can't plant code that runs with the admin credentials
(a Claude hook, a CLAUDE.md, an MCP server, a git hook) in anything an admin
session uses.

The sessions inside it share everything with each other: files,
conversations and rights.

- **Its own folder,** the Visor volume's `Admin/`, shared at `/Volumes/Admin`
  (before 0.83 its own volume, Admin, with a 100 GB quota): its sessions' folders
  (`/Volumes/Admin/Claude/<id>`), their own clones, and its Claude folder
  (`/Volumes/Admin/.claude`). The admin VM mounts it alone, never Sessions or
  Sources; no other VM mounts it.
- **Its Claude, configured by Visor alone:** Claude Code's managed settings
  (no hooks, none allowed but managed ones) and CLAUDE.md, written afresh at
  each boot into `Containers/admin/claude-code/` on the Visor volume and
  shared read-only at `/etc/claude-code`. At each boot its own Claude folder
  loses its settings, CLAUDE.md, commands, agents, hooks, skills, plugins and
  output styles, and its MCP servers are rewritten to Visor's alone.
- **Its git:** `core.hooksPath=/dev/null` and `core.fsmonitor=false` in its
  agents' environment (`GIT_CONFIG_COUNT`), over any repository's own config.
- **What comes in with a session:** its conversation alone, as data (the
  transcript and its subagents' files, plain files only, never a link, never
  the project's memory). From this computer the driver sends it, without the
  memory; from the Sessions container the server copies it. Work comes in
  through GitHub: a non-admin session pushes a branch, and the admin session
  fetches it into its own clone. Any other session's file comes with a message,
  as data, once the admin session asks for it (docs/agent-mail.md, "A file with
  a message").
- **Going out** (revoke, expiry): the conversation is copied out to where
  the session carries on. Its folder and clones stay on the Admin volume.

## Still open

- **Case sensitivity of the Mini's volumes today.** Its Sessions and
  Sources are case-insensitive, and virtiofs passes that to Linux, where
  `Foo.h` and `foo.h` are two files. Visor Disk Utility makes new ones
  case-sensitive and adopts an existing one as it is, with a note saying
  how to remake it; the Mini's are remade by hand.

## Testing

- `//tests/visor_container_tests` (in `//tests:linux`, and on a Mac): the
  pins and container.json, the layout, fetching and checking against a
  fake backend, the link rule, and the readiness row; the engine against a
  fake VM backend (the boot spec, the link check and the egress check, no
  egress refusing processes, first use, the idle stop, the start with a
  server, the root filesystem kept or cloned, a crash, turning it off), and
  `HostRelay` against a fake agent-proxy relay (the header's bytes, the
  splice, the token re-read, no agent-proxy) and agent-proxy's own relay
  listener (`relay-client check`'s health answer through it, and not with
  another token); the driver link (carried in beside the relay, the
  guest's bytes reaching a fake driver with nothing before them, with no
  agent-proxy there, and closed when no driver answers) and
  `startWrapper`'s argv, environment, folder and log; a stop on purpose
  held and a restart not, and the container runner's agent exec'd
  (VisorContainerRunner: its conversation, folder, repositories and Claude
  folder).
  `//tests/visor_agent_proxy_tests:relay_client_tests`: `--forward`'s
  loopback listener joined to a Unix socket, what `--forward` takes, and
  loopback never redirected (`isRedirected`, the mask, the rule's order);
  and, where namespaces can be made, a forward inside relay-client's
  network that the relay never hears of. `//tests/visor_server_tests`: `/api/container` (an
  admin's; off without an engine; restart) and the relay port given when
  it's turned on (never 7499); and the container runner
  (ContainerRunnerTests, over gRPC as the wrappers reach the driver, with a
  container that runs no VM), the pilot's seven checks among them: its MCP
  Visor's own tools (and its harness given a token of its agent's own for
  agent-proxy's pass-through, for MCP alone, never Connect, which the
  pass-through takes as its session's while its agent runs, and an expired,
  forged, other session's or let-go agent's never); mail both ways; approvals answered from Visor; an
  interrupt; a server's start starting its agent again on its latest
  conversation; the move and its token's enforcement (its own token in, no
  other, no job); and Move Back with its conversation handed back. And its
  lifecycle: an end started again, three quick ends stopping it, a container
  held stopped, a restart under it uncounted, Stop and Start Agent, a move
  refused or coming straight back, a folder of its own outside the shared
  ones (by its id, nothing cloned into it, whatever repositories its
  conversation named, and one whose own repository has work not pushed
  refused), and a new session there; the container's Claude environment (the
  authorities, never a credential), `/login` in a container session, and
  what a session is sent waiting until its container is signed in. `//tests/visor_agent_proxy_tests` (AnthropicInterceptorTests): a
  container's own bearer passed on as it came, the 401 with none, the
  credential never logged.
  `//tests/visor_container_tests`: the authorities staged, shared and
  trusted; and Nimbus's MCP put in its Claude's `.claude.json` at its boot,
  alone and only where it's served (at its URL with Visor's headersHelper,
  no credential, Visor's gh and oss entries taken out, the rest kept,
  written only on a change, a file that isn't JSON left alone); and its
  Claude's CLAUDE.md made at its boot where there's none, importing the
  checkouts' AGENTS.md, one there (or a link by its name) never written
  over, none made with no checkouts' folder shared. `//tests/visor_agent_proxy_tests`
  (AgentProxyHostTests, NativeMCPProxyTests): the pass-through's own dial-in,
  reaching it alone, a container's call to Nimbus's through the relay let in
  with its agent's token as its session's, Nimbus's secret header added as
  for a native call, refused without one (401) and on any other server's
  path (403), and a native session's call as before; MCPHeadersTests and MCPConfigTests in
  `//tests/visor_server_tests`: the headersHelper's one request and its
  answer, and a native session's Claude config unchanged.
- `//tests/feature_map_tests` (the client headless through Isomer's
  driver): Migrate… into the container and back (FeatureMapTests.Sessions),
  New Session in the container (FeatureMapTests.NewSession): chosen,
  started (its row marked "In the Sessions container"), refused with the
  sheet still open, and not offered while the container takes no sessions;
  and the container's Claude credential (ContainerCredential): the state,
  the sheet, a refusal and a token kept, Sign Out.
  `//tests/visor_container_tests:visor_container_mac_tests` (macOS): this
  Mac's readiness and memory, and the Containerization backend's archive
  reading. The settings' decoding is in `//tests/visor_server_tests`.
- `bazel run //tools/e2e/container_assets -- --image <reference by digest>
  --root <folder>` fetches, checks and unpacks everything for real, then
  again to show it's kept. It needs no Virtualization, so it runs in a macOS
  VM lease.
- `bazel run //tools/e2e/container --config=apple_cross_mac -- --linux
  <Linux programs> [--image <reference by digest>]` boots it for real, **on
  bare metal only** (never a macOS VM: it can't nest): on a throwaway data
  folder in /tmp, with agent-proxy's relay listener in its own process on a
  free port, it checks the boot and `relay-client check`, `uname`, that it gets
  only the devices it needs, a file
  each way through `/Volumes/Sessions/.visor-e2e-container-<id>`, and no
  LAN (only `lo`, and this Mac's addresses and a private one refused); then,
  with agent-proxy stopped, that `relay-client check` fails while
  127.0.0.1:7434 in the guest reaches a stub AgentDriver of its own (on a
  free port, never the real 7434), and that `startWrapper`'s agent-wrapper,
  with a stand-in claude, completes Connect through it (its hello naming
  the agent, protocol 2, its token the bearer), answers the driver's
  message, is stopped by it, and ends 0. Then **a real session**:
  agent-proxy started again, the container booted again with its driver
  link to a Visor server of the run's own (its data and Claude folders in
  /tmp, its secrets in memory, never listening for clients, its driver on a
  free port, its harness unable to start an agent on the Mac), whose
  container runner starts a new session in the container: its agent (the
  stand-in claude) connects with its own token and answers its first
  message, its conversation is on Sessions where the host reads it, a
  restart of the container starts its next agent on the same conversation,
  and Move Back hands the conversation back into the run's Claude folder,
  its agent there ending. Then it stops and deletes everything. It signs a copy of itself ad hoc with the
  virtualization entitlement and runs that. `--linux` is a build's
  `Contents/Resources/Linux` with `relay-client run --forward` and
  agent-wrapper (0.64 or later), or `tools/linux_programs.sh <folder>`'s
  output. With `--devices </private/tmp/…>` it checks the devices alone
  ("Its devices"), everything in that new folder, so it may run beside a
  Visor in use. `--cache <folder>` keeps the assets (the kernel, the image store,
  the unpacked template) in that folder between runs, so a rerun skips the
  fetch and the template's unpacking (about 4 minutes); each run's root
  filesystem clone, logs and staged programs there are deleted before and
  after it. Without it, everything is in the run's /tmp folder.
