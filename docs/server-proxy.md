# MultiPass, and a plain server behind it (design, Visor 0.50)

**18 Nov 2026: MultiPass is retired** (AttilaTheFun/multipass archived),
and the client's MultiPass sign-in is removed: a client adds a computer
by its connection code or address and reaches it directly. Shireworks'
agent-proxy fronts container agents. What follows is the design as it
was.

Logan, 10 and 11 Nov 2026: everything about who a client is, where it
comes from, and what credentials a request carries leaves Visor (and
Shireworks) for a standalone app, **MultiPass**. Visor's server becomes a
plain HTTP server on one port, with no authentication of its own, reached
only through MultiPass. Visor 0.49 is the small release before it (isomer
0.50, Shireworks' Visor tab); this is the 0.50 line.

**11 Nov, later:** Logan's model of agents, runners and a server that only
relays (docs/runners.md) replaces this design's server that runs agents:
wrapped agents and runners dial in through MultiPass, and nothing reaches into
a container. MultiPass, its paths, sign-in, egress proxy and DNS stay as
below; the server's contract, Containers and Steps here are superseded where
runners.md says so.

**13 Nov: Visor stands on its own.** Visor depends on no Shireworks code
or service, and the two meet only through agent_protocol (a runner pulls
jobs from Visor's dispatcher; its wrapped agents dial Visor's driver) and
the driver's endpoint. Shireworks is one runner among any, one front's
host among any, and where CI happens to run. Where this design names
Shireworks below, read it as that: an example of a runner, a container
host or a machine server, none of which Visor needs.

**13 Nov, also:** a server is no longer left without auth of its own. Its auth is
its own configuration, one of three modes; behind a front (MultiPass, or any
reverse proxy with sign-in of its own) it trusts the user the front names.
[Auth](#auth-the-servers-own-or-its-fronts) below says how, and supersedes
what this design says of a server with no password, codes or SSH (the
contract's "No TLS, no password", steps 5 and 6, and the table's rows for
them).

## Auth: the server's own, or its front's

Decided 13 Nov 2026, for Visor's server and Shireworks' alike:

- **`auth: none | password | ssh`**, each server's own setting (password
  and ssh may be on together):
  - **none:** behind a front that signs people in: MultiPass, or a
    company's own reverse proxy and sign-in. The server takes the user the
    front names in a header (below), and listens where it is told
    (loopback by default).
  - **password:** for browsers, or any client, when the server is reached
    directly. Visor's password, connection codes and tokens are this mode.
  - **ssh:** for clients that can, when the server is reached directly
    (say, on a personal tailnet): Visor's SSH transport and its authorized
    device keys are this mode.
- **None mode is generic**: nothing in Visor names MultiPass.
  - `VISOR_USER_HEADER` names the header with the user's stable id (for
    MultiPass, `MultiPass-User-ID`; for another proxy, e.g.
    `X-Forwarded-User`); `VISOR_USER_NAME_HEADER` the name to show
    (optional: the id), `VISOR_DEVICE_HEADER` the device (optional).
    Without a user header, a request is the server's one `owner`.
  - `VISOR_TRUST` says why a request may name its user: `token`, when it
    carries the front's shared token (`VISOR_TRUST_TOKEN_FILE`, in the
    header `VISOR_TRUST_HEADER`), and is refused (401) when it doesn't; or
    `listener`, when nothing but the front can reach where the server
    listens (loopback, a socket, a private network): the default on
    loopback or a socket.
- **The user id** is what a session (Visor) or a lease (Shireworks) is
  owned by, so a server can later serve several people. In password and ssh
  modes the user is the server's own (`owner`).

MultiPass, as one such front:

- One per computer, fronting that computer's servers, on one HTTPS port
  (7443), each server at `/multipass/v1/servers/<id>/…`.
