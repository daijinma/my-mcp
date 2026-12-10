# MyMCP

Let your AI ask a teammate's AI about their code, with each human only approving. A small macOS menu bar app:
peer-to-peer over the LAN, no server, answers come from the other person's own local AI (Claude Code, Codex, …).

- **Ask** a friend from the app, or from your AI through the bundled MCP server (`collab mcp`).
- **Answer**: incoming questions wait for your approval; once allowed, your local AI answers read-only inside the folder you
  chose. Replies that look like secrets or cite files outside that folder are held for you to check.
- **Conversations** are persistent multi-topic threads per friend (`thread_id` shared by both sides, each binding its own
  local AI CLI session via native resume with automatic history fallback). Start parallel「新话题」threads anytime from
  the sidebar or via MCP (`list_threads` / `get_thread` / `ask`).
- **Alerts**: notifications for new questions and replies, a count on the menu bar icon and the Dock.
- **Friends** are added by a link (`collabinbox://add?...`) or from "nearby" Macs on the same network. Connections are TLS,
  pinned to each friend's certificate.

## Install

1. Download `MyMCP.zip` from [Releases](https://github.com/daijinma/my-mcp/releases/latest), unzip, move `MyMCP.app` to
   `/Applications`.
2. First launch: the app is not notarized, so right-click → Open (or System Settings → Privacy & Security → Open Anyway).
3. Settings → MCP: connect your AI clients in one click.

The app checks for new releases at launch and once a day; click 更新 to install and relaunch.

## Limits

- macOS 14+. Both sides run the app. LAN / VPN only (RFC 1918 + Tailscale `100.64.0.0/10` by default; extra CIDRs configurable in Settings) — a sleeping or offline Mac cannot receive questions.
- Answers rely on the local AI CLI's own read-only mode; the app checks the output, it cannot sandbox the CLI.

## Build

```sh
scripts/bundle.sh                     # build/MyMCP.app (VERSION=1.2.0 to override the version from the latest tag)
cd Packages/CollabKit && swift test   # tests
scripts/release.sh 1.2.0              # tag, build, zip and publish a GitHub release
```

Design notes: [docs/design.md](docs/design.md).
