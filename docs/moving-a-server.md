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

- [ ] **Room.** Size the volumes for what the old Mac holds now, with room to
  grow. A busy server needs about 400 GB in all: the Visor volume
  (`Data`, `Caches`, `Logs`, `Containers/`: the image store, templates and
  each container's root filesystem), Sessions (each session's folder and
  the containers' Claude folder) and Sources (the checkouts).
- [ ] **Containers' sizes** (Settings › Sessions Container and Admin
  Container, set on the new Mac before the first start). For a large Mac
  (30 cores, 256 GB): the Sessions container 32 GB; the admin container
  16 GB, enough for a couple of approved sessions at once; CPUs may be
  overcommitted (each container can be given most of the cores: they are
  rarely all busy). Give the Visor volume plenty of room (its quota well
  above the image store, the templates and each container's root
  filesystem) and the Admin volume its own quota.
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

## 1. Volumes and data

Visor Disk Utility makes the volumes (Visor, Sessions, Sources) and records
them in `volumes.json`; the data is on them, not in the home folder.

- [ ] On the new Mac, make the volumes with Visor Disk Utility, at the
  same mount points (`/Volumes/Visor`, `/Volumes/Sessions`,
  `/Volumes/Sources`, and `/Volumes/Admin` if the admin container is used). Sessions and Sources keep their paths, so every
  session's working folder and every transcript's paths stay right. Give the
  Visor volume a quota that fits (its default is 200 GB).
- [ ] Without Visor Disk Utility, the same by hand, as an administrator. The
  container is the boot disk's (`diskutil apfs list`; `disk3` below). All
  three are case-sensitive, since a Linux container works in them. The
  quota and reserve are optional (here, Visor's quota at 400 GB, and
  20 GB set aside for Sessions, as the utility does):

  ```sh
  diskutil apfs addVolume disk3 "Case-sensitive APFS" Visor -quota 400g
  diskutil apfs addVolume disk3 "Case-sensitive APFS" Sessions -reserve 20g
  diskutil apfs addVolume disk3 "Case-sensitive APFS" Sources
  diskutil apfs addVolume disk3 "Case-sensitive APFS" Admin -quota 100g   # with the admin container
  for v in Visor Sessions Sources Admin; do
    sudo chown "$USER":staff /Volumes/$v && sudo chmod 775 /Volumes/$v
  done
  sudo mdutil -i off /Volumes/Visor   # nothing on it to search
  ```

  Each mounts at `/Volumes/<name>`, where Visor looks when there's no
  `volumes.json`; open Visor Disk Utility later to record them. A volume on
  the old Mac that is case-insensitive copies into a case-sensitive one as
  it is; the other way, two names differing only in case would collide.
- [ ] Copy each volume with its owners, modes, extended attributes and
  links kept (`ditto`, or `rsync -aHAX`), with Visor quit on both Macs:
  - `/Volumes/Visor/Data`: the settings (`settings.json`, with `serverID`,
    so clients see the same server), sessions, mail, pages, backups, and
    agent-proxy's folder (`agent-proxy/`: its last good settings and egress
    log; its authorities' certificates are made again, below).
  - `/Volumes/Visor/Logs`: optional, for the record.
  - `/Volumes/Visor/Caches` and `/Volumes/Visor/tmp`: don't copy them; they're
    made again.
  - `/Volumes/Sessions`: every session's folder, and the containers' Claude
    folder (its `.claude.json` holds URLs only, never a token).
  - `/Volumes/Admin`: the admin sessions' folders, their clones and the
    admin container's Claude folder. Its Claude config is Visor's,
    written afresh at each boot: nothing in it needs keeping but the
    transcripts.
  - `/Volumes/Sources`: the checkouts. Push every branch before the move. A
    checkout with work that isn't pushed is copied with the rest, but
    pushing first means nothing is lost if the copy is.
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

- [ ] Make a new token for each Claude account (`claude setup-token`) and add
  it under the same name in Settings › Sessions Container › Sign In to
  Claude…, or with `agent-proxy secret-set claude/oauth-token[/<name>]`.
  The containers' agents reach Claude only through agent-proxy, which
  attaches it; no token is on Sessions.
- [ ] Choose the active account and the failover as they were.
- [ ] Revoke the old Mac's tokens in each Claude account once the new ones
  work.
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
