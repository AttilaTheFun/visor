# Visor on the Mac: Visor.app and its server (design, 24 Nov 2026; the server in the app, 25 Nov)

**Logan (24 Nov 2026, verbatim):** "It's Visor.app on iOS and macOS. The mac version also bundles the notarized visor server background process which can run sessions natively or in containers it manages whose files are exclusively on the Visor, Sessions and Sources volumes. The Visor Disk Utility app should be stripped of all the migration code and serves purely to create / validate those volumes are created and configured correctly." And, the same day: Visor Agent Utility is dropped from the plan.

**Logan (25 Nov 2026, for 0.72.1):** "The background process IS the menu-bar app, so that I can always tell when it's running, and its windows are the clients." And yes to Visor starting at login and again after a crash.

This replaces the design of 22 Nov 2026 (a sandboxed Visor.app with its server in its own process, and an unsandboxed Visor Agent Utility for native sessions). What changed, and why, is in section 4.

## 1. The apps

| App | Bundle id | Role |
|---|---|---|
| **Visor** | com.LoganShire.Visor | Visor.app, on iOS and macOS. On the Mac: the menu bar, the window, and **Visor's server**, in the app's own process, notarized with it. |
| **Visor Disk Utility** | com.LoganShire.Visor.DiskUtility | Creates the Sessions, Sources and Visor volumes and checks they're as they should be (mounted where Visor looks, case-sensitive, the person's, Visor's left out of Time Machine and Spotlight). Nothing else: no conversion, migration or uninstall. |

There's no separate client app for the Mac: Visor.app is the client on both systems.

## 2. The server

- **What it is:** the menu bar app itself (0.72.1). Visor's server runs in Visor.app's own process, the menu bar app (LSUIElement, with a Dock icon only while a window is open), so the eye in the menu bar says whether it runs; the app's windows, menu and Settings are its clients at its socket file. Quitting Visor stops it. The app's own launchd agent (`com.LoganShire.Visor.app`, its plist the bundle's, registered with SMAppService: its program the app itself, `KeepAlive {SuccessfulExit: false}`, RunAtLoad) starts it at login and again after a crash, never after Quit; one instance runs at a time (applications/visor_mac, LocalServer, MacAppInstance; docs/DEVELOPMENT.md, "The server in the app"). It's signed and notarized as part of Visor.app, so an update of the app is an update of the server. The server agent of the builds before (`Visor --server`, a headless launchd job) is handed back on the first launch of 0.72.1 and retired.
- **What it runs:** every session, natively and in containers:
  - **native sessions:** agents it starts itself, each under agent_protocol's agent-wrapper (a session leader of its own, dialling the server's driver), with the user's access, PATH, folders and TCC grants;
  - **container sessions:** in the Sessions container it manages (Containerization, docs/containers.md), whose files are only on the Visor, Sessions and Sources volumes;
  - Visor's MCP on 7439, gh included, and agent-proxy (egress gate, GitHub gate, relay), as now.
