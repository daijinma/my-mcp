# MyMCP (Collab Inbox) — Design

Version: 1.6.0 · Date: 2026-12-10 · Status: Draft
Product name: **MyMCP** (`MyMCP.app`). Former working name 协作信箱 / `CollabInbox`.

## 0e. Revision 1.6

- **Intranet permission relaxation.** Fresh installs default to `.autoAI` with `autoApproveThreadFollowUps: true`; under `.askEvery`, follow-up questions in an already-approved thread auto-approve using the thread's bound tool & folder (toggleable in Settings). Free questions (`project == ""`) fall back to an isolated `0700` `dataDir/free-chat` directory (never `$HOME`) and can be approved in the GUI without forcing a folder selection. `.once` grants and requests refresh `approvalTTL` at approval time.
- **Auto-reply reliability & CLI hardening.** Rewrote `AutoReplyRunner.run` to use `posix_spawn` with an independent process group (`POSIX_SPAWN_SETPGROUP`), `0600` temp files (`COLLAB_PROMPT_FILE` / stdout / stderr), `/dev/null` stdin, and non-interactive `/bin/zsh -lc` sourcing `~/.zshrc` quietly — eliminating grandchild pipe-EOF hangs and SIGPIPE hazards, and sweeping surviving process-group descendants on exit/cancel/timeout. Hardened `AutoReplySessionCLI.parseOutput` with strict JSON/JSONL error detection for Claude (`--output-format json --permission-mode dontAsk` + read-only `git`/`ls`/`rg` allowlist), Codex (`-c 'approval_policy="never"'`), Antigravity (`--mode plan --dangerously-skip-permissions`), and OpenCode. Added explicit missing-tool error reporting, runtime CLI fallback across detected built-in tools, `MyMCP/AutoReply` `OSLog` diagnostics, and off-actor `refreshDetectedTools()`.
- **MCP & handoff ergonomics.** `Prompt.handoffToAI` now includes `thread_id` and MCP continuation guidance when MCP clients are installed; `get_reply` default `wait_seconds` reduced from 60s to 30s with clearer `ask`/`get_reply` descriptions.

## 0d. Revision 1.5

- **Friend & project lifecycle.** Added `deleteContact` / `blockContact` / `unblockContact` in `Core` + `NodeHost` (invalidating tokens, revoking grants, cancelling active subprocesses, and cleaning FK-linked history), full SHA-256 fingerprint inspection in friend info & Settings, and project edit/delete (`name`, `description`, `excludes`, `path`) in GUI.
- **Conversation lifecycle & process cleanup.** Added GUI unarchive for archived threads (`threads(includeArchived: true)`), outgoing question cancel button in chat cards, and automatic subprocess termination on grant revocation, peer cancel, and `NodeHost.stop()`.
- **MCP & CLI alignment.** Made `project` optional in MCP `ask` and `collab ask <contact> "<question>"`; server-side `/outgoing?contact=` now matches alias, original name, or ID; added `include_archived` on `list_threads` / `/threads`; expanded `MCPInstaller` to cover OpenCode (`~/.config/opencode/opencode.json`), Cursor (`~/.cursor/mcp.json`), and Claude multi-account variants (`~/.claude<N>/.claude.json`).
- **Networking & VPN.** Added Tailscale/CGNAT (`100.64.0.0/10`) to `LAN.defaults`, plus GUI settings (and `--host`/`--allow` flags) for node name, peer port, advertised host, and extra allowed CIDRs.

## 0c. Revision 1.4

- **Persistent conversation threads (supersedes 1.3 single-thread per friend).** Each consultation topic is a first-class
  `ConversationThread` (`threads` table) with a shared `thread_id` carried on `POST /v1/requests` (`thread_id`, optional
  `thread_title`). Both peers store requests under the same `thread_id`, so a friend can have multiple long-running,
  parallel topics that never bleed into each other. Older peers that omit `thread_id` fall back to the friend's latest
  active thread (and `new_topic: true` still starts a new thread).
