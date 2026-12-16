# Visor to the Mac Studio (a migration checklist)

Visor's server, its sessions and its volumes move from the Mac mini to the Mac Studio. Nimbus is already there, and
Nimbus' docs/studio-migration.md covers its side. This is a short checklist in the order of the day. The detail for any
move is docs/moving-a-server.md; each step here names its section there.

**Who:**
- **Logan:** at the Macs.
- **Manager:** settings and checks through the API, once Visor answers on the Studio.
- **Visor session:** this doc, and any fix found on the day.

Manager and most agents are sessions in the Mini's Sessions container, so they stop while Visor is quit. Until Visor
runs on the Studio, the steps are Logan's, with the commands written here.

**What Nimbus' move taught us:**
- **Copy the entries before the files they index.** Copy `Data` (`settings.json`, the sessions' store) first, then
  `Sessions`, `Admin` and `Sources`. After a stopped copy, run the same copy again, and check the counts afterwards.
- **A warm cache hides a gap.** The Mini's caches and settings worked for reasons the Studio won't share. Check the
  container images, the egress and every host name named in the settings on the Studio itself. Don't assume them.
- **Holders depend on key names.** The settings name keychain items by name: entries' tokens, `mcp/nimbus/api_key`,
  `github-app/*` and `claude/oauth-token/<name>`. Set each again under exactly the same name; a new name breaks its
  holder silently.

## 1. The day before

1. **Push everything:** every branch in `/Volumes/Sources`. A checkout's unpushed work is copied anyway, but this is the
   backstop.
2. **Note what's set, without values** (moving-a-server.md §0). These are the names that have to come back:
   - the agent-proxy secret names: the `token` of each entry in `Visor agent-proxy entries`, plus agent-proxy.md's
     table of the secrets ("The secrets"). There's no command that lists the keychain, so check each name by hand:
     `security find-generic-password -s com.LoganShire.Visor.server -a agent-proxy/<name>`, which prints its
     attributes, never its value without `-w`;
   - the Claude account names;
   - `agentProxy.entries` and `dialIns`;
   - the paired clients.
3. **Every keychain item Visor uses** (pre-flight). Check each on the Mini, and know which ones come back on the
   Studio. All are generic passwords under the service `com.LoganShire.Visor.server`, by account:

   | Account | Kept in | On the Studio |
   | --- | --- | --- |
   | `password` | login keychain | set in Settings › Server (same password, so clients sign in as before) |
   | `tlsPassword` | login keychain | with the TLS identity, if one is set |
   | `apns.key`, `apns.keyID`, `apns.teamID` | login keychain | Settings › Notifications, from the `.p8` |
   | `app-key` | data-protection | made new |
   | `adminTokenHash` | login keychain | made new with the token |
   | `adminToken` | data-protection | made new (Settings › Server › Reset Admin Token…) |
   | `signingKeys` | login keychain | made new |
   | `runnerTokens` | login keychain | none expected; runners register again |
   | `push.proxyToken` | login keychain | made new by its push proxy, if used |
   | `mcpHeader <endpoint> <header>` | login keychain | each `mcpEndpoints` header for native sessions, if any |
   | `agent-proxy/github-app/key`, `…/id`, `…/installation` (or `agent-proxy/github-token`) | login keychain | step 13 |
   | `agent-proxy/claude/accounts`, `agent-proxy/claude/oauth-token` (the default account), `…/oauth-token/<name>` | login keychain | step 13, new tokens under the same names |
   | `agent-proxy/mcp/token`, `agent-proxy/mcp/<server>/<header>` (`mcp/nimbus/api_key`) | login keychain | step 13 |
   | `agent-proxy/entries/<name>` | login keychain | step 13, each entry's `token` |
   | `agent-proxy/admin/nimbus/authorization` | data-protection | step 13, always set again |
   | `agent-proxy/relay-token`, `agent-proxy/relay-token/visor-admin` | login / data-protection | made new |
   | `agent-proxy/ca.pem`, `ca-key.pem`, `anthropic-ca*.pem`, `entries-ca*.pem` | login keychain | made new; never moved |

   - Check one: `security find-generic-password -s com.LoganShire.Visor.server -a <account>` prints its attributes,
     never the value without `-w`. The data-protection items don't show there, and they never move.
   - Outside the server's service:
     - **Visor's clients** keep their computers' passwords under `com.LoganShire.Visor` on each device. Nothing moves;
       a client signs in again.
     - **The shared GitHub sign-in** is Shireworks' group; it's made by signing in to Shireworks on the Studio.
4. **No synced secret is removed on either Mac.** Visor never sets `kSecAttrSynchronizable`:
   - every item it adds is local to the Mac;
   - every delete matches local items alone: removing a secret (`set` with no value) and a client's reset
     (`forgetSecrets`), each by its own service;
   - Visor has had no Uninstall… since 24 Nov 2026, so nothing of Visor's deletes in bulk.

   The scrub (step 23) uses `security delete-generic-password -s <service> -a <account>` by name, which touches the
   login keychain alone, never the iCloud keychain. *Check, on both Macs before the move and after the scrub:* the
   iCloud keychain's item count is the same, in Keychain Access › iCloud, or Passwords on another device. Re-check
   with `git grep kSecAttrSynchronizable` if Visor's keychain code changes before the day.
5. **Measure:** `du -sh` of `/Volumes/Visor/Data`, `/Volumes/Sessions`, `/Volumes/Sources` and `/Volumes/Admin` (if present) on the
   Mini. The Studio's volume must hold their sum with room to spare.
6. **The same Visor on both:** the Studio gets the Mini's release (0.85.1, or 0.86.1 if both update first) from
   Applications. Don't update either Mac during the move.

## 2. The Studio's volume

7. **Make the Visor volume** with Visor Disk Utility (Create), named **Visor**, sized between **600 GB and 1 TB** (type
   the size; it can't be changed later). It's case-sensitive, Spotlight is off, and each folder is left out of Time
   Machine (moving-a-server.md §1). *Check:* Disk Utility's window shows the volume and its size.

## 3. The copy (both Macs with Visor quit)

8. **Quiet the Mini:**
   - let the sessions finish their turns;
   - Settings › Containers: Stop the Sessions container, then the admin container;
   - Quit Visor (the menu's Quit Visor);
   - check that `pgrep -x Visor` prints nothing.

   Don't open Visor on the Studio yet.
9. **Copy, in this order**, with owners, modes, extended attributes, hard links and holes kept, over the network or
   from a disk. Use `rsync -aHAX --sparse --numeric-ids`, run as the same user on both. Each separate volume goes into
   its folder on the single volume.

   macOS' own `/usr/bin/rsync` is openrsync, which refuses `-A` and `-X`. Install rsync 3.x with Homebrew on **both**
   Macs (`brew install rsync`), run that one, and name it on the other end too. For example, from the Mini:
   `/opt/homebrew/bin/rsync -aHAX --sparse --numeric-ids --rsync-path=/opt/homebrew/bin/rsync /Volumes/Visor/Data/ <studio>:/Volumes/Visor/Data/`, where `<studio>` is the Studio's ssh name.
   *Check:* `/opt/homebrew/bin/rsync --version` says 3.x on each.

   | Order | Mini | Studio |
   | --- | --- | --- |
   | 1 | `/Volumes/Visor/Data/` | `/Volumes/Visor/Data/` |
   | 2 | `/Volumes/Sessions/` | `/Volumes/Visor/Sessions/` |
   | 3 | `/Volumes/Admin/`, if present | `/Volumes/Visor/Admin/` |
   | 4 | `/Volumes/Sources/` | `/Volumes/Visor/Sources/` |

   - Don't copy `Caches`, `tmp` or `Containers`: the Studio makes them again. The containers' root filesystems are
     sparse, so a copy without `--sparse` would fill the volume.
   - Before the first start, delete the authorities from the copy: `Data/agent-proxy/ca*.pem`, `anthropic-ca*.pem` and
     `entries-ca*.pem`. A private key never moves; the Studio makes its own.
   - *Check:* each folder's `du -sh` on the Studio is within a few percent of the Mini's. Running the copy again
     transfers nothing.

## 4. Settings to change before the first start (in the copied `Data/settings.json`)

10. **The containers' memory:** `containers.default.memoryGiB: 32` and `containers.admin.memoryGiB: 16`. Without these
   the default is capped at 24 GB. Set CPUs if wanted; overcommitting is fine.
11. **Nimbus is local now.** The relay never connects to the Mac's own addresses, so on the Studio an entry naming the
   Studio itself reaches nothing. Containers reach Nimbus' grant URLs by a dial-in instead:
   - `agentProxy.dialIns`: add `{"name": "nimbus", "port": 7480, "hostPort": 7480}`. Guests then reach
     `http://nimbus.agent.internal:7480/…`, relayed to the Studio's loopback port 7480.
   - The `nimbus` entry: `"containerHost": "nimbus.agent.internal:7480"`, so Nimbus builds grant URLs with that name.
   - Don't add the auth-less `nimbus-grants` entry for the Studio's name: it would be refused. If the Mini already has
     one, remove it.
   - The `nimbus` entry's `url` can stay on the Studio's tailnet name. The pass-through calls it from the Mac itself,
     which may reach its own addresses. `http://127.0.0.1:7481/nimbus` also works.
12. **Every other host name** in `settings.json` that named the Mini (`publicAddress`, an entry, a dial-in): change it
    to the Studio's.

## 5. Keychain: set again, by the same names (moving-a-server.md §2–3)

13. With Visor quit or running, on the Studio, from standard input (`Visor agent-proxy secret-set <name>`):
    - `github-app/key`, `github-app/id`, `github-app/installation`: the GitHub App, the same as the Mini's.
    - `mcp/nimbus/api_key`: Visor's Nimbus key. Nimbus keeps it as `visor-mcp-studio` (user scope). Ask Nimbus or
      Manager for a key valid on the Studio; don't reuse a revoked one.
    - `admin/nimbus/authorization`: the admin container's Nimbus key, if the Mini had one. It's in the data-protection
      keychain, which `security` can't list and no copy can move, so always set it again.
    - every `entries/<name>` and `mcp/<server>/<header>` from the step 2 list.
    - `claude/oauth-token/<name>` for each Claude account: a new `claude setup-token` each, under the same name. Revoke
      the Mini's once the Studio's work.
14. **Remade, not moved:**
    - the app key, the admin token and the relay tokens: on the first start;
    - the agent-proxy authorities: on the first start;
    - the TLS identity, if one is set: import its `.p12` and set its password in Settings;
    - APNs: Settings › Notifications, from its `.p8`.
15. **The shared GitHub sign-in:** install Shireworks on the Studio and sign in there (moving-a-server.md §4).

## 6. The first start on the Studio

16. Open Visor once and allow what it asks (Local Network, the keychain). Open at Login stays on.
17. *Check, in order:*
    - **the menu** shows "Serving on port …";
    - **Settings › Containers:** Start the Sessions container, then the admin container. Each reaches "running" with
      "relay-client check passed". The first start fetches the kernel and the agent image, so it's slow on a cold
      volume;
    - **sessions:** the menu's counts match the Mini's before the move. Each container session is back where it was
      placed;
    - **a container session:** `gh auth status` shows the bot; `git ls-remote` of a private repository works; a Claude
      turn answers;
    - **Nimbus:** a container session lists its leases through `mcp__nimbus__*`, and fetches a grant URL
      (`http://nimbus.agent.internal:7480/…`) with curl;
    - **ports:** Visor's (7433 server, 7434 driver, 7438 relay, 7439 pass-through) don't clash with Nimbus' (7480,
      7481, 7445, 7490). Settings says so if one is taken.

## 7. The lab phones

18. The Mini's own Nimbus lends the Pixel 3a and the iPhone XS. They move to the Studio's Nimbus with Nimbus Device
    Utility, by Nimbus' checklist. On Visor's side:
    - if `settings.json` has a `nimbus-devices` entry naming the Mini, remove it;
    - the Studio's Nimbus lends the phones under its single `nimbus` entry.

## 8. Clients

19. `serverID` moved with `settings.json`, so each client sees the same computer at new addresses:
    - give each client the Studio's connection code: Settings › Pairing in 0.86, or Settings › Connect a device in
      0.85;
    - each phone, iPad and Mac reconnects and signs in with the same password;
    - push notifications arrive.
20. Runners or other dial-ins that named the Mini: point them at the Studio.

## 9. Going back

21. **Keep the Mini untouched for a day.** Don't erase anything, and don't open Visor there. Visor quit means its
    launchd agent is stopped and not started again until the next login; Open at Login can be turned off on the Mini to
    be sure.
22. **Back within the first hours** (little work done on the Studio): quit Visor on the Studio, then open it on the
    Mini. Its data is as it was at the copy, so the Studio's sessions' newer work isn't there. Copy `Data` and
    `Sessions` back the same way first if that work matters.
23. **Once the Studio has run a day** with nothing missing, scrub the Mini (moving-a-server.md §8):
    - revoke its Claude tokens, its GitHub grant and its Nimbus pairing;
    - delete its keychain items;
    - erase its volumes.
