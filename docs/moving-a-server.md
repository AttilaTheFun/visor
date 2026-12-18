# Moving a Visor server to another Mac

A checklist for moving a Visor server (the server, its sessions, and both
containers) from one Mac (the old one) to another (the new one), then
wiping the old one. It follows the order things depend on each other: the
volumes first, then the app and its secrets, then the agents and clients,
and the old Mac's scrub last.

Nothing secret moves by copying files: every secret is in the keychain
(`<bundle id>.server`, and the data-protection keychain for a few), and is
set again or made new on the new Mac. Where a secret can be made new, it is,
and the old one is revoked.

## 0. Before you start

- [ ] **Room.** Size the Visor volume for what the old Mac holds now, with
  room to grow: it's made once at a fixed size, which can't be changed after.
  A busy server needs about 400 GB in all: `Data`, `Caches`, `Logs`,
  `Containers/` (the image store, templates and each container's root
  filesystem), `Sessions/` (each session's folder and the containers' Claude
  folder), `Sources/` (the checkouts) and `Admin/`. On a Mac set up before one
  volume, add up the old Visor, Sessions, Sources and Admin volumes' use.
- [ ] **Containers' sizes** (Settings › Sessions Container and Admin
  Container, set on the new Mac before the first start). For a large Mac
  (30 cores, 256 GB): the Sessions container 32 GB; the admin container
  16 GB, enough for a couple of approved sessions at once; CPUs may be
  overcommitted (each container can be given most of the cores: they are
  rarely all busy). Give the Visor volume plenty of room: one size holds
  everything, the admin area included.
- [ ] **Versions.** Install the same Visor release on the new Mac as the
  old one runs (Applications), so the data's format is the one it reads. Update
  both only after the move.
- [ ] **Quiet.** On the old Mac, let the sessions finish their turns. Stop
  both containers in Settings (Sessions Container › Stop, Admin
  Container › Stop), then quit Visor. A session placed in a container is
  started again on the new Mac's first start, on its latest conversation.
- [ ] **A list of what's set.** Note, without the values: the agent-proxy
  secrets kept (the names in the table in agent-proxy.md, "The secrets"), the Claude
  accounts' names (Settings › Sessions Container), the MCP upstreams
  (`agentProxy.mcp` in the settings), and the clients paired.

## 1. Volume and data