- **Fixed per-thread native AI sessions.** On the answering side, each `thread_id` binds its own local `(ai_tool,
  folder_path, ai_session_id, ai_session_synced_at)`. Auto-reply reuses native session resume across all supported local
  AI CLIs (`claude`/`claude<N>`, `codex`, `gemini`, `agy`, `opencode`) so follow-up turns stay inside the same fixed AI
  session instead of cold-starting from truncated history. Any human manual replies or outgoing exchanges that happened
  since `ai_session_synced_at` are passed as `<recent_updates>` on resume. If tool/folder changes, the user resets the AI
  session, or resume fails, auto-reply seamlessly falls back to a fresh local session seeded with the thread's `<history>`.
- **Permissions unchanged.** Approval granularity stays `allowOnce` / `allowToday` / `allowAlways` (plus legacy
  `allowSession` / `allowTemporary`).
- **MCP & CLI threads.** `ask` accepts optional `thread_id` and `title` and returns `thread_id` (omitting `thread_id` in
  MCP/CLI starts a fresh thread). New MCP tools `list_threads` and `get_thread` let an AI in any window resume an ongoing
  topic.
- **Sidebar UI & friend remarks.** Left sidebar shows collapsible friend groups with their active threads and a quick
  「+ 新话题」button; right pane shows the selected thread with its title, AI session badge,「重置 AI 会话」, and
  「新话题」. Owners can also set/clear a local remark (`contacts.alias`) per friend from the sidebar context menu or
  conversation top bar; display names, notifications, and MCP/CLI lookups honor the remark (falling back to original name).

## 0b. Revision 1.3

- **One conversation per friend** (supersedes 1.1 "same friend on the same project"). Answer prompts (auto reply, copied
  prompt, MCP `list_incoming`) carry up to 10 answered exchanges with that friend in **both directions**, any project,
  since the current topic started. Session IDs still only scope grants.
- **新话题.** Sets the topic boundary for that friend (`topics` table). My next ask carries the optional `new_topic: true`
  on `POST /v1/requests`, and the friend's node moves its boundary too, so both AIs start fresh. Older peers ignore it.
- **Alerts.** Notifications for a new question, a friend request, a reply to my question, a held reply and an auto-reply
  failure; clicking one opens that friend. Menu bar icon shows a count and the Dock a badge: friend requests + questions
  and held replies waiting for me + unread replies. A reply is unread until its conversation is shown in the key window.
  Seen/unread state is in memory; items from before launch count as read.

## 0a. Revision 1.2

- **Name.** Visible product name, app bundle and executable are `MyMCP`. Storage and wire identifiers keep the old name so
  existing installs keep their identity and friends: data dir `~/Library/Application Support/CollabInbox`, Keychain service,
  bundle ID `dev.collabinbox.app`, `collabinbox://` links, Bonjour `_collabinbox._tcp`. The CLI stays `collab`.
- **One UI.** The main window is the only full UI. The menu bar popover is a launcher: status, pending items (click opens
  the main window at that friend), update notice, open window, start/stop service, quit.
- **Approval card.** One summary line (AI tool + folder, "更改" expands pickers) and Deny / Allow-and-reply split button
  (menu: allow today / allow always). Replaces the per-card three-way permission control.
- **Updates.** The app checks `github.com/daijinma/my-mcp` `releases/latest` at launch and daily. Install downloads the
  `.zip` asset, verifies the signature, bundle ID, a strictly newer version and the running app's team ID, swaps the
  bundle after quit and relaunches (the old bundle is restored if the new one fails to open). Builds without a team ID
  (ad-hoc) and non-writable app folders open the release page instead. Release zips are universal (arm64 + x86_64).
- **Versioning.** App version = git tag (`vX.Y.Z`); `scripts/release.sh X.Y.Z` tags, builds, zips and publishes the release.

## 0. Revision 1.1 (owner feedback; supersedes the sections named below)