- It signs people in with **GitHub**: the device flow for apps, the web
  flow for browsers (called back at MultiPass's own address), with the
  owner's GitHub App while there is one user (one of its own, with no
  permissions, if MultiPass is handed out); it uses the person's token
  once, to read who signed in, and keeps nothing of GitHub's. Only the
  GitHub ids on its allow-list are let in. A device is given a MultiPass
  session (a month, revocable), never a GitHub token.
- A **pairing code** (its paths, its certificate's fingerprint, and a
  secret good for ten minutes, made from a shell on the computer) adds a
  device without GitHub: the way in when GitHub is down.
- It passes on `MultiPass-User-ID` (`github:<id>`), `MultiPass-User` (the
  login), `MultiPass-Device`, and its backend token, after removing any
  the client sent.

Moving to it loses no way in: the front runs beside a server's own auth
until every device has a MultiPass account, and only then is a server set
to `none` behind it. A server reached directly keeps password or ssh.

## At a glance

Every client reaches every server through MultiPass, which signs people in,
picks the path (localhost, the LAN, the tailnet) and adds credentials to
what goes out. Servers advertise themselves to it and send their MCP,
GitHub and APNs requests through it.

![Every client and server through MultiPass: the Mac's visor_server, the visor_server in Shireworks' primary container and shireworks_server each both ways with MultiPass (auth, paths, proxy); visor_client and shireworks_client into MultiPass](images/multipass-architecture.svg)

Visor and Shireworks take the same shape: on a phone the app is its
clients alone; on a Mac it also nests its notarized server, which runs on
Linux by itself as well. Shireworks embeds Visor's client as its Visor tab.

![Visor.app on macOS: visor_client and visor_server, nested and notarized. Visor on iOS and Android: visor_client. Shireworks.app on macOS: visor_client, shireworks_client and shireworks_server, nested and notarized. Shireworks on iOS and Android: visor_client and shireworks_client](images/multipass-apps.svg)

## Decided (Logan, 10–11 Nov)

- **MultiPass is its own repository** (AttilaTheFun/multipass, private,
  Visor's to build: most of its code is Visor's Runner today). A Swift
  menu bar Mac app with a settings window, and the one way into both
  products:
  - **Inbound paths:** it switches between localhost, the LAN and the
    tailnet for Visor's clients and Shireworks' alike, and terminates
    HTTPS (and SSH, where a client has no open port).
  - **Outbound, like Charles:** a request it isn't configured for passes
    through unmodified; a configured URL is rerouted, or has its
    credentials added (GitHub's token, the MCP servers' keys).
