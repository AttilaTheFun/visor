# agent-proxy's entries: a forward proxy, and the MCP servers agents are told of (design, 14 Dec 2026)

Decided 14 Dec 2026:
- **One list.** agent-proxy is a plain forward proxy, configured with a list of entries. Each entry is a host plus an
  auth injection.
- **MCP servers are a subset.** An entry marked as an MCP server is also listed to the agents: agents must know which
  MCP servers exist. Visor's own MCP is built in. GitHub is an entry with no MCP mark, since agents already know how to
  use it.
- **Nothing product-specific.** Visor has no code or name for any one server: each is an entry the person added.
- **Live, by construction.** The proxy reads its entries at each request it proxies, so an edit applies to the very next
  request, a plain one or an MCP call. There's nothing to restart and no refold. The list and its tokens are edited in
  Settings, through the settings API, or with a host command; tokens go into the keychain from standard input.

Planned, not built. It replaces today's named MCP upstreams (`agentProxy.mcp.upstreams`, the `/mcp/<name>`
pass-through) and the GitHub interceptor's hard-wired hosts. Until it ships, sessions stay on today's setup.

## An entry

```json
{"name": "studio-mcp", "url": "https://mac-b.example.ts.net:7481/mcp",
 "auth": {"header": "API_KEY", "token": "entries/studio-mcp"},
 "mcp": true, "containers": ["sessions", "admin"]}
```

- **`url`:** what the entry is for. Its scheme, host and port are what requests are matched on. For an MCP server,
  it's also the URL agents are given. GitHub's entry has a host alone (`github.com`, `api.github.com`, …).
- **`auth`:** the header added to each request to that host.
  - `token` names a keychain item (`agent-proxy/<token>`), set with
    `Visor agent-proxy secret-set <token>` from standard input and read at each request.
  - For GitHub, the GitHub App's installation token, as the gate mints it today (`"token": {"githubApp": true}`).
  - With no auth, the entry only lets the host through.