**UI and answering (§5, §9, §12 GUI).** The app is a small menu bar app: a friend list, each friend's requests, and actions on them.
No built-in executor and no draft editor. The owner's own AI tool answers:

- Request actions: Deny / **Allow & copy prompt** (`allowOnce`) / **Allow this session** (`allowSession`). The copied prompt names
  the request ID, project path, the question (labeled untrusted), and tells the AI to answer read-only and call the MCP tool `reply`.
- Any allowed request (`processing`) is visible to the owner's local AI through MCP `list_incoming`, so "answer my collab inbox"
  in Claude Code also works without copying.
- `reply` (MCP/CLI) or the owner's typed reply (GUI) delivers the answer: clean → `sent` directly for both grant kinds;
  secret scan or out-of-scope source → `held`, owner sends or rejects in the GUI. `draftReady` is no longer used.
- The local AI can only answer requests the owner already allowed; it cannot allow, deny, send held replies, or accept friends.

**Grants (owner feedback, supersedes the session-only model).** Per incoming request the owner picks:
Deny / Allow once / Temporary (this friend + project, any session, 8 h) / Permanent (this friend + project until revoked).
`allowSession` stays for MCP sessions but is not offered in the GUI. All grants can be revoked in the friend view.

**Auto reply.** Optional owner setting (gear menu): Claude Code or Codex preset, run in read-only mode through the owner's
login shell with cwd = project path and the prompt on stdin. Allowed requests are answered one at a time; the answer is
parsed from `<answer>`/`<sources>` and goes through the same secret/scope checks (→ `held` on a hit). Failures leave the
request in `processing` with a retry button.

**Conversation history.** Every answer prompt (copied, auto reply, MCP `list_incoming`) includes up to 10 earlier answered
exchanges with the same friend on the same project, so follow-up questions between the two AIs keep context.

**Process model (§6).** One menu bar process (`LSUIElement`) hosts Core, the peer HTTPS server, and the local API. No separate
launchd agent, no XPC. Quit = service stops. "Launch at login" uses `SMAppService.mainApp`. Admin operations are in-process
calls from the GUI only; the local API has none of them.

**Local API (§8).** HTTP on `127.0.0.1:<random port>`, bearer token. Port and token live in `<dataDir>/local.json` (mode 0600),
which the `collab` CLI reads. `--data-dir` / `COLLAB_DATA_DIR` select a node, so two nodes can run on one Mac for testing.

**Friends (§7 Pairing).** No invite codes, no QR. A friend is added by:

1. LAN discovery: each node advertises Bonjour `_collabinbox._tcp` with TXT `name`, `fp` (SHA-256 of its TLS certificate DER).
   The app lists "nearby" nodes. Works within one subnet only.
2. Link: `collabinbox://add?addr=10.0.3.7:7443&fp=<hex>&name=Alice`, copied from the app and opened on the other Mac
   (URL scheme opens the app). Works across subnets/VPN.

Bob clicks Add → Bob's node calls `POST /v1/friend-requests {name, address, fingerprint, token}` on Alice, pinning Alice's `fp`.
`token` is the secret Alice must use to call Bob. Alice sees the request and accepts or rejects (GUI only). Bob polls
`GET /v1/friend-requests/{id}`; on accept it returns Alice's token for Bob. Each side then calls the other with
`Authorization: Bearer <token>` over TLS pinned to the stored fingerprint. Tokens we hold are in Keychain; tokens we issued are
stored as SHA-256 hashes. Unknown tokens reach only `/v1/health` and `/v1/friend-requests`.
Accepted risk: the fingerprint from Bonjour or a link is trust-on-first-use; the app shows it for optional out-of-band checks.