From 0.83 a new Mac has one volume, Visor, with a folder for each of what
were separate volumes (docs/containers.md, Visor's volume). The containers
see the same paths as before (`/Volumes/Sessions`, `/Volumes/Sources`,
`/Volumes/Admin`), so every session's working folder, Claude's project keys
and every transcript's paths stay right: only the host's paths change.

- [ ] On the new Mac, make the Visor volume with Visor Disk Utility (Create),
  at a size that fits (256 GB unless you type more; at most the disk's free
  space less the Mac's margin). It's case-sensitive, Spotlight is off, and
  each of its folders is made and left out of Time Machine.
- [ ] Without Visor Disk Utility, the same by hand, as yourself. The
  container is the boot disk's (`diskutil apfs list`; `disk3` below):

  ```sh
  diskutil apfs addVolume disk3 "Case-sensitive APFS" Visor -reserve 400g -quota 400g
  mdutil -i off /Volumes/Visor
  mkdir /Volumes/Visor/{Sessions,Sources,Admin,Data,Caches,Logs,tmp,run,Containers}
  for f in /Volumes/Visor/*; do tmutil addexclusion "$f"; done
  ```

  Visor makes and leaves out any folder that's missing at its start; open
  Visor Disk Utility later to record the volume in `volumes.json`.
- [ ] Copy with owners, modes, extended attributes and links kept (`ditto`,
  or `rsync -aHAX`), with Visor quit on both Macs. From a Mac with separate
  volumes, each goes into its folder on the new volume:

  | Old Mac | New Mac |
  | --- | --- |
  | `/Volumes/Visor/Data` | `/Volumes/Visor/Data` |
  | `/Volumes/Sessions/` | `/Volumes/Visor/Sessions/` |
  | `/Volumes/Sources/` | `/Volumes/Visor/Sources/` |
  | `/Volumes/Admin/` | `/Volumes/Visor/Admin/` |

  - `Data`: the settings (`settings.json`, with `serverID`, so clients see the
    same server), sessions, mail, pages, backups, and agent-proxy's folder
    (`agent-proxy/`: its last good settings and egress log; its authorities'
    certificates are made again, below). The sessions' store keeps the
    containers' paths, which don't change.
  - `Logs`: optional, for the record. `Caches` and `tmp`: don't copy them;
    they're made again.
  - `Sessions/`: every session's folder, and the containers' Claude folder (its
    `.claude.json` holds URLs only, never a token).
  - `Admin/`: the admin sessions' folders, their clones and the admin
    container's Claude folder. Its Claude config is Visor's, written afresh at
    each boot: nothing in it needs keeping but the transcripts.
  - `Sources/`: the checkouts. Push every branch before the move. A checkout
    with work that isn't pushed is copied with the rest, but pushing first
    means nothing is lost if the copy is.
  - A session of the old Mac's own (native, not in a container) that worked in
    `/Volumes/Sessions/…` or `/Volumes/Sources/…` works in
    `/Volumes/Visor/Sessions/…` or `/Volumes/Visor/Sources/…` on the new Mac:
    move it into a container first, or expect its folder to be new.
  - The copy keeps the old volumes' extended attributes, not Time Machine's:
    Visor leaves each top-level folder out at its first start.
- [ ] `/Volumes/Visor/Containers`: copy it, or let the new Mac make it again
  (the kernel, init filesystem and agent image are fetched at the first
  start, and each container's root filesystem is cloned from the template).
  Made again is cleaner, since the root filesystems hold nothing that must
  survive; copying saves the download.
- [ ] Remove the agent-proxy authorities from the copy before the first
  start (`Data/agent-proxy/ca.pem`, `ca-key.pem`, `anthropic-ca.pem`,
  `anthropic-ca-key.pem`), so the new Mac makes its own: a private key never
  moves.

## 2. The app's secrets (keychain)

The server's secrets are under the keychain service
`com.LoganShire.Visor.server`. The data-protection keychain items (the app
key, the admin token, the admin container's relay token) can't leave the
Mac that made them. The rest could, but are set again instead:

- [ ] **The password.** Set it in Settings on the new Mac: the same one, so
  clients that kept it sign in, or a new one, and each client signs in again.
- [ ] **The admin token.** Made new on the first start (Reset Admin Token…
  if not). Scripts that call `Visor admin-token` inline get the new one with
  no change.
- [ ] **The app key** and **the relay tokens** (`agent-proxy/relay-token`,
  `…/relay-token/visor-admin`): made new by the app and agent-proxy.
- [ ] **The TLS identity** (if one is set) and its password: import the
  identity into the new Mac's keychain, and set its password in Settings.
- [ ] **APNs:** set the key again in Settings › Push Notifications (key id, team,
  the `.p8`), from wherever it's kept outside the repository.
- [ ] **agent-proxy's GitHub credential:** `github-app/key`, `github-app/id`
  and `github-app/installation` set again with
  `Visor agent-proxy secret-set` (the PEM on standard input), or
  `github-token`.
- [ ] **The MCP pass-through's secrets:** `mcp/token` and each
  `mcp/<upstream>/<header>`, set again the same way.

## 3. Claude's credentials

- [ ] From 0.91 the Sessions container's own sign-in is Claude Code's, in
  `Sessions/.claude` on the Visor volume, and moves with it. Check Settings ›
  Sessions Container says "Signed in" once the container runs; if not, send
  `/login` in a session there.
- [ ] An old shared token (agent-proxy's, for agents not yet signed in) is
  in the keychain and doesn't move. Set it again with `agent-proxy
  secret-set claude/oauth-token[/<name>]` only if the container isn't
  signed in by itself; revoke the old Mac's once it's no longer needed.
- [ ] Native sessions' own Claude sign-in (the `claude` CLI's, in the home
  folder's keychain) is the user's: sign in again on the new Mac.

## 4. The shared GitHub sign-in and Shireworks

- [ ] Install Shireworks (Applications) and sign in to GitHub there: the
  shared sign-in that Visor reads (the data-protection keychain group
  shared by the factory's apps) is made by that sign-in, not copied.
- [ ] Sign out of the shared sign-in on the old Mac afterwards, and revoke
  that Mac's grant at GitHub if it's listed apart.
- [ ] Shireworks' own hand-over (its settings, its Nimbus pairing, a native
  `gh` signed in as the user) follows Shireworks' own move steps; Visor
  needs only its sign-in.

## 5. The server's launch, and the first start

From 0.72.1 the server runs in Visor.app's own process; the app is a login
item, and agent-proxy runs inside the server (no launchd job of its own).

- [ ] Open Visor on the new Mac once, so it registers as a login item, and
  allow what it asks for (Local Network, the keychain).
- [ ] Check that no older launchd job of Visor's is left on the old Mac
  (`~/Library/LaunchAgents/com.LoganShire.Visor*.plist`): none should be;
  removed with the wipe either way.
- [ ] The first start: the server reads the moved settings and sessions,
  agent-proxy makes its authorities and relay tokens, and a session placed in
  a container starts the container (Settings shows each one's state and
  egress check).
- [ ] Start each container by hand once and check its egress: Settings ›
  Sessions Container › Start, then Admin Container › Start, each reaching
  "running" with "relay-client check passed".
- [ ] A container session's `gh auth status` and a `git ls-remote` through
  the relay: the bot's identity, from agent-proxy's GitHub App.
- [ ] Sessions placed where they were: each session that ran in the Sessions
  container or the admin container is in it again after the first start
  (their placement moves with the data). The sessions that act as the
  owner (authoring pull requests in the owner's name) go in the admin
  container, three or so in a 16 GB one; every other agent in the Sessions
  container; no native sessions.

## 6. agent-proxy and its upstreams

- [ ] The settings' `agentProxy` moved with `settings.json`: its relay port,
  the MCP pass-through's port and its upstreams. Check that each port is
  free on the new Mac (Settings says so if one isn't).
- [ ] Each MCP upstream answers from the new Mac: the Nimbus server's
  address (a host name, not the old Mac's), Visor's own, and any other.
  An upstream that named the old Mac by name or address is changed to the
  new one.
- [ ] Anything else that reached the old Mac by name (a runner's dispatcher
  URL, a front door, the proxy's public address, an SSH config) is pointed
  at the new one.

## 7. Clients

The clients know the server by its id (kept in `settings.json`) and reach it
by the addresses its connection code names.

- [ ] With `serverID` moved, a client that had the old Mac sees the same
  server: give it the new Mac's connection code (QR code or text, Settings ›
  Connect a device) to take the new addresses. Without the same id, each client
  removes the old server and adds the new one.
- [ ] Each Visor client (phone, iPad, the other Macs) reconnects, signs in,
  and sees the sessions; push notifications arrive (a new APNs registration
  is made when the client connects).
- [ ] Runners and other dial-ins: their runner tokens are in the moved data,
  but their dispatcher URL names the old Mac; change it.

## 8. Scrubbing the old Mac

Only once the new Mac has run for a day with nothing missing:

- [ ] Quit Visor, Shireworks and every agent; remove Visor from the login
  items.
- [ ] Revoke what the old Mac held, at its source: its Claude tokens (each
  account), its GitHub sign-in grant, any SSH key of its own at GitHub, its
  Nimbus pairing (Server Settings › Devices on the Nimbus server) and its
  terminal sessions, its runner tokens on other servers.
- [ ] Delete its keychain items: the `com.LoganShire.Visor.server` and
  `com.LoganShire.Visor` services and the shared sign-in, then the login
  keychain itself as the wipe does.
- [ ] Erase the volumes (Visor, Sessions, Sources, Admin) with Visor Disk Utility or
  Disk Utility, then the Mac itself: Erase All Content and Settings, which
  also signs it out of the Apple Account and turns off Find My, so the next
  owner can activate it.
- [ ] Remove it from the private network it was on and from any device
  list (the Apple Account's devices, an MDM if any).
