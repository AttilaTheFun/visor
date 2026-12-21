# Any number of containers, each a computer agents run on (design, 15 Dec 2026)

**The direction (14 Dec 2026, docs/menu-bar-app.md §4):** Containers › Set Up Containers… needs the Visor volume, made by
hand or with Visor Disk Utility. Then the person makes or deletes any number of containers, admin or regular, and each
is shown as a computer agents run on. There's no setup at launch: until a container is made, there are none.

## Today

Visor has exactly two containers, and the code is built around that number:
- **Two settings:** `containers.default` (the Sessions container) and `containers.admin`, each with its switch, CPUs,
  memory, idle minutes, image and checkouts' folder.
- **Two fixed relay leases:** `visor-sessions` and `visor-admin`, each with its relay token. The admin one is in the
  data-protection keychain.
- **Two VM folders:** `Containers/default/` and `Containers/admin/`, beside shared assets (the kernel, image store,
  templates and Linux programs).
- **Placement:** a session says `placement: container`, and `adminContainer: true` when it's the admin one.
- **agent-proxy:** an entry's `containers` names the kinds (`sessions`, `admin`), and the admin credentials (GitHub as
  the owner, Nimbus as the admin) are attached on the `visor-admin` lease alone.
- **The size of the change:** about 26 files name the admin container.

## The model

A **container** is one VM with:
- **an id:** lower-case letters, digits and `-`, fixed when it's made;
- **a name** the person gives it ("Sessions", "Builds", "Admin");
- **a kind:** `regular` or `admin`;
- **its settings:** on or off, CPUs, memory, idle minutes, an image digest, a checkouts' folder.

What follows from that:
- **Settings:** `containers` becomes a list:
  `[{"id": "sessions", "name": "Sessions", "kind": "regular", "enabled": true, "memoryGiB": 32, …}, …]`.
- **Lease:** `visor-<id>`, with its own relay token, `agent-proxy/relay-token/visor-<id>`. An admin kind's token is in
  the data-protection keychain, as today's admin one is.
- **Folders:** its VM in `Containers/<id>/`, and its sockets `run/relay-<id>.sock` and `run/driver-<id>.sock`. The
  kernel, image store, templates and Linux programs stay shared.
- **The guest:** each container sees the same paths: `/Volumes/Sessions` and `/Volumes/Sources`, plus `/Volumes/Admin`
  for an admin kind. Sessions' folders are on the shared volume, so a session moves between containers by its
  conversation alone, as it moves today.
- **The kind decides what agent-proxy attaches.** An admin kind's streams get the owner's GitHub and the admin Nimbus
  key, as `visor-admin`'s do today. A regular kind's get the bot's. agent-proxy learns each lease's kind from the
  server's settings, read live as entries are. A lease it doesn't know is refused.
- **Entries:** an entry's `containers` keeps naming kinds (`sessions` meaning regular, and `admin`), so an entry applies
  to every container of a kind. Naming a container by id is a possible addition, not part of this.

### Moving from two to many

At the first start of the release that ships it:
- `containers.default` becomes `{"id": "sessions", "name": "Sessions", "kind": "regular", …}`;
- `containers.admin` becomes `{"id": "admin", "name": "Admin", "kind": "admin", …}`.

That keeps their leases (`visor-sessions` and `visor-admin`), their relay tokens, their VM folders (`Containers/default/`
renamed to `Containers/sessions/`) and every session's placement. The old fields are written too for one release, so a
rollback finds them. A Mac with neither container gets an empty list: no containers until one is made.

### Sessions

- **Placement:** `placement: container`, with a new `containerID`. `adminContainer: true` is still sent for an admin
  kind, so older clients see what they saw.
- **Moving a session:**
  - **Move to:** `POST /api/sessions/<id>/moveToContainer {"container": "<id>"}`. A move into an admin kind keeps the
    admin rules: the movers, the hours, the record in `admin.json` and `admin-audit.jsonl`.
  - **Move out:** `moveOutOfAdmin` and `release_admin` carry on as today. The session goes back to the regular
    container it came from if it's still there, else the first regular one that takes sessions, else this computer.
- **A new session:** `POST /api/container/sessions` takes a `container`, the first regular one if none is named.
- **Deleting a container** is refused while any session is placed in it: move them out first. The container must be
  stopped. Its VM folder is deleted; the sessions' folders on the shared volume are kept.

### Shown as computers

The server lists its containers as places sessions run. Clients show each as a computer of its own, under the Mac that
runs it:
- **The sidebar:** "Mac Studio", then "Sessions", "Admin" and "Builds" beneath it. Each shows its state (running,
  stopped, starting) and lists the sessions placed in it. The Mac's own sessions stay under the Mac.
- **New Session:** "Where:" lists the Mac and each container that takes sessions.
- **A session's Move menu:** lists the other places it can go.
- **The API:**
  - `GET /api/containers`: each one's id, name, kind, state, egress check, settings and session count;
  - `POST /api/containers`: make one;
  - `PUT /api/containers/<id>` and `DELETE /api/containers/<id>`;
  - `POST /api/containers/<id>/start`, `…/stop` and `…/restart`.

  Today's `/api/container` and `/api/container/admin` answer for `sessions` and `admin` for a release, then go.
- **Other computers:** a client connected to several Macs shows each Mac's containers under it. Containers aren't
  separate servers: one server, its places.

### Set Up Containers…

The menu's Containers › Set Up Containers… opens a window (Settings › Containers until it ships):

- **Without the Visor volume:** "Containers need a volume named Visor." With Open Visor Disk Utility, and a line on
  making it by hand. Nothing else.
- **With it:** the list of containers, each with its name, kind, state, memory and session count, and Start or Stop.
  - **+ (Add Container…):**
    - a name;
    - the kind: Regular, or Admin, saying "sessions here act with your GitHub and Nimbus rights";
    - CPUs and memory, defaulting to what's left of this Mac's.
  - **−:** delete; refused while sessions are placed in it.
  - **Selecting one:** its settings, as today's sections show them: the switch, CPUs, memory, idle stop, image,
    checkouts, the requirement checks, and the Claude sign-in. Claude's accounts are agent-proxy's, shared by every
    container.
- **Memory:** the running containers' memory is added up against this Mac's, less 4 GB for macOS. A start that would go
  over it says so. Overcommitting CPUs is fine.

The menu's status lines count sessions per container: "12 in Sessions", "3 in Admin", replacing the two fixed lines.

## Order

1. **The model:**
   - settings as a list, the move from two to many, and leases per container;
   - agent-proxy's lease → kind, read live;
   - `GET`/`POST`/`PUT`/`DELETE /api/containers`.

   The two existing containers keep working unchanged. Tested on Linux, with the engine's stand-in backend, by making
   and deleting a third container, a regular one and an admin one.
2. **Placement by container id:** moves, new sessions, the admin rules per admin container; `SessionInfo.containerID`.
3. **Set Up Containers…:** the window, replacing Settings' two container sections.
4. **Clients:** the containers as computers in the sidebar, New Session's "Where:", and the Move menu. iPhone, iPad and
   Mac first; Android and the web from the same AgentUI views.

Each step is checked on a Mac VM: three containers made and started, a session moved through each, and one deleted.

## Open

- **More than one admin container:** each has its own placements and hours. Is one enough in practice? The design
  allows several, and costs nothing for one.
- **Per-container entries** (an MCP server for one container alone): later, if needed.
- **Memory:** whether a container that would exceed the Mac's memory may start at all, or only with a warning. Planned:
  refused, saying how much is free.