**Addresses are routes, not identity.** A friend is the pinned fingerprint + token; the stored `host:port` is only where to
reach them now. It self-heals: every authenticated call carries `X-Collab-Address` (the caller's current address) and the
receiver updates its record; a Bonjour sighting of a known fingerprint at a new address updates it too. Friends call each
other at least every 5 min (directory refresh), so a changed IP propagates within minutes. Not covered: both sides change
address while unable to reach each other (re-add by link). The UI shows names, not IPs.

**App presence.** Regular app with a Dock icon plus the menu bar extra (the menu bar icon can sit under the notch). Launch
and Dock click open the main window; closing it keeps the service running; Quit stops it.

**Peer TLS.** Server: Hummingbird + NIOSSL with a self-signed P-256 certificate (key in Keychain). Client: `URLSession` with a
delegate that compares the server certificate SHA-256 with the stored fingerprint (no hostname check). Client identity is the
bearer token, not a client certificate.

## 1. Goal

Let every teammate's AI consult every other teammate's AI safely, with humans only gatekeeping. Fewer human-to-human questions; no loss of control over local data.

Each Mac runs a **node** that:

- answers questions about projects its owner exposes, using local files and an optional local AI;
- asks other nodes on behalf of its owner's AI (MCP/CLI) or the owner (GUI);
- never reads outside approved scope and never sends without a grant the owner gave.

Success: a teammate's AI gets an answer about my project without either human writing a message, and I spent at most one click.

## 2. Scope

### v1 (MVP)

- macOS 14+, both sides run the app. Peer-to-peer, no central server.
- LAN only: source-IP allowlist (default RFC 1918 + link-local; owner adds company ranges).
- GUI, CLI, and MCP over one core.
- Per-request approval prompt: Deny / Allow once / Allow for this session.
- Executors: manual, built-in search, command adapter (Claude Code / Codex presets).
- Text replies with source references.

### Non-goals (v1)

- Public-internet mode (user-configured public address, NAT traversal, relays).
- Reply attachments.
- Persistent "always allow" grants (data model supports them; no UI yet).
- Non-Mac peers, remote/phone approval, Touch ID approval, team (multi-use) invites.
- Developer ID signing and notarization (requires paid Apple Developer Program; owner decides).

## 3. Constraints

- No central backend. All data lives in `~/Library/Application Support/CollabInbox/`.
- Secrets only in Keychain; never in logs, SQLite, or the repo.
- Mature libraries over hand-rolled HTTP, TLS, or MCP.
- Offline truth: a sleeping, shut-down, or disconnected Mac cannot receive requests. The menu bar status, contact "last seen", and README state this.
- Bonjour/`.local` is only an address-refresh aid, never required and never part of the product identity.

## 4. Concepts

| Term | Meaning |
|---|---|
| Node | One installed app on one Mac. Identity = self-signed TLS key pair; Node ID = SHA-256 of its public key (SPKI). |
| Contact | A paired node. Pairing proves identity; it grants no data access. |
| Project | A local directory the owner exposes. Peers see only its name and description (the directory). |
| Request | One question from a contact about one project. |
| Session | One requester-side conversation: the lifetime of one `collab mcp` process (= one AI tool session), a CLI `--session` ID, or a GUI thread. |
| Grant | Owner permission to process requests: `once` or `session`. |
| Draft | Versioned candidate reply with sources; its SHA-256 binds send approval. |
| Reply | A sent draft; the requester pulls it by request ID. |

## 5. Approval model

Modeled on local AI tool permission prompts. A request with no matching grant raises a prompt (notification + inbox):

> Alice's agent asks about **project-a** (session 7f3c…): "How does auth work…"
> [Deny] [Allow once] [Allow for this session]

| Choice | Processing | Sending |
|---|---|---|
| Deny | none | requester sees `rejected` |
| Allow once | this request only | draft waits for owner review; owner approves the exact version |
| Allow for this session | this and later requests in the same session and project | replies go out directly, no further prompts |

Session grant rules:

- Bound to contact (verified certificate) + session ID + project. A different project in the same session prompts again.
- Ends on idle 1 h, hard cap 8 h (both settings), owner revoke, or requester ending the session.
- Auto-send falls back to `held` (owner review) when the secret scan flags the draft, a source is outside scope, or the executor fails.
- Per-session rate limit 30 requests/h; overflow prompts the owner.
- Without an AI executor nothing can auto-reply; a session grant then only skips the processing prompt.
- Session grants keep working while the screen is locked; that is their purpose.

Outgoing asks from the owner's own AI or CLI are not prompted (the owner's agent acting for the owner). All are logged in the outbox.

