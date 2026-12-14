# agent-proxy as a forward proxy with host rules (design, 14 Dec 2026)

Decided 14 Dec 2026: Visor knows nothing of any MCP server's product. agent-proxy is a plain forward proxy for the
containers' sessions, configured only with which hosts get which credential. Sessions get their MCP servers by plain
URL. Rules and secrets change live: through the settings API, Settings and a host command, with no restart.

Planned, not built. It replaces named MCP upstreams (`agentProxy.mcp.upstreams` and the `/mcp/<name>` pass-through).
Until it ships, sessions stay on today's setup.

## Today, and what goes

- **Named upstreams:** containers' MCP calls go to `mcp.agent.internal/mcp/<name>`, agent-proxy's pass-through, which
  forwards to the named upstream and adds its secret headers. Native sessions do the same on loopback 7439.
- **Names in the code:**
  - the servers containers may reach (`NativeMCPProxy.containerServers`, two product names);
  - the admin container's own key for one of them (`admin/nimbus/authorization`, `AdminMCP`);
  - the docs' examples.
  All of these go.
- **Per-call headers:** a session's id filled into a header (`$SESSION_ID`) and `X-Forwarded-Host` for a container
  (`containerHost`). The first becomes a rule's option (below). The second goes: a container that reaches the server by
  its real URL reaches its URLs the same way.
- **GitHub:** the relay's GitHub interceptor adds the gate's credential (a token, or the GitHub App's installation
  tokens) to GitHub's hosts. It becomes rules (below).

## Host rules

`agentProxy.rules`, a list kept in settings.json:

```json
{"host": "mac.example.ts.net:7481", "header": "API_KEY", "credential": {"secret": "hosts/mcp-mac"},
 "containers": ["sessions", "admin"], "sessionHeader": "CLIENT_ID"}
```

- **What a rule matches:** a request any container makes to that host (and port: 443 when none is given), through the
  relay. agent-proxy adds the header and passes everything else on as it came.
  - An https host is intercepted as GitHub's is today: TLS ended with agent-proxy's authority, which the guests trust,
    then a new TLS connection to the host.
  - An http host gets the header on the plain request.
  - A host with no rule is relayed untouched (CONNECT, or plain HTTP), as egress allows.
- **The credential:** where the header's value comes from.
  - `{"secret": "<name>"}`: a value in the server's secrets (`agent-proxy/<name>`), set with `agent-proxy secret-set`,
    read again within a minute.
  - `{"githubApp": true}`: the GitHub App's installation token, as the gate mints it today.
  - Anthropic's credential stays its interceptor's (several accounts, with failover) and isn't a rule. It's named in the
    rules list as built in.
- **`containers`:** which containers the rule is for. That's how the admin container gets its own key for a host
  without Visor knowing what the host is. A host may have one rule per container.
- **`sessionHeader`** (optional): a header that carries the calling session's id, from the agent's relay token, so the
  server knows whose call it is. It replaces `$SESSION_ID` in an upstream. A guest's own value for that header is
  always replaced.
- **Egress:** a rule's host is allowed through the relay (it joins `egressAllow`).
- **GitHub's rules** come built in:
  - the hosts are `github.com`, `api.github.com` and the like, and the credential is the gate's;
  - they're listed, and switchable, like any other rule.
  The gate's checks (which repositories, the admin trail) are its own and unchanged.
- **Live:** the relay reads the rules at each new connection, as the upstream table did on the parked branch. A change
  takes effect at the next connection, and a connection open now finishes as it began. Nothing restarts.

## Sessions' MCP config, and tool names

- **One list for every session:** `mcpEndpoints` (Settings › MCP Servers): name, URL, plain headers, secret headers,
  on by default or not.
  - **Native sessions** call the URL directly. Secret headers are filled from Visor's keychain into the session's
    MCP config at its start, as `mcpEndpoints` does today, and `$SESSION_ID` is filled there too. They don't go through
    agent-proxy.
  - **Container sessions** get the same list in their Claude folder's `.claude.json` (ContainerClaudeMCP), with the
    plain URL and no secret header. The host rule adds the credential as the call leaves.
- **Tool names don't change:** Claude names an MCP server's tools `mcp__<name>__<tool>`, after the entry's name in the
  session's config. An entry named as it is today keeps every tool's name. Visor aggregates no server's tools: there's
  no `/mcp/<name>` pass-through to do it.
- **Visor's own MCP** (send_message and the rest) is one more entry: its URL, with the server's own credential as a
  rule for containers.

## Migration (at the first start of the release that ships it)

For each `agentProxy.mcp.upstreams` entry:
1. A rule for its URL's host and port:
   - one per secret header, the secret's name kept (`mcp/<upstream>/<header>`), so no secret moves;
   - `$SESSION_ID` in a plain header becomes `sessionHeader`.
2. The `mcpEndpoints` entry that pointed at the pass-through (`127.0.0.1:7439/mcp/<upstream>`, or the container
   dial-in's address) gets the upstream's URL in its place, and keeps its name, so tool names don't change.
3. The admin container's key (`admin/nimbus/authorization`) becomes a rule for the same host, for the admin container
   alone, the secret's name kept.
4. `agentProxy.mcp` goes once nothing points at it. Logged line by line, and the old settings are kept beside the new
   (`settings.json.before-host-rules`).

Moving a server to another computer is then two live changes, with no restart: the entry's URL (Settings, or the
API), and the rule's host. The command line takes both:

```sh
Visor agent-proxy rule-set mac-b.example.ts.net:7481 --header=API_KEY --secret=mcp/hosts/api_key
Visor mcp-set <name> --url=https://mac-b.example.ts.net:7481/<path>
```

## The API, Settings and the command line

- `GET/PUT/DELETE /api/agent-proxy/rules/<host>`. The existing `GET/PUT /api/mcp` for the endpoints, changed live.
- Settings: Host Rules and MCP Servers sections.
- `Visor agent-proxy rule-set|rule-remove|rules` and `Visor mcp-set|mcp-remove|mcp`, over the server's socket with the
  admin token from the keychain. Nothing secret is ever printed. Secrets stay `agent-proxy secret-set`'s, from standard
  input.

## Open

1. Native sessions: confirm they call their MCP URLs directly with their own secret headers. The alternative is native
   calls through agent-proxy too, which a dumb container proxy doesn't need.
2. Whether a rule's `sessionHeader` is kept, or a server learns the session some other way.
3. The GitHub gate's repository checks stay as they are (policy, not credentials), unless they should go too.
