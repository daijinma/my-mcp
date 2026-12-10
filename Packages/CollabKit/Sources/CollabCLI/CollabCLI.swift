import CollabCore
import Foundation

/// `collab` — talks to the running MyMCP app through the local API (CollabCore/LocalAPI.swift).
/// There are no allow / deny / send-held / friend-accept commands by design.
///
///   collab status
///   collab contacts [--json]
///   collab ask <contact> [<project>] "<question>" [--thread ID] [--title TEXT] [--session ID] [--wait SEC]
///   collab get <request-id> [--wait SEC]
///   collab cancel <request-id>
///   collab incoming [--json]
///   collab outgoing [--contact NAME] [--json]
///   collab reply <request-id> --answer "<md>" [--source path:a-b]...
///   collab mcp                     # stdio MCP server; one session ID per process
///
/// Data dir: --data-dir DIR, else $COLLAB_DATA_DIR, else ~/Library/Application Support/CollabInbox.
@main
struct CollabCLI {
    static func main() async {
        do {
            let args = try Arguments(Array(CommandLine.arguments.dropFirst()))
            if args.command == .mcp {
                try await CollabMCP { try LocalClient(dataDirectory: args.dataDirectory) }.run()
                return
            }
            let client = try LocalClient(dataDirectory: args.dataDirectory)
            var output = try await execute(args, client: client)
            if output.last != UInt8(ascii: "\n") { output.append(UInt8(ascii: "\n")) }
            try FileHandle.standardOutput.write(contentsOf: output)
        } catch CLIError.notRunning {
            writeError(CLIError.notRunning.localizedDescription)
            exit(2)
        } catch CLIError.usage(let message) {
            writeError("\(message)\n\(Arguments.usage)")
            exit(2)
        } catch {
            writeError(error.localizedDescription)
            exit(1)
        }
    }

    static func execute(_ args: Arguments, client: LocalClient) async throws -> Data {
        switch args.command {
        case .status:
            return try await output(client.status(), args) { status in
                """
                \(status.name) (\(status.online ? "online" : "offline"))
                Address: \(status.address)
                Fingerprint: \(status.fingerprint)
                Pending approvals: \(status.pendingApprovals)
                """
            }
        case .contacts:
            return try await output(client.contacts(), args) { contacts in
                if contacts.isEmpty { return "No contacts." }
                return contacts.map { contact in
                    let lastSeen = contact.lastSeenAt?.ISO8601Format() ?? "unknown"
                    let projects = contact.projects.map { "  \($0.name) — \($0.description)" }
                    return (["\(contact.name) (\(contact.id)), last seen \(lastSeen)"] + projects)
                        .joined(separator: "\n")
                }.joined(separator: "\n")
            }
        case let .threads(contact):
            return try await output(client.threads(contact: contact), args) { threads in
                if threads.isEmpty { return "No conversation threads." }
                return threads.map { t in
                    let sessionTag = t.hasAiSession ? " [session active]" : ""
                    let proj = t.project.isEmpty ? "" : " (\(t.project))"
                    return "\(t.id) · \(t.contact)\(proj) — \(t.title)\(sessionTag) (\(t.messageCount) msgs)"
                }.joined(separator: "\n")
            }
        case let .thread(id):
            return try await output(client.thread(id), args) { detail in
                var lines = ["Thread \(detail.thread.id) · \(detail.thread.contact) — \(detail.thread.title)"]
                for msg in detail.messages {
                    let who = msg.direction == .outgoing ? "me" : detail.thread.contact
                    lines.append("\n[\(msg.id)] Q (\(who)): \(msg.question)")
                    if let answer = msg.answer { lines.append("A: \(answer)") }
                    else { lines.append("Status: \(msg.status.rawValue)") }
                }
                return lines.joined(separator: "\n")
            }
        case let .ask(contact, project, question, session, wait, thread, title):
            let created = try await client.ask(.init(
                contact: contact, project: project, question: question,
                sessionId: session ?? "cli-\(UUID().uuidString.lowercased())",
                threadId: thread ?? UUID().uuidString.lowercased(),
                threadTitle: title
            ))
            if let wait {
                return try await output(client.get(created.value.id, wait: wait), args, format: formatRequest)
            }
            return output(created, args, format: formatRequest)
        case let .get(id, wait):
            return try await output(client.get(id, wait: wait), args, format: formatRequest)
        case let .cancel(id):
            return try await output(client.cancel(id), args, format: formatRequest)
        case .incoming:
            return try await output(client.incoming(), args) { items in
                if items.isEmpty { return "No incoming requests awaiting a reply." }
                return items.map { "\($0.id) from \($0.from) — \($0.project) (\($0.projectPath))\n\($0.question)" }
                    .joined(separator: "\n\n")
            }
        case let .outgoing(contact):
            return try await output(client.outgoing(contact: contact), args) { items in
                if items.isEmpty { return "No outgoing requests." }
                return items.map { item in
                    var block = ["\(item.id) to \(item.contact)\(item.project.isEmpty ? "" : " (\(item.project))") — \(item.status.rawValue)", "Q: \(item.question)"]
                    if let answer = item.answer { block.append("A: \(answer)") }
                    if let sources = item.sources, !sources.isEmpty {
                        block.append("Sources: " + sources.joined(separator: ", "))
                    }
                    return block.joined(separator: "\n")
                }.joined(separator: "\n\n")
            }
        case let .reply(id, answer, sources):
            let body = try LocalAPI.ReplyBody(answer: answer.read(), sources: sources)
            return try await output(client.reply(id, body), args, format: formatRequest)
        case .mcp:
            throw CLIError.usage("The MCP server runs over stdio.")
        }
    }

    private static func output<Value>(
        _ response: LocalResponse<Value>, _ args: Arguments, format: (Value) -> String
    ) -> Data {
        args.json ? response.raw : Data(format(response.value).utf8)
    }

    private static func formatRequest(_ request: LocalAPI.RequestInfo) -> String {
        var lines = ["\(request.id) — \(request.status.rawValue)"]
        if let threadId = request.threadId { lines.append("Thread: \(threadId)") }
        if request.status == .held { lines.append("The owner must review the reply in the app.") }
        if let answer = request.answer { lines.append(answer) }
        if let sources = request.sources, !sources.isEmpty {
            lines.append("Sources:")
            lines.append(contentsOf: sources.map { "  \($0)" })
        }
        return lines.joined(separator: "\n")
    }

    private static func writeError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}