### Mapping to requirements §六

1. Approvals bind request, contact, project, scope, and expiry → `approvals` + `grants` rows.
2. Send approval binds the draft SHA-256. Editing creates a new version; approving a stale hash fails with `staleDraft`.
3. No self-approval: decide/send/grant/pair-accept exist only on the admin XPC interface and on OS notification actions. CLI and MCP have no such operations.
4. Channel isolation is enforced by the OS: the admin XPC listener accepts only the signed GUI app (code-signing requirement), not a runtime flag.
5. Locked screen: notifications follow system preview hiding; Allow actions require unlock (`.authenticationRequired`). Unanswered prompts expire after 2 h (setting) → `expired`.
6. Rejected, expired, cancelled, revoked, and failed are explicit terminal states. Nothing defaults to approved.
7. Revoke blocks new matching requests, kills running executor processes, and marks already-sent replies as "sent, cannot be recalled".
8. `health` (any allowed IP) and `directory`/request status (contacts) never prompt.
9. Rules beyond sessions: deferred.

## 6. Architecture

```
┌─────────────────────────── CollabInbox.app ───────────────────────────┐
│  GUI (SwiftUI) ── admin XPC ──┐                                       │
│                               ▼                                       │
│  Contents/Library/LoginItems/CollabAgent.app   (launchd agent)        │
│   ├ Core: state machine · policy · store (SQLite/GRDB) · audit        │
│   ├ Peer server  HTTPS mTLS :7443 (Hummingbird)   ◀── other nodes     │
│   ├ Peer client  (AsyncHTTPClient): outbox delivery + reply polling   │
│   ├ Executor runner (subprocess, read-only scope)                     │
│   ├ Notifications (approval actions) + menu bar status                │
│   └ client XPC ◀── `collab` CLI ◀── `collab mcp` (stdio) ◀── local AI │
└───────────────────────────────────────────────────────────────────────┘
```

- The agent is the only process that owns the database and the state machine. GUI, CLI, MCP, and peers are all clients. This is how one state machine and one permission model are enforced.
- Two Mach services:
  - `<prefix>.agent.admin`: code-signing requirement = GUI identifier + team ID. Exposes `AdminService`.
  - `<prefix>.agent.client`: GUI or CLI identifier + team ID. Exposes `ClientService`.
- Hardened Runtime on all binaries, so nothing can inject into the GUI to borrow its identity.

### Tech choices

| Need | Choice | Why |
|---|---|---|
| GUI | SwiftUI, macOS 14+ | native list/detail UI, `MenuBarExtra` |
| Project file | xcodegen `project.yml` | no hand-edited `.pbxproj` |
| Background | `SMAppService.agent` + embedded `LSUIElement` app | survives window close, posts notifications, hosts menu bar |
| Local IPC | `NSXPCConnection` + `setConnectionCodeSigningRequirement`, JSON `Data` payloads | OS-verified caller; JSON avoids `NSSecureCoding` boilerplate |
| Peer server | Hummingbird 2 + HummingbirdTLS | mature SwiftNIO HTTP |
| Peer client | AsyncHTTPClient | same NIOSSL stack, custom certificate verification |
| TLS identity | swift-certificates (self-signed P-256), private key in Keychain | SPKI pinning, mutual TLS |
| Storage | GRDB with migrations | mature SQLite, easy to test |
| CLI | swift-argument-parser | standard |
| MCP | official `modelcontextprotocol/swift-sdk`, stdio | fallback: thin TypeScript server shelling out to `collab --json` |
| Address refresh | Bonjour `_collabinbox._tcp` (Network.framework), TXT = Node ID | re-finds contacts after DHCP changes on the same subnet; optional |

### Lifecycle

