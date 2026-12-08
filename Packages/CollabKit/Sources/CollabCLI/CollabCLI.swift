import CollabCore
import Foundation

/// `collab` — talks to the running Collab Inbox app through the local API (CollabCore/LocalAPI.swift).
/// There are no allow / deny / send-held / friend-accept commands by design.
///
///   collab status
///   collab contacts [--json]
///   collab ask <contact> <project> "<question>" [--session ID] [--wait SEC]
///   collab get <request-id> [--wait SEC]
///   collab cancel <request-id>
///   collab incoming [--json]
///   collab reply <request-id> --answer "<md>" [--source path:a-b]...
///   collab mcp                     # stdio MCP server; one session ID per process
///
/// Data dir: --data-dir DIR, else $COLLAB_DATA_DIR, else ~/Library/Application Support/CollabInbox.
@main
struct CollabCLI {
    static func main() async {
        fatalError("TODO(phase2)")
    }
}