- **Sign-in is MultiPass's.** A client adds a MultiPass by copying its
  connection code (its paths and a password; at work Okta in the
  password's place), and that one sign-in reaches every server behind it,
  Visor's and Shireworks' alike. Logan: "one sign in could authenticate
  both shireworks and visor which is cleaner. That also better matches the
  okta model of the enterprise deployment."
- **Servers advertise themselves through it**, as a server in abox does
  through sandcastle at work. Added in Shireworks, a MultiPass gives all of
  its servers (Shireworks' and each Visor server); added in Visor, only the
  Visor servers. Several servers behind one MultiPass is the normal case:
  shireworks_server, a visor_server in Shireworks' primary container, the
  Mac's own visor_server, the Mac mini's.
- **Pushes:** a server keeps its clients' device tokens (uploaded through
  MultiPass), and sends its pushes through MultiPass, which holds the APNs
  key and signs them: no key where an agent in a container could read it.
- **Visor and Shireworks have the same shape:** the GUI app a pure client
  (of Visor's servers; of shireworks_server and GitHub), and a notarized
  server binary nested in the Mac app, which also installs and runs on its
  own on Linux (abox at work; a leased Linux server running containers and
  Ubuntu VMs).
- **A server is told where it is by its environment or its arguments:**
  `VISOR_PORT` (where it listens) and `VISOR_PROXY` (where its requests out
  go: MultiPass), and Shireworks' server the same. No setting of either is
  made over the server's API.
- **Shireworks' primary container has Visor's server baked into its
  image**, configured to send its MCP requests (Shireworks' and Visor's)
  and GitHub's through the port MultiPass listens on, and listening on the
  port MultiPass forwards to.
- **Messages between computers stay client-carried** (the relay: each
  client reports the servers it holds and carries their messages).
  MultiPass carries no messages between servers.
- **Agents are kept from the settings by where they run, not by a token**
  (Logan, 10 Nov: "the goal is eventually all of my sessions will run
  inside containers so the'll never be in an environment where they can
  change the proxy settings"). What an agent must not change (credentials,
  where requests go, who may sign in) is MultiPass's, outside the
  container; the server checks nothing.
- **MultiPass is the universal proxy for every agent and container**
  (Logan, 11 Nov: "it could proxy DNS and HTTP and HTTPS. MCPs could just
  be a subset of that as they're still HTTP / HTTPS apis"): their DNS and
  their HTTP and HTTPS go through it, and the MCP servers are hosts it
  adds credentials for. What it doesn't know passes through by default;
  its settings can instead limit a container, and the agents in it, to a
  set of hosts. It logs the hosts it proxies (Logan, 11 Nov). See
  [Every agent's proxy](#every-agents-proxy).

## Today

The server does all of it itself:

- **Access** (VisorServer+Access): a password, connection codes carrying
  it, and tokens `hello` hands out; agents get tokens of their own, refused
  on the settings routes.
- **Reaching** (+Reaching, +Listening, TLSIdentity, FrontDoor): loopback or
  every interface, plain or TLS with a given certificate, a socket file for
  clients that come over the computer's own SSH, and the addresses a client
  learns from `hello`. The client probes paths (localhost, LAN, VPN, SSH:
  libraries/visor_ssh) per server.
- **SSH keys** (+SSHKeys): a device authorizes its key into this user's
  `authorized_keys`.
- **Pushes** (+Push, APNsSender, PushSigning, APNsKey): signed with the
  owner's APNs key when this computer has one, else through the push proxy
  (+PushProxy, the Runner's `/apns/`).
- **MCP** (+MCPProxy, MCPProxy): Visor's own MCP for the agents, and the
  configured MCP servers passed on, through the Runner's `/mcp/<name>` for a
  server that holds no keys.
- **GitHub** (+GitHubProxy): agents started with HTTPS_PROXY at the
  Runner's GitHub proxy (libraries/visor_runner's GitHubGate). Removed
  (14 Nov 2026): Visor proxies nothing for its agents (below, "Who it
  serves").
- **Containers** (+Containers, +ContainerChecks, +ContainerRegistry,
  +ContainerUpgrades, ContainerHost…, docs/container-host.md): a session's
  agent in a container from a container host, moving in and out, sign-ins
  copied in, the network checked. Removed in 0.50 (step 7's first half).
- **Fronts** (`visor-server front`, settings' `frontPaths`): the Runner's
  port for a container's server, and the mini's socat forwarders.

The Runner (libraries/visor_runner, applications/visor_runner_agent,
docs/runner-accounts.md) is already most of MultiPass: a sign-in with
sessions (RunnerAuth, RunnerSessions), each server reverse-proxied by path
(`/runner/v1/servers/<id>/…`, HTTP and WebSocket), its own certificate
(RunnerIdentity, RunnerCA), the MCP, GitHub and APNs proxies with a token
per server (`X-Visor-Proxy`), and a watch that starts a server again
(ServerWatch). It moves to the new repository whole, and Visor keeps none
of it.

## The server's contract

What a server needs, whatever runs MultiPass's part (MultiPass on a Mac,
sandcastle at work):

- **One port, HTTP, from `VISOR_PORT`** (`--port`; 7433 by default). The
  REST side under `/api` and the live channel (a WebSocket) at `/`, as
  FrontDoor has them. No TLS, no password, no connection codes. It listens
  on the address it is given (`VISOR_LISTEN`, loopback by default; the
  container's own interface in a container).
- **`GET /api/health`**, answered without credentials and only while the
  server's own loop answers: a keep-alive asks it, so a hung server is made
  again, not only an ended one.
- **Its proxy, from `VISOR_PROXY`**: MultiPass's URL as the server reaches
  it, for everything it sends out:
  - advertising itself (`POST <proxy>/multipass/v1/servers`: its id, kind
    `visor`, name, version, and the address MultiPass reaches it at), again
    when any of it changes and at each start;
  - its agents' MCP servers (`<proxy>/mcp/<name>`) and GitHub (the agents'
    `HTTPS_PROXY` at MultiPass), credentials added there;
  - its pushes (`<proxy>/apns/…`), unsigned, signed there.

  With them its token for MultiPass, from a file (`VISOR_PROXY_TOKEN_FILE`,
  e.g. `/run/secrets/visor-proxy`), never the environment itself or a log,
  sent as `X-Visor-Proxy`. A server without `VISOR_PROXY` advertises nothing,
  sends no pushes and passes no MCP servers on; Visor's own MCP still works.
- **What a request may carry from MultiPass** (optional): `X-Visor-User`,
  the signed-in person's name, for the server to show.
- **Agents** reach it on the same port, as now: Visor's MCP script with the
  session's token, which says which session calls (an identity, not a
  credential).
- **Device tokens**: a client's `POST /api/push` (its token, platform,
  environment, app, the kinds it mutes) arrives through MultiPass and is
  kept by the server, as now.

## MultiPass

Its own repository's design says the rest; what Visor relies on:

- **A connection code**: its paths (localhost, LAN, tailnet, each an
  `https://` address, or SSH) and a password (the fork: Okta's sign-in in
  the password's place). A client adds a MultiPass by it, signs in once,
  and is given a session (a bearer, `Authorization`, or `multipass_session`
  as a query parameter where a WebSocket can send no header).
- **Its servers**: `GET /multipass/v1/servers`, each `id`, `kind`
  (`visor`, `shireworks`), `name`, `version` and state; each one's API and
  channel at `/multipass/v1/servers/<id>/…`, passed on with the person
  checked and nothing of theirs forwarded but `X-Visor-User`. A client
  takes the kinds it shows.
- **Advertising**: `POST /multipass/v1/servers` from a server with its
  token; a server not heard from is shown as away. A server's token is made
  where the server runs (by Shireworks for its primary container, shown
  once; by hand for one run by hand) and set once in MultiPass's settings
  by the person: nothing writes MultiPass's settings for them.
- **Outbound**: `/mcp/<name>`, the agents' GitHub proxy, `/apns/…`, and any
  URL its settings name: rerouted, or with credentials added; anything else
  passed through unmodified.
- **Holds the credentials**: the APNs key, GitHub's tokens, the MCP
  servers' keys. Never a server, never an agent.

## Every agent's proxy

Logan, 11 Nov, after the MacBook's resolvers (the tailnet's, the ISP's)
couldn't find `*.ubuntu.com` and CI's apt broke: MultiPass is the one
proxy for every agent and every container, for DNS and for HTTP and HTTPS.
The MCP servers, GitHub and APNs are cases of it, not paths of their own.

### DNS

- MultiPass answers DNS (UDP and TCP, port 53) at the Mac's address on
  Shireworks' containers' network (their gateway, `SHIREWORKS_HOST_ADDRESS`)
  and on loopback. macOS lets an ordinary user listen on port 53: no root.
- **Split by name**: the tailnet's names (`*.ts.net`, its machines') go to
  Tailscale's resolver, 100.100.100.100; everything else to the Mac's own
  resolver first, then to fallbacks (1.1.1.1, 8.8.8.8) when it fails or
  doesn't answer in time. The fallbacks are settings.
- A container's resolver is the gateway's address, set by Shireworks.

### HTTP and HTTPS out

- **One proxy port.** Agents and containers are given `HTTP_PROXY` and
  `HTTPS_PROXY` (with `NO_PROXY` for loopback and the containers'
  network). Each caller has its own token in the proxy URL's userinfo,
  as the agents' GitHub proxy has today: it says which server, container
  or session is calling, and so which rules and credentials apply.
- **HTTPS passes through by default**: a `CONNECT` tunnel, TLS end to end;
  MultiPass sees the host and port and adds nothing.
- **Credentialed hosts are intercepted**: github.com and api.github.com,
  the MCP servers' hosts, any host the settings add a credential for.
  MultiPass ends TLS with a certificate authority of its own, adds the
  credential, and opens its own TLS upstream, as the Runner's GitHub proxy
  does today (RunnerCA, GitHubInterceptor). The authority is
  name-constrained to the intercepted hosts: leaked, it can't vouch for any
  other.
- **Trusting it** is a file: `SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`,
  `GIT_SSL_CAINFO` and `REQUESTS_CA_BUNDLE` name a bundle of the system's
  roots and MultiPass's.
- **Rules**, like Charles: pass through (the default), reroute a host or a
  path to another upstream, add a credential. Plain HTTP is forwarded
  under the same rules.
- **The log**: every host proxied, with the caller (its token's server,
  container or session), the time, and whether it passed, was rerouted,
  was given a credential or was refused. Hosts, not contents: what goes
  through a tunnel is never read.
- **Limiting egress** (a setting per container, off by default): the
  container, and so the agents in it, reaches only the hosts listed;
  anything else is refused and logged. The log is how a list is made.
  Soft at first, as the environment routes traffic: a program that ignores
  `HTTPS_PROXY` still goes out directly. Hard once Shireworks gives a
  limited container a network that routes only to MultiPass.

### Containers: no network, multipass-client

Logan, 11 Nov: a container has **no network** at all, only one socket relayed
to MultiPass on the host. MultiPass is its universal proxy (DNS, HTTP and
HTTPS, MCP, the agents' dial-in), logs every host, and filters egress later.
Agreed with Shireworks the same evening.

- **Inside: `multipass-client`**, MultiPass's helper, from the multipass
  repository. It's a static Linux binary, and the container's command is
  `multipass-client run -- <command…>`. It gives the container a dummy
  interface as its only default route, then redirects every outgoing TCP
  connection to its own listener on 127.0.0.1 with one nftables rule. The
  kernel does the TCP: no userspace network stack.
  - It reads each connection's original destination (`SO_ORIGINAL_DST`), maps
    the address back to the name its fake-IP DNS gave out, and sends `CONNECT
    name:port` over the relay. Then it splices the bytes.
  - It answers DNS on 127.0.0.1:53 with fake IPs for the names it relays, and
    asks MultiPass for real answers by DoH.
  - It starts the relay in the background, and execs the workload once DNS
    and the redirect answer.
  - So every program works without proxy settings: Gradle and the JVM, Go
    binaries, SSH remotes, Bazel's gRPC cache. UDP other than DNS, ICMP and
    anything inbound don't; QUIC falls back to TCP.
- **The relay is Shireworks'.** In the container it's a Unix socket,
  `/run/multipass/relay.sock`, relayed from the host over vsock, as Apple's
  Containerization relays sockets. On the host each container's socket is its
  own, in Shireworks' folder. Shireworks forwards each stream to MultiPass's
  relay listener on loopback.
- **Who it is:** each stream starts with a PROXY protocol v2 header. Its TLV
  0xE1 is the container's lease id, and its TLV 0xE2 is the relay's own token
  (kept in Shireworks' Keychain). MultiPass's relay listener accepts nothing
  without a valid 0xE2, and checks rules and logs by container. Nothing in a
  container is a secret: `/run/secrets/visor-host` goes. An agent names its
  session in its hello. MultiPass checks that the session belongs to the
  container, which the runner told it when it started the agent.
- **One HTTP/1.1 listener** in MultiPass for what comes over the relay,
  dispatched by request:
  - `CONNECT host:port`: tunnelled, or intercepted for a credentialed host;
  - an absolute-form request: the plain-HTTP forward proxy;
  - `POST /dns-query` (DoH, RFC 8484): MultiPass's resolver;
  - `/visor/hosts` and `/visor/runners` with `Upgrade: websocket`: the
    dial-ins, relayed to the Visor server;
  - `/mcp/<name>`: the MCP servers, reached as paths.
- **Images:** visor-agent (Visor's image build) carries `multipass-client`
  and nftables; Shireworks' `dev` image does too.
- **In a macOS VM** (the primary macOS VM's agent runner, after the
  container's), the same `multipass-client` for macOS, with these
  differences:
  - **The relay:** a vsock port to the host (Virtualization's virtio socket),
    which Shireworks forwards to the relay listener with the same PROXY header.
  - **The redirect:** pf, not nftables. A route sends outgoing traffic to
    `lo0`, and an `rdr` rule there sends it to multipass-client's listener.
    The original destination comes from pf's state (`DIOCNATLOOK`), as
    transparent proxies on macOS do.
  - **DNS:** `/etc/resolver` pointed at 127.0.0.1.
  - It's a root launchd daemon in the VM's image, for pf, started before any
    agent.
  - **Its network card stays, host-only.** Shireworks drives its macOS VMs
    over the network (SSH for provisioning, exec, files and slot users; VNC
    for the screen). So the primary macOS VM keeps a card on a host-only
    network that reaches only the host. pf redirects every outbound flow to
    the relay except the host's own address, so egress still goes only
    through MultiPass, and SSH and VNC keep working.
  - **Later:** moving Shireworks' control onto vsock too (a guest daemon
    bridging to sshd and Screen Sharing) would make the VM fully networkless.
  - Shireworks spikes vsock, the pf redirect and host-only vmnet in a VM first.
    If they don't hold, the fallback is NAT to the host only, with the
    system's and HTTP(S) proxy settings.
- **Native agents on the Mac** keep the explicit `HTTP(S)_PROXY` and the CA
  bundle: a Network Extension packet tunnel would route the whole Mac, since
  macOS has no per-app VPN without device management.

### MCP, GitHub and APNs as cases of it

- **An MCP server is a credentialed host**: the agent's MCP settings name
  its real URL, and MultiPass adds the key on the way. Not every client
  honours `HTTPS_PROXY` (Node's built-in `fetch` ignores it), so
  `/mcp/<name>` stays, the same rule reached as a reverse path.
- **GitHub**: GitHubGate's rules (MultiPass's GitHubGate; Shireworks'
  agent-proxy's gate.json after it) become the github.com hosts' rules.
- **APNs** stays a path (`/apns/…`): MultiPass signs the push either way,
  and a path keeps HTTP/2 to Apple out of the interception.

### Who it serves

- **Agents on the Mac**: Visor's server gives them `HTTP(S)_PROXY` at
  `127.0.0.1:<port>` with their session's token, and the bundle.
  **Superseded** (Logan, 14 Nov 2026): Visor proxies nothing. A native
  agent gets exactly the access `claude` has on the command line (plus
  this computer's `agents/<kind>.env`), with no proxy, CA bundle or
  `GH_TOKEN` from Visor; its GitHub proxy setup is gone. Proxying for
  agents in containers is Shireworks' agent-proxy's.
- **Shireworks' containers**, CI's leases and the primary container alike:
  through `multipass-client` and the relay, with no network of their own and
  no proxy settings (Containers: no network, above). The CA bundle for
  intercepted hosts is in the image's trust store.

## Visor's client

- **A MultiPass is an account**: Add Computer's Sign In takes a MultiPass
  connection code (runner-accounts.md's model, its Runner now MultiPass),
  and the account's Visor servers appear, each a computer under it, its
  address MultiPass's `…/servers/<id>` path. Shireworks' Visor tab
  (VisorView) the same, its own accounts.
- **No code-added computers and no paths of a server's own**: a computer
  is a MultiPass's server, the path MultiPass's (the client picks among a
  MultiPass's addresses, as it does a computer's today).
- **The relay** is unchanged: the client reports every server it is
  connected to and carries messages between them.

## Containers

Visor has no container code. Shireworks keeps a primary container per
computer that asks for one: always on, started again when it stops, not
leased. Visor's server is baked into its image and runs in it as on any
Linux computer, behind MultiPass beside the Mac's own. A session is on the
Mac or in that container by which server it was started on; there is no
moving between them. The contract with Shireworks (its
docs/primary-container.md, shireworks#220):

- **The image**: Visor's agent image, `ghcr.io/attilathefun/visor-agent:<MAJOR.MINOR>`
  (tools/containers/visor-agent), the released line's: `visor-server` and
  `agent-wrapper` in /usr/local/bin, the agents' command lines, git,
  Bazelisk.
- **Its command**: `visor-server run`, with `VISOR_PORT=7433` and
  `VISOR_LISTEN` the container's interface; started again when it stops,
  and made again when `GET /api/health` doesn't answer. Its agents outlive
  a restart under their wrappers, which redial, as on the Mac.
- **Its proxy**: `VISOR_PROXY=http://{host}:<MultiPass's port>`, `{host}`
  being `SHIREWORKS_HOST_ADDRESS`, the Mac's address on the containers'
  network (their gateway: 192.168.128.1 on the MacBook, configurable, never
  hard-coded); and `VISOR_PROXY_TOKEN_FILE=/run/secrets/visor-proxy`, a
  secret Shireworks makes once and shows once to set in MultiPass. Its
  DNS, `HTTP(S)_PROXY` and CA bundle are every container's (Every agent's
  proxy, above).
- **One port forwarded, fixed**: the container's 7433 to a host port fixed
  in Shireworks' settings (`hostPort`), on the Mac's loopback alone, where
  MultiPass reaches the server (the address it advertises).
- **Until MultiPass (interim, Logan and Manager, 11 Nov)**: the primary
  container comes first, so its server keeps a password of its own
  (`VISOR_PASSWORD_FILE`, a secret Shireworks makes and shows once), and
  the hostPort is forwarded on the Mac's loopback, the LAN and the tailnet,
  which `VISOR_FRONT` lists for clients; a client adds it by its connection
  code, as the Mac mini's co-tenant is added. Loopback and the tailnet are
  fine as they are; the LAN is behind the password alone until MultiPass
  takes the port back to loopback.
- **Three volumes**, kept across restarts and new images (no mounts of the
  Mac's folders): `/root`, the home (the server's data at
  ~/.local/share/visor, the agents' sign-ins, conversations and memory);
  `/workspaces`, the cloned source; and `/var/cache/bazel`.
- **Size**: as the co-tenant, 6 to 8 CPUs and 16 to 24 GB; disk about
  20 GB for /root, 50 GB and more for /workspaces, up to 128 GB of Bazel's.

## What goes, and from where

| Goes | Where it is | Taken by |
|---|---|---|
| The Runner: sign-in, sessions, reverse proxy by path, its certificate, the MCP, GitHub and APNs proxies, the server watch | libraries/visor_runner, applications/visor_runner_agent, tests/visor_runner_tests | MultiPass's repository |
| GitHubGate and its rules | libraries/visor_runner (its docs, github-gate-rules.md and github-proxy.md, removed 14 Nov 2026) | MultiPass's outbound rules; Shireworks' agent-proxy after it |
| Password, connection codes, client tokens, `/codes` | +Access, +Identity, ConnectionCodes (protocol, client) | MultiPass's sign-in |
| TLS, every-interface listening, LAN/VPN addresses in `hello` | +Listening, TLSIdentity, +Reaching | MultiPass's paths |
| The SSH socket and device keys | +Listening's socket file, +SSHKeys, `/ssh/keys`; libraries/visor_ssh in the client | MultiPass's SSH |
| Direct APNs (the key, signing) | APNsKey, PushSigning, APNsSender's signing, `/push/key` | MultiPass's `/apns/` |
| The MCP servers' and push proxy's settings over REST | +MCPProxy's `PUT /mcp`, +PushProxy (+GitHubProxy: removed 14 Nov 2026) | MultiPass's settings; the server's `VISOR_PROXY` |
| Container sessions, the host, moving in and out, container checks and upgrades | +Containers, +ContainerChecks, +ContainerRegistry, +ContainerUpgrades, Container*, applications/visor_container_host, docs/container-host.md | Shireworks' primary container |
| Fronts and front paths | `visor-server front`, `frontPaths` | MultiPass's path per server |
| The Mac's server in Visor.app's own process | applications/visor_mac (VisorServer linked in) | the nested `visor-server`, started by Visor.app |
| Code-added computers in the client | AgentServerRecord's password and paths, Add Computer's code | a MultiPass account |

What stays: sessions and agents, transcripts, the relay and mail, Visor's
MCP, push device tokens, migration between servers (client-carried, as the
relay is), the agents' wrappers that outlive a restart, and the server's own
settings that aren't where it is or who may reach it.

## Versions

- **0.49** (the small release): nothing of this.
- **0.50**: the server takes the contract, MultiPass is the only way in,
  and a 0.50 client reaches servers only through a MultiPass account. A
  0.49 client can't reach a 0.50 server; the release notes say to install
  MultiPass and sign in to it first.
- A server run without MultiPass (the Linux `visor-server` on its own, for
  development) listens on loopback alone, and a client on the same
  computer reaches it there.

## Steps (0.50)

1. This design.
2. **MultiPass's repository**, in four parts, its own design in its
   repository:
   - 2a. The Runner moved in: libraries/visor_runner and its agent, with
     their tests.
   - 2b. DNS: the split by name, the fallbacks, tests.
   - 2c. The egress proxy, the Runner's GitHub proxy made general:
     `CONNECT` passed through by default, name-constrained interception
     for credentialed hosts, a token per caller, rules, the log, and
     limiting a container to its hosts.
   - 2d. The menu bar app and its settings window (paths, servers, rules,
     credentials, DNS, the log), its connection code and sign-in,
     `/multipass/v1/servers` and advertising.
3. **The server's environment**: `VISOR_PORT`, `VISOR_LISTEN`,
   `VISOR_PROXY` and `VISOR_PROXY_TOKEN_FILE`; advertising itself; pushes,
   MCP and GitHub through `VISOR_PROXY` alone; `GET /api/health`. Tests.
4. **Visor.app: the client and the nested server**: `visor-server` in the
   bundle, started and kept up by the app, the server out of its process;
   the Runner's parts out of Visor.
5. **The client's MultiPass accounts**: Add Computer's Sign In takes a
   MultiPass code; records only from accounts; visor_ssh's transport and
   per-server path probing removed.
6. **The server without auth**: the password, codes, tokens for clients,
   TLS, the SSH socket and keys, direct APNs, and the settings routes for
   where requests go removed; `X-Visor-User` shown.
7. **Containers out**: the container code, visor-container-host and the
   fronts removed, with Shireworks' primary container running Visor's
   server in place (its own work, in Shireworks: Containers, above). The
   container sessions and visor-container-host are out (0.50); the fronts
   are still in.

Each step is its own pull request with its tests, on the 0.50 line; step 2
in MultiPass's repository, and Shireworks' server and app on the same
shape in Shireworks'.

## Open questions

- **The Mac mini's server**: advertised to the MacBook's MultiPass over the
  tailnet, or a MultiPass of the mini's own that a client adds as a second
  account.
- **SSH at MultiPass**: serving SSH itself, or a client's SSH tunnel to the
  Mac's own sshd reaching MultiPass on loopback (no SSH code at all).
- **MultiPass's port** for servers (the one `VISOR_PROXY` names), and the
  shape of its outbound rules' settings: in MultiPass's design.