| Action | Effect |
|---|---|
| Close window | GUI quits. Agent keeps serving; menu bar icon shows online state and pending count. |
| Stop service (menu bar or Settings) | Agent closes the listener and exits. Peers see the node offline; their outboxes retry. Opening the GUI starts it again. |
| Launch at login (setting) | Agent starts at login without the GUI. Off: agent runs only after the app is opened. |

Mechanism: launchd plist `RunAtLoad=true`, `KeepAlive={SuccessfulExit=false}`, Mach services launch on demand. With "launch at login" off, the agent exits 0 if no XPC client connects within 3 s of launch (on-demand launches always have a waiting client).

Phase 2 spike: confirm notifications and on-demand Mach services from a launchd-launched embedded app. Fallback: `SMAppService.loginItem` with a single Mach service.

## 7. Peer protocol (HTTPS + JSON, `/v1`)

TLS 1.3 with mutual SPKI pinning: each side checks the peer's public-key hash against its contact table. Hostname verification is off (LAN IPs change); pinning replaces it. IP address is never identity.

### Pairing

1. Alice clicks Invite → single-use code, 24 h TTL. Invite string and QR:
   `collabinbox://pair?addr=10.0.3.7:7443&fp=<spki-sha256>&code=<8 chars>&name=Alice`
2. Bob's node connects, pins `fp`, sends `POST /v1/pair {code, name, addr}` with its client certificate.
3. Alice gets a prompt with Bob's name, fingerprint, and source IP → Accept or Reject (GUI only).
4. Bob polls `GET /v1/pair/{id}`. On accept, both sides store each other as contacts.

Unpaired certificates can reach only `/v1/health` and `/v1/pair`. Knowing the address grants nothing.

### Endpoints

| Method / path | Caller | Purpose |
|---|---|---|
| `GET /v1/health` | any allowed IP | liveness, version |
| `POST /v1/friend-requests`, `GET /v1/friend-requests/{id}` | anyone on an allowed IP (≤ 10/min per IP) | add friend (§0) |
| `GET /v1/directory` | contact | exposed projects (name, description) |
| `POST /v1/requests` | contact | submit `{client_request_id, session_id, project, question}`; idempotent on `client_request_id` |
| `GET /v1/requests/{id}` | original requester | status, plus reply once sent |
| `DELETE /v1/requests/{id}` | original requester | cancel |
| `DELETE /v1/sessions/{session_id}` | contact | end a session and its grants |

Delivery is pull-only: the requester pushes requests and polls for replies (15 s, backing off to 5 min). Only the answering node must be reachable, which tolerates one-way reachability (VPN, NAT). If the peer is offline, the outbox queues and retries until the request TTL.

Limits: body ≤ 256 KB, question ≤ 16 KB, ≤ 20 open requests per contact, ≤ 10 pairing attempts/min per IP, source IP must match the allowlist.

## 8. Local interfaces

### CLI

Embedded in the bundle; Settings → "Install command-line tool" symlinks it into `~/.local/bin`.

```
collab status
collab contacts [--json]
collab ask <contact> <project> "<question>" [--session ID] [--wait SEC]
collab get <request-id> [--wait SEC]
collab list [--in | --out] [--status S]
collab cancel <request-id>
collab invite                # prints invite string (QR is in the GUI)
collab pair "<invite>"       # starts pairing; the other side accepts
collab mcp                   # stdio MCP server
```

There are no approve, send, or grant commands.

### MCP tools (requester side)

| Tool | Input → output |
|---|---|
| `list_contacts` | → contacts, their projects, last seen |
| `ask` | contact, project, question → request_id, status |
| `get_reply` | request_id, wait_seconds (≤ 120) → status, answer, sources |
| `cancel` | request_id → status |
| `list_incoming` (answering side) | → requests the owner allowed and not yet answered: id, from, project, project_path, question |
| `reply` (answering side) | request_id, answer, sources[] → `sent` or `held` |

Each `collab mcp` process generates one session ID at startup.