- **Its data:** on the Visor volume (`Data`, `Caches`, `Logs`, `Containers`), once it's there (VisorFolders). The volumes are found through volumes.json, which Visor Disk Utility writes, and their mount points.
- **The app**'s windows are the server's clients, at its socket file, as every other client is.
- **What a crash costs:** the native agents' wrappers outlive the app and redial its driver when launchd starts it again; the Sessions container's VM is in the app's process, so it goes with it, and its placed sessions' agents start again on their latest conversations (docs/containers.md, A server's start).

## 3. What still holds from 22 Nov

- **App groups:** `group.com.LoganShire.Visor` (the Visor family's: presence, messaging, the sockets) and `group.com.LoganShire.Shireworks` (shared with Shireworks: Shireworks Kit's installed versions, the shared sign-in's lock; Logan, 23 Nov 2026, in place of `group.com.LoganShire.Applications`). The keychain group stays team-prefixed, `<team>.com.LoganShire.Visor`.
- **Sockets in the group's container** (0.66, behind a setting until every profile grants the group: MacPlaces' `groupSockets`): `~/Library/Group Containers/group.com.LoganShire.Visor/r/`, with `server.sock`, the Sessions container's `relay.sock` and `driver.sock`, each path under the 104 bytes a socket's may have (VisorPlaces). The SSH addresses carry the path (`?socket=`), and a client tries the volume's, the group's and `~/.visor`'s in turn without one.
- **The keychain:** #502's fix, and #503's copy of the client's login-keychain items into the group (written and read back; reads prefer the group's, writes go to the group alone). The login-keychain copies are kept for a rollback to a build that reads them alone; they go stale after, and stay until a person removes them.
- **The update helper:** Visor.app's updates are installed and watched outside the app's window: download, verify, replace, relaunch, the "stayed up" watch with its rollback, its lock, the 409 while a watch runs, and the per-watch backup (from 0.72.1 the app's relauncher, AppRelauncher, which starts the new build through the app's launchd agent, `Visor app-agent start`; before, the server agent's watcher). **The quarantine lesson** (Shireworks 0.20.1, #561) holds for anything that installs an update: copy with `ditto --noqtn`, check the signature and team, then swap; and CI checks a self-update through the real path in a VM, then launches the new copy.
- **TCC:** the grants native agents need stay with Visor.app's identity, with no re-prompt; Background Items shows Visor (its launchd agent).

## 4. What changed, and why

- **Visor Agent Utility is dropped.** Its design (an optional unsandboxed app spawning native agent hosts over a socket in the group's container, the native MCP on 7439 and gh moved into it, native agents' TCC grants moved to its identity, native sessions re-spawned by it on migration) existed only because a sandboxed Visor.app couldn't run native agents. Visor.app's server runs them itself, as it does today: one app to install, sign, notarize and update, and no second identity for the grants.
- **The server is the app's own process (0.72.1, Logan, 25 Nov).** The 24 Nov design kept it a separate background process (the server agent, `Visor --server`). Now the menu bar app is the server, so whether it runs is plain to see, and its windows are its clients; an SMAppService agent whose program is the app itself (not `SMAppService.mainApp`) starts it at login and again after a crash. The app is still unsandboxed: it runs native and container sessions alike.
- **Not planned now** (they were for the sandboxed app): the volume picker and its security-scoped bookmarks (the server finds the volumes through volumes.json), Containerization inside the App Sandbox, and the embedded installer XPC service as a sandbox's way out (the update helper above does that work).
- **The separate Mac client app is retired** (#525): Visor.app is the client.
- **Visor Disk Utility only creates and checks the volumes** (#524): no conversion of a case-insensitive volume, no migration, no Uninstall… With everything of Visor's on its volumes, a person removes it by deleting the apps and the volumes in Apple's Disk Utility.

## 5. Open

- **Sandboxing.** Settled on 13 Dec 2026: sandboxed, with native agents in a helper (section 6).
- **What's still outside the volumes:** the app's launchd agent's registration, the keychain items, the apps' defaults, and the `authorized_keys` lines Visor adds (Forget This Device takes a device's out). Deleting the volumes doesn't remove them yet.
- **Group sockets on by default**, once every Developer ID profile grants the group; then the links in `~/.visor` and the volume's `run/` go.

## 6. Sandboxed after all (13 Dec 2026): the plan

**Decided 13 Dec 2026:** Visor, Nimbus and Shireworks are all normal sandboxed Mac apps; their disk and device utilities aren't, where they need what a sandboxed app can't call (and fold back in where that turns out not to be so). This reverses section 4's "the app is still unsandboxed". The goal is the Mac App Store: the shipping app carries no temporary-exception entitlement. Planned, not built; the spikes' results are below.

- **Visor.app, sandboxed,** keeps the server (the store, relay, push, the clients' socket, the driver on 7434, Visor's MCP on 7439, agent-proxy), with network.server and network.client; its data on the Visor volume when there is one (one volume, docs/containers.md), else in the app group's container (`~/Library/Group Containers/group.com.LoganShire.Visor/`: `Data/`, `Caches/`, `Logs/`, `run/`), moved there once at a start; its own launch agent; the keychain group. The containers stay in it: Virtualization.framework runs sandboxed with com.apple.security.virtualization, as the App Store's VM apps do (spike 1 confirms it on bare metal when there's one to run on).
- **Visor Agent Utility, unsandboxed** (com.LoganShire.Visor.AgentUtility, its bundle id and profile kept from 22 Nov), takes what a sandbox's children can't do, since they inherit it: starting agent-wrapper for native sessions (which still dials the driver itself), signals and exits; the server's own native `claude -p`, Claude sign-in and `git` in a project; a narrow file service (read, list, stat, watch, and the writes moves need) for `~/.claude`, `~/.codex` and native sessions' folders; `~/.ssh/authorized_keys`; anything that runs `launchctl`. Native agents' TCC grants move to its identity (one re-prompt each). Without it, Visor.app runs container sessions alone.
- **Between them:** XPC, the helper's Mach service named under the app group (`group.com.LoganShire.Visor.agent-utility`, which a sandboxed app may look up with the group's entitlement alone, no exception), a code-signing requirement on each end. (A socket in the group's container, with the peer's signature checked by its audit token, is the alternative.)
- **The helper isn't on the App Store:** it's unsandboxed by what it's for, and the App Store takes sandboxed apps alone; it's signed with Developer ID and installed as Visor Disk Utility is, beside an App Store Visor.app.
- **What the person grants:** the Visor volume, once (an Open panel at `/Volumes/Visor`, kept as an app-scoped security-scoped bookmark: files.user-selected.read-write and files.bookmarks.app-scope; never a temporary exception); the helper in Login Items; no per-project folders, since agents run in the helper and the app reads their files through it.
- **Updates:** a sandboxed app can't replace itself in /Applications, so the in-app swap (AppRelauncher, HandedOverBuild) goes: the App Store updates an App Store Visor.app, and Applications installs the Developer ID builds (Visor Disk Utility, Visor Agent Utility, and Visor.app until it's on the App Store).
- **The utilities:** Visor Disk Utility stays apart (nothing it does needs root since 0.83: diskutil adds and deletes the volume and mdutil turns its index off as the person; but a sandboxed app can't run them, since they'd inherit its sandbox). Visor Agent Utility can't fold in, by what it's for. Nimbus' and Shireworks': Virtualization.framework, USB through IOKit and the network are allowed in a sandbox; anything that runs a tool reading the person's files (`container`, `devicectl`, `adb`, `xcrun`) or needs root isn't.
- **The spikes (13 Dec 2026, macOS 27.0.1, ad hoc signed test apps in a Nimbus macOS VM):**
  - *The helper (3): passes.* The sandboxed app is refused `~/.claude`, read directly or by a child it starts (the child inherits the sandbox): the reason native agents can't stay in the app. An unsandboxed launch agent, reached by its Mach service over XPC, reads the file for it, and starts a child (agent-wrapper's stand-in) in the person's home that reads it and dials the app's loopback listener. Ad hoc signing can't carry the app group, so the lookup there used a temporary exception; the group-prefixed name, with no exception, is checked once real signing is.
  - *The server (2): passes.* The sandboxed app listens on 127.0.0.1 (network.server); from /Applications it registers its own SMAppService agent; with access to a volume it writes there, makes folders and leaves them out of Time Machine (isExcludedFromBackup), and without it is refused. That access was a temporary exception, which can't ship; the bookmark below replaces it.
  - *The volume by a bookmark: passes.* With only files.user-selected.read-write and files.bookmarks.app-scope, the sandboxed app is refused the volume until the person chooses it in an Open panel opened at it ("Allow Visor to use its volume", Allow); it keeps the app-scoped security-scoped bookmark, and at its next launch resolves it with no panel (not stale), writes there and leaves a folder out of Time Machine within startAccessingSecurityScopedResource.
  - *The containers (1): waits for bare metal.* No macOS VM can run Virtualization.framework (Apple gives nested virtualization to Linux guests alone), so the check, Visor 0.82.1's e2e container tool unsandboxed then sandboxed, runs on the Studio once Nimbus has moved onto it. It doesn't block the rest.

## 7. What Visor writes outside its volume (audit, 17 Dec 2026)

Rule (16 Dec 2026): after the move to the Studio, everything of Visor's is on the Visor volume or in Visor.app's own container, with Visor Disk Utility the one exception; native sessions keep their history in `~/.claude` and `~/.codex`, the agents' default. Every change moves toward section 6's sandbox, never away.

- **On the volume from 0.89:**
  - speech models in `Caches/SpeechModels`, once in Application Support/Visor, and moved once;
  - the client's short-lived files (attachment previews, dropped files' copies, videos read for thumbnails) in `tmp/`;
  - no `~/.visor/server.sock` link (removed, and `~/.visor` once empty);
  - every URL session ephemeral (no `~/Library/Caches` or `~/Library/HTTPStorages`);
  - no stray `messages.sqlite` in Application Support/<bundle id> (a stored static default opened by its first write).
- **With the data on the volume and the volume missing:** Visor waits for it, with no server and nothing in the home folder (its cache in memory, no log), and opens again once it's mounted. On a Mac whose data never went to a volume, the home folder (the app's container once sandboxed) stays its place, with native sessions only.
- **Left from before the volume:** Settings › General lists the old data folder (and whether it holds sessions' working folders), the old caches' folder, a log not moved and `~/.visor`, and moves one to the Trash when asked (never deletes it); never by itself.
- **The system's, so they stay (the app's container once sandboxed):** its preferences (`VisorDataOnVolume` must be read before the volume), keychain items, Open at Login (SMAppService), and `$TMPDIR` for what's transient (an image download before it's moved onto the volume).
- **For Visor Agent Utility (they block the sandbox until it exists):**
  - `~/.ssh/authorized_keys` writes;
  - native agents' spawns, and agent-wrapper's per-agent MCP socket in `$TMPDIR` (moving it would change every native agent's shell's `TMPDIR`);
  - the single-instance lock and quit markers in the user's `$TMPDIR`, which the app's launch agent shares, outside the container.