- **`mcp`:** listed to agents as an MCP server, by the entry's `name`. Claude names its tools `mcp__<name>__<tool>`.
- **`readOnly`:** only reads (`GET` and `HEAD`) go to its host; off unless set. The relay answers any other request 405
  itself, and sends nothing of it on: a cache agents may read and others fill, say. A read has
  no body: one that says it has is refused (400), and nothing that came behind it is sent. Of a guest's headers only the
  few a read needs go on (`Accept`, `Accept-Encoding`, `Range`, the `If-` ones, `User-Agent`). The entry needs a token
  (without one, its connections are tunnels whose requests aren't read), its requests are refused while none is kept,
  an https one's in the clear always, and it can't be an MCP server's. What a token may read is still the server's to say.
  - **`paths`:** what may be read, by whole segments: `/files` is `/files` and all under it, never `/filesystem`. None:
    the url's own path. A path is judged decoded, and one that could be read two ways (`..`, a double slash, an escaped
    slash, an escape in an escape) or isn't ASCII is refused, never tidied up. **`query`:** whether a request may have one; off unless set.
  - **On this computer itself:** no request reaches this computer's own addresses, but for a read-only entry whose url
    is `http://127.0.0.1:<port>` (or `localhost`, `[::1]`), with its paths given: that port alone, for its containers
    alone. In a container, 127.0.0.1 is the container, so its agents use `http://<name>.agent.internal:<port>` (the
    API's `guestURL`). A redirect isn't followed by the relay: where it leads is another request, judged as any is.
- **`containers`:** where it applies: `sessions` (a new entry's, unless said) and `admin`, the containers, and, for an MCP
  server, `mac`: the sessions on this computer itself (below, "Sessions on this computer"). That's how
  the admin container gets its own token for a host: a second entry, without Visor knowing what the host is.
- **`sessions`:** for an MCP server, the ids of the sessions it's for; none: every one in its containers. The pass-through
  looks at each call, by the session its agent's token names, and refuses any other (403, saying who can add it), one
  made or moved in later too. An empty list is nobody's. The others in the container still see the server listed, as
  they share one configuration. Only the owner adds to a list or takes it away (this Mac's Visor, the password, a front that
  vouches); the admin token and `tool_servers` can only shorten it. Not for `mac`, nor for a plain address, whose
  requests don't say which session they're from. A Visor from before 0.117 doesn't know the list: gone back to, it lets
  every session of the containers in. Agents in one container run as the same user, so a list guards against mistakes
  and is no wall between them. With any other credential such an entry isn't removed or given another address either, nor
  is another made at its host and port: that would be a way round the list.
- **`elsewhereOnly`:** its calls never reach this computer itself: each address its name leads to is looked at as the
  pass-through (and Settings' Check) connects to it. Set on what `tool_servers` adds, whose address was an agent's to
  give; the owner alone takes it off. It isn't known to a Visor from before 0.117. Whoever changes where that name
  leads can have its calls go to another computer, a listed entry's server among them, but never to this one.
- **Built in:**
  - Visor's own MCP (send_message and the rest), listed to every agent, its auth the server's own;
  - GitHub's entries, their auth the gate's.
  Both are shown in the list and can be switched off. The gate's repository checks are its own and unchanged.

## How it applies

- **Container sessions:** every request leaves through the relay, which matches it against the entries as it comes:
  - an https host is intercepted as GitHub's is (TLS ended with agent-proxy's entries' authority, which the guests
    trust), and the header added. The authority signs only for a host that has an entry for that container at that
    moment, never an address or GitHub's or Anthropic's hosts. Its key stays in the host's keychain and never enters a
    guest. A name constraint can't follow entries that change live, so its constraint excludes IP addresses alone; the
    relay decides what it signs for. So the guests trust it for any DNS name, container-wide: its key
    (`agent-proxy/entries-ca-key.pem` in the host's keychain) is as sensitive as GitHub's authority's, and is never
    exported, logged or copied into a guest. It never signs for a host that reads as an IPv4 address, one whose last
    label is a number (`2130706433`, `0x7f.0.0.1`, `127.1`); `123.example.com` is a name. Without it (a locked
    keychain), an https entry's connections are closed, never tunnelled;
  - an entry's name is looked up by the host's resolver at each connection. An https entry's host is checked by its
    certificate, but an http entry's token goes to whatever the name resolves to: where that DNS isn't trusted, use
    https, or pin the address in the http entry's url (`http://100.64.0.7:7481/…`);
  - an http host gets the header on the plain request;
  - anything else is relayed untouched, as egress allows. An entry's host is allowed.
  A guest's own value for an entry's header is always replaced. The agent's config holds the URL alone: the token
  never enters the guest.
- **Native sessions:** they reach the same hosts directly, with no proxy in between. Their MCP config gets each MCP
  entry's URL, and its header with the token filled in from the keychain at the session's start. That's what
  `mcpEndpoints` does today, so a change of token or URL reaches a native session at its next start.
- **Told to the agents:** each MCP entry is written into the session's MCP config: a container's `.claude.json`
  (ContainerClaudeMCP), a native session's `--mcp-config`. The session's instructions also list them by name and URL,
  so an agent knows what exists even before calling one.
- **Live:** the relay reads the entries (`agentProxy.entries` in settings.json, held by the server) and their tokens at
  each request, so an edit applies to the next one. A container agent's MCP config is written at each boot, and on a
  change for agents already running (Claude reads `.claude.json` again at its next start; the instructions say so).

## Tool names

An entry's `name` is the MCP server's name in the agent's config, so tools are `mcp__<name>__<tool>`. The migration
keeps today's name for each server, so every tool's name stays as it is. Visor aggregates no server's tools: there's no
pass-through left to do it.

## Migration (at the first start of the release that ships it)

For each `agentProxy.mcp.upstreams` entry:
1. An entry of the same `name`, `url` the upstream's, `mcp: true`. Its secret header becomes `auth`, the keychain item's
   name kept (`mcp/<upstream>/<header>`), so no secret moves.
2. The upstream's `$SESSION_ID` header, a session's id filled in, is dropped, with the server's agreement: the token
   says who's calling. If a server still needs it, `auth` takes an optional `sessionHeader`.
3. `containerHost` (X-Forwarded-Host for a guest) is dropped: a guest reaching the server by its real URL reaches its
   URLs the same way.
4. The admin container's key for that server stays the pass-through's, with its audit and withheld tools: no entry is
   made of it. The relay refuses any host:port an MCP entry uses, so no other entry can shadow one.
5. `mcpEndpoints` entries that pointed at the pass-through (`127.0.0.1:7439/mcp/<upstream>`) are dropped: the entry
   lists itself now.

Each step is logged, and the old settings are kept beside (`settings.json.before-entries`).

Moving a server to another computer is then one live change: the entry's URL. The command line does it, with the
token's value only ever on standard input:

```sh
Visor agent-proxy entry-set studio-mcp --url=https://mac-b.example.ts.net:7481/mcp --header=API_KEY --token=entries/studio-mcp --mcp
printf '%s' "$KEY" | Visor agent-proxy secret-set entries/studio-mcp
```

## The API, Settings and the command line

- **API:** `GET /api/agent-proxy/entries`, and `PUT` and `DELETE /api/agent-proxy/entries/<name>`. A `PUT` sets the
  fields given. Each token is said as set or not, never its value.
- **Check:** `POST /api/agent-proxy/entries/<name>/check` asks an MCP entry's server for its tools now, with its token:
  `{"answers": true, "tools": 12}`, or `{"answers": false, "problem": "It refused the token."}`.
- **Restart:** a container's agent is told of its servers as it starts. Each MCP entry says how many running agents
  started without it (`without: {idle, working}`), and `POST /api/agent-proxy/entries/<name>/restart` starts the idle
  ones again; one at work is never cut short. Settings has the button.
- **Settings:** a Proxy & MCP Servers section with the list, and a form that adds an MCP server: its name, address and
  token, and a switch for each place it applies. The token is typed on this Mac and goes straight to its keychain, over
  no API. `Authorization: Bearer <token>` unless another header is given under Advanced. Check says whether it answers.
- **Command line:** `Visor agent-proxy entries|entry-set|entry-remove`, over the server's socket with the admin token from
  the keychain, and `secret-set` for tokens, from standard input. Nothing secret is printed.

## Sessions on this computer (`mac`)

An MCP entry with `mac` among its `containers` is among the tools of the sessions run on this computer itself, as
`<name>__<tool>` of Visor's own server, on or off in each session as `mcpEndpoints` are. The server calls the
pass-through for them (`http://127.0.0.1:7439/mcp/<name>`) with the sessions' token (`mcp/token`, made when the first such
entry is set), so the entry's token, its withheld tools and its session header are the pass-through's here too. One of
`mcpEndpoints` with the same name stands instead.

## Which session is calling

Every call from a container carries `CLIENT_ID: <session id>` (or the entry's `sessionHeader`), from the agent's own token:
whatever the agent sends of that name is replaced. A native session's is the server's to fill.

## A server that's off

- A call is answered 502, with why (`http://127.0.0.1:8000/mcp doesn't answer: Connection refused`); the session works on.
- An agent connected before keeps the server's tools, and they work again once it's back.
- Codex (0.180) started while it's off tries again at each turn, and has the tools at the first turn after it's back.
- Claude Code (2.1.356) started while it's off tries for some seconds, then not again: it needs Restart Agent (or `/mcp`).
- For a session on this computer itself, Visor's server asks again within a minute, whenever the agent asks for its tools.

An https server is reached over TLS checked against this computer's trust, by its name (or, given by its IP address, by
a certificate for that address); one whose certificate isn't good is
never sent the token.

## Open

1. Native sessions reach entries directly, the token filled into their MCP config at start, rather than through the
   proxy. OK?
2. `sessionHeader`: keep it as an option of `auth` (a server attributing work to sessions), or drop it?