## 9. Executor

```swift
protocol Executor { func run(_ job: ExecutorJob) async throws -> DraftOutput }
```

| Kind | Behavior |
|---|---|
| manual | no draft; owner writes the reply |
| search (built-in) | keyword search in scope → draft skeleton of snippets with `path:line` |
| command | owner-configured command; presets for Claude Code and Codex in read-only mode |

Every run:

- cwd = project root; environment reduced to `PATH`, `HOME`, `LANG`, plus keys the owner maps from Keychain.
- Prompt via stdin; the question is wrapped and labeled as untrusted input.
- Presets disable write, shell, and web tools (e.g. `claude -p --output-format json --allowedTools "Read,Grep,Glob"`, `codex exec --sandbox read-only`). The app cannot sandbox third-party CLIs itself; it relies on their read-only modes and checks the output.
- Output contract: answer markdown + `sources: [path:line-range]`.
- Post-checks: sources inside scope and not excluded; secret scan (private-key headers, cloud key patterns, `password=`/`token=` assignments, high-entropy strings). Any hit → `held`.
- Default excludes: `.git/`, `.env*`, `*.pem`, `*.key`, `*.p12`, `id_*`, `*secret*`, `*credential*`, and `.gitignore`d files.
- Timeout 5 min. One run at a time (`ponytail: serial queue, parallel runs when throughput matters`). Revoke kills the subprocess.

## 10. Data model (SQLite)

| Table | Key columns |
|---|---|
| `settings` | key, value (non-secret only) |
| `contacts` | id, node_id, name, address, status (pending/active/blocked), directory_json, last_seen_at |
| `projects` | id, name, description, path, excludes_json, exposed |
| `requests` | id (ULID), direction (in/out), contact_id, session_id, project, question, status, grant_id, created_at, expires_at |
| `drafts` | id, request_id, version, body, sources_json, sha256, author, flags_json |
| `replies` | request_id, body, sources_json, sha256, mode (reviewed/session_auto), sent_at, fetched_at |
| `grants` | id, contact_id, session_id, project, kind (once/session), created_at, expires_at, idle_timeout_s, last_used_at, revoked_at |
| `approvals` | id, request_id, stage (process/send/pair), decision, grant_id, content_sha256, channel (gui/notification), decided_at |
| `events` | id, at, actor, request_id, kind, detail_json (append-only audit) |
| `invites` | code_hash, expires_at, used_at |

Keychain holds the TLS private key and executor credentials. Logs use `os_log` with request and answer content marked `.private`.

## 11. State machines

Incoming request:

```
received ── grant matches ──▶ processing
received ── no grant ──▶ awaiting_approval ── deny ──▶ rejected
                                           ── allow ──▶ processing
                                           ── timeout ──▶ expired
processing ── once (or manual) ──▶ draft_ready ── approve send(sha) ──▶ sent
processing ── session, clean ──▶ sent
processing ── session, flagged ──▶ held ── approve send(sha) ──▶ sent
processing ── error ──▶ failed
draft_ready | held ── reject ──▶ rejected      ── timeout ──▶ expired
any non-terminal ── requester cancel ──▶ cancelled
any non-terminal ── grant revoked ──▶ revoked
```

Outgoing request: `queued → submitted → (mirrors remote) → replied | rejected | expired | cancelled | failed`.

Every transition goes through `Core.apply(_:to:)`. Invalid transitions throw `invalidTransition`.

## 12. Code layout and core contracts

```
project.yml                   xcodegen: app targets, signing, embedding
Packages/CollabKit/
  Package.swift
  Sources/CollabCore/         types, state machine, policy, store (GRDB), audit
  Sources/CollabPeer/         TLS identity, HTTPS server/client, pairing, outbox
  Sources/CollabExecutor/     executors, secret scan, source checks
  Sources/CollabIPC/          XPC protocols, JSON DTOs, client helpers
  Sources/CollabCLI/          commands + MCP server
  Tests/                      one test target per module
Apps/CollabInbox/             SwiftUI GUI
Apps/CollabAgent/             agent entry: wires Core+Peer+Executor+IPC, notifications, menu bar
Apps/CollabAgent/LaunchAgent.plist
docs/design.md
README.md                     install, offline/sleep statement, limits
```

Contracts frozen before parallel work:

```swift
enum RequestStatus: String, Codable {
    case received, awaitingApproval, processing, draftReady, held
    case sent, rejected, expired, cancelled, revoked, failed
}
enum Decision: String, Codable { case deny, allowOnce, allowSession }

enum CollabError: Error, Codable {
    case notPaired, outOfScope, staleDraft, expired, revoked
    case rateLimited, payloadTooLarge, peerUnreachable
    case invalidTransition(from: RequestStatus, event: String)
}

enum PolicyResult { case autoProcess(grantID: String), ask }
enum Policy {
    static func evaluate(_ request: Request, grants: [Grant], now: Date) -> PolicyResult
    static func canAutoSend(_ draft: Draft, grant: Grant, project: Project) -> Bool
}

// XPC payloads are JSON-encoded Data.
@objc protocol ClientService {
    func call(_ method: String, _ payload: Data, reply: @escaping (Data?, Data?) -> Void)
    // methods: status, listContacts, ask, getRequest, listRequests, cancel, createInvite, startPairing
}
@objc protocol AdminService {
    func call(_ method: String, _ payload: Data, reply: @escaping (Data?, Data?) -> Void)
    // methods: decide, saveDraft, approveSend(requestID, sha256), reject, revokeGrant,
    //          acceptPairing, rejectPairing, upsertProject, updateSettings, stopService
}
```

## 13. Threats

| Threat | Mitigation |
|---|---|
| Stranger knows my address | Unpaired certificates reach only health/pair; pairing needs a single-use code plus my GUI accept. |
| Impersonating a contact | Mutual TLS with SPKI pinning. |
| LAN sniffing | TLS 1.3. |
| Local AI with shell approves for me | Approval ops only on the signature-checked admin XPC and OS notification actions; Hardened Runtime. |
| Prompt injection in questions | Executor is read-only, scoped, no shell/web; secret scan and source checks gate auto-send. |
| Runaway agent loops | Per-session rate limit, open-request cap, session hard cap. |
| Secrets in replies | Default excludes; secret scan → `held`. |
| Leaked invite | Single-use, 24 h, owner still confirms. |

Accepted v1 risks: SQLite at rest relies on FileVault; GUI automation through Accessibility could click Approve; third-party CLI sandboxes are trusted as configured.

## 14. Phases

| # | Deliverable | Acceptance |
|---|---|---|
| 1 | CollabCore: types, store, state machine, policy | `swift test` covers every transition, grant matching (session, project, idle, cap), `staleDraft`, revoke |
| 2 | Agent + XPC + CLI + lifecycle spike | `collab status` works over XPC; CLI is refused on the admin service; close / stop / launch-at-login behave per §6; actionable notification appears |
| 3 | Peer protocol | Two nodes on one Mac (second one headless with its own data dir and port) pair, ask, auto-reply in a session, revoke, expire, cancel; an offline peer receives the request after coming back |
| 4 | GUI | Inbox, review/edit/send, outbox, contacts + invite QR, projects, settings, menu bar status |
| 5 | Executor + MCP | Claude Code calls `ask`/`get_reply` against a second node end to end; a secret in a draft → `held`; a source outside scope → `held` |
| 6 | Docs + hardening | README states offline behavior and limits; uninstall steps; manual test checklist |

## 15. Open items

- Defaults to tune after real use: session idle 1 h, cap 8 h, approval TTL 2 h.
- Bundle ID prefix and signing team (two Apple Development identities exist on this Mac).
- Developer ID + notarization before handing the app to colleagues (paid; owner decides).
- Deferred: public-address mode, attachments, persistent grants, Touch ID, keep-awake option, team invites, non-Mac CLI.
