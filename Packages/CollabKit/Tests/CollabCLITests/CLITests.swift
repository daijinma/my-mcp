@testable import CollabCLI
import CollabCore
import Foundation
import MCP
import Testing

@Suite struct CLITests {
    @Test func commandFlags() throws {
        #expect(try Arguments(["status"]).command == .status)
        #expect(try Arguments(["contacts", "--json"]).command == .contacts)
        #expect(try Arguments(["contacts", "--json"]).json)
        #expect(try Arguments(["ask", "Sam", "demo", "Why?", "--wait", "120", "--session", "one"]).command
            == .ask("Sam", "demo", "Why?", session: "one", wait: 120))
        #expect(try Arguments(["ask", "Sam", "demo", "Why?", "--thread", "t-1", "--title", "Auth topic"]).command
            == .ask("Sam", "demo", "Why?", session: nil, wait: nil, thread: "t-1", title: "Auth topic"))
        #expect(try Arguments(["ask", "Sam", "Free question?"]).command
            == .ask("Sam", "", "Free question?", session: nil, wait: nil))
        #expect(try Arguments(["threads", "--contact", "Sam", "--json"]).command == .threads(contact: "Sam"))
        #expect(try Arguments(["thread", "t-1"]).command == .thread("t-1"))
        #expect(try Arguments(["get", "r1"]).command == .get("r1", wait: nil))
        #expect(try Arguments(["get", "r1", "--wait", "0"]).command == .get("r1", wait: 0))
        #expect(try Arguments(["cancel", "r1"]).command == .cancel("r1"))
        #expect(try Arguments(["incoming", "--json"]).command == .incoming)
        #expect(try Arguments(["outgoing", "--json"]).command == .outgoing(contact: nil))
        #expect(try Arguments(["outgoing", "--contact", "Sam", "--json"]).command == .outgoing(contact: "Sam"))
        #expect(try Arguments(["reply", "r1", "--answer", "yes", "--source", "a:1", "--source", "b:2-3"]).command
            == .reply("r1", answer: .literal("yes"), sources: ["a:1", "b:2-3"]))
        #expect(try Arguments(["reply", "r1", "--answer", "-"]).command == .reply("r1", answer: .stdin, sources: []))
        #expect(try Arguments(["reply", "r1", "--answer-file", "answer.md"]).command
            == .reply("r1", answer: .file("answer.md"), sources: []))
        let mcp = try Arguments(["mcp", "--data-dir", "/test/cli"], environment: ["COLLAB_DATA_DIR": "/test/env"])
        #expect(mcp.command == .mcp)
        #expect(mcp.dataDirectory.path == "/test/cli")
        #expect(try Arguments(["status"], environment: ["COLLAB_DATA_DIR": "/test/env"]).dataDirectory.path == "/test/env")
        #expect(try Arguments(["status"], environment: [:]).dataDirectory.path.hasSuffix("/Library/Application Support/CollabInbox"))
    }

    @Test(arguments: [
        [], ["list"], ["status", "--wait", "1"], ["get", "r1", "--wait", "121"],
        ["get", "r1", "--wait", "-1"], ["ask", "Sam"], ["mcp", "--json"],
        ["reply", "r1"], ["reply", "r1", "--answer", "--source", "a:1"],
        ["reply", "r1", "--answer", "yes", "--answer-file", "a.md"], ["status", "--data-dir"]
    ])
    func rejectsInvalidFlags(_ args: [String]) {
        #expect(throws: CLIError.self) { try Arguments(args) }
    }

    @Test func routesAndBodies() async throws {
        let client = stub { request in
            switch request.url?.relativePath {
            case "/status":
                #expect(request.httpMethod == "GET")
                return #"{"name":"Tester","online":true,"address":"fixture","fingerprint":"sample","pending_approvals":2}"#
            case "/contacts":
                #expect(request.httpMethod == "GET")
                return #"[{"id":"c1","name":"Sam","last_seen_at":"2026-01-01T00:00:00Z","projects":[{"name":"demo","description":"Demo"}]}]"#
            case "/ask":
                #expect(request.httpMethod == "POST")
                let body = try #require(request.httpBody)
                #expect(String(decoding: body, as: UTF8.self) == #"{"contact":"Sam","project":"demo","question":"Why?","session_id":"cli-test"}"#)
                return Self.requestJSON
            case "/requests/r1":
                #expect(request.httpMethod == "GET")
                #expect(request.url?.query == "wait=120")
                return Self.requestJSON
            case "/requests/r1/cancel":
                #expect(request.httpMethod == "POST")
                #expect(request.httpBody == nil)
                return Self.requestJSON
            case "/incoming":
                #expect(request.httpMethod == "GET")
                return #"[{"id":"r1","from":"Sam","project":"demo","project_path":"/test/demo","question":"Why?"}]"#
            case "/incoming/r1/reply":
                #expect(request.httpMethod == "POST")
                let body = try #require(request.httpBody)
                #expect(String(decoding: body, as: UTF8.self) == #"{"answer":"yes","sources":["a.swift:1-2"]}"#)
                return Self.requestJSON
            default:
                Issue.record("Unexpected route")
                return "{}"
            }
        }

        #expect(try await client.status().value.pendingApprovals == 2)
        let contacts = try await client.contacts().value
        #expect(contacts.first?.projects.first?.name == "demo")
        #expect(contacts.first?.lastSeenAt != nil)
        let asked = try await client.ask(.init(contact: "Sam", project: "demo", question: "Why?", sessionId: "cli-test"))
        #expect(asked.value.id == "r1")
        #expect(String(decoding: asked.raw, as: UTF8.self) == Self.requestJSON)
        #expect(try await client.get("r1", wait: 120).value.answer == "yes")
        #expect(try await client.cancel("r1").value.status == .sent)
        #expect(try await client.incoming().value.first?.projectPath == "/test/demo")
        #expect(try await client.reply("r1", .init(answer: "yes", sources: ["a.swift:1-2"])).value.status == .sent)
    }

    @Test func askWaitPrintsFinalResponse() async throws {
        let initial = Self.requestJSON.replacingOccurrences(of: "\"sent\"", with: "\"queued\"")
        let client = stub { request in
            if request.url?.relativePath == "/ask" {
                let body = try LocalAPI.decoder.decode(LocalAPI.AskBody.self, from: #require(request.httpBody))
                #expect(body.sessionId.hasPrefix("cli-"))
                #expect(UUID(uuidString: String(body.sessionId.dropFirst(4))) != nil)
                return initial
            }
            #expect(request.url?.relativePath == "/requests/r1")
            #expect(request.url?.query == "wait=9")
            return Self.requestJSON
        }
        let args = try Arguments(["ask", "Sam", "demo", "Why?", "--wait", "9", "--json"])
        let output = try await CollabCLI.execute(args, client: client)
        #expect(output == Data(Self.requestJSON.utf8))
    }

    @Test func readsLocalConfigurationAndAnswerFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let answer = "First line\nSecond line\n"
        let file = directory.appendingPathComponent("answer.md")
        try Data(answer.utf8).write(to: file)
        try LocalAPI.encoder.encode(Self.config).write(to: directory.appendingPathComponent(LocalAPI.configFile))
        let client = try LocalClient(dataDirectory: directory) { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
            #expect(request.url?.port == Self.config.port)
            let body = try LocalAPI.decoder.decode(LocalAPI.ReplyBody.self, from: #require(request.httpBody))
            #expect(body.answer == answer)
            #expect(body.sources == ["a.swift:1-2"])
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(Self.requestJSON.utf8), response)
        }
        let args = try Arguments(["reply", "r1", "--answer-file", file.path, "--source", "a.swift:1-2"])
        let output = try await CollabCLI.execute(args, client: client)
        #expect(String(decoding: output, as: UTF8.self).contains("r1 — sent"))
    }

    @Test(arguments: [400, 503])
    func mapsAPIError(_ code: Int) async {
        let client = stub(status: code) { _ in #"{"error":"Fixture error"}"# }
        await #expect(throws: CLIError.api("Fixture error")) { try await client.status() }
    }

    @Test func mapsNotRunning() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: CLIError.notRunning) { try LocalClient(dataDirectory: directory) }
        let client = LocalClient(config: Self.config) { _ in throw URLError(.cannotConnectToHost) }
        await #expect(throws: CLIError.notRunning) { try await client.status() }

        let mcp = CollabMCP(sessionID: "mcp-test") { try LocalClient(dataDirectory: directory) }
        let result = await mcp.call(.init(name: "list_contacts"))
        #expect(result.isError == true)
        #expect(result.content == [.text(text: "MyMCP is not running on this Mac.", annotations: nil, _meta: nil)])
    }

    @Test func toolSchemas() {
        let required: [String: [Value]] = [
            "list_contacts": [], "list_threads": [], "get_thread": ["thread_id"],
            "ask": ["contact", "question"], "get_reply": ["request_id"],
            "cancel": ["request_id"], "list_outgoing": [], "list_incoming": [], "reply": ["request_id", "answer", "sources"]
        ]
        #expect(CollabMCP.tools.count == required.count)
        for tool in CollabMCP.tools {
            #expect(tool.inputSchema.objectValue?["required"]?.arrayValue == required[tool.name])
        }
    }

    @Test func toolHandlers() async throws {
        let client = stub { request in
            switch request.url?.relativePath {
            case "/contacts", "/incoming", "/threads":
                if request.url?.relativePath == "/threads",
                   let query = request.url?.query, query.contains("include_archived=1") {
                    #expect(query.contains("contact=Sam"))
                }
                return "[]"
            case "/threads/t-1":
                return Self.threadDetailJSON
            case "/outgoing":
                #expect(request.url?.query == "contact=Sam")
                return "[\(Self.requestJSON)]"
            case "/ask":
                let body = try LocalAPI.decoder.decode(LocalAPI.AskBody.self, from: #require(request.httpBody))
                #expect(body.sessionId == "mcp-test")
                #expect(body.contact == "Sam")
                #expect(body.question == "Why?")
                #expect(body.threadId != nil && !body.threadId!.isEmpty)
                return Self.requestJSON
            case "/requests/r1":
                #expect(request.url?.query == "wait=30")
                return Self.requestJSON
            case "/requests/r1/cancel":
                return Self.requestJSON
            case "/incoming/r1/reply":
                let body = try LocalAPI.decoder.decode(LocalAPI.ReplyBody.self, from: #require(request.httpBody))
                #expect(body.answer == "yes")
                #expect(body.sources == ["a.swift:1-2"])
                return Self.requestJSON.replacingOccurrences(of: "\"sent\"", with: "\"held\"")
            default:
                Issue.record("Unexpected tool route")
                return "{}"
            }
        }
        let mcp = CollabMCP(sessionID: "mcp-test") { client }
        let cases: [(String, [String: Value], Value)] = [
            ("list_contacts", [:], []),
            ("list_threads", ["contact": "Sam", "include_archived": true, "limit": 5], []),
            ("get_thread", ["thread_id": "t-1"], try JSONDecoder().decode(Value.self, from: Data(Self.threadDetailJSON.utf8))),
            ("ask", ["contact": "Sam", "project": "demo", "question": "Why?", "thread_id": "t-1"],
             ["request_id": "r1", "status": "sent", "thread_id": "t-1"]),
            ("ask", ["contact": "Sam", "question": "Why?", "thread_id": "t-1"],
             ["request_id": "r1", "status": "sent", "thread_id": "t-1"]),
            ("get_reply", ["request_id": "r1"],
             ["status": "sent", "thread_id": "t-1", "answer": "yes", "sources": ["a.swift:1-2"]]),
            ("cancel", ["request_id": "r1"], ["status": "sent"]),
            ("list_outgoing", ["contact": "Sam", "limit": 5], [[
                "id": "r1", "status": "sent", "contact": "Sam", "project": "demo",
                "question": "Why?", "answer": "yes", "sources": ["a.swift:1-2"], "thread_id": "t-1"
            ]]),
            ("list_incoming", [:], []),
            ("reply", ["request_id": "r1", "answer": "yes", "sources": ["a.swift:1-2"]], ["status": "held"])
        ]
        for (name, arguments, expected) in cases {
            let result = await mcp.call(.init(name: name, arguments: arguments))
            #expect(result.isError == false, "\(name)")
            guard case let .text(output, _, _) = result.content.first else {
                Issue.record("Missing text for \(name)")
                continue
            }
            #expect(try JSONDecoder().decode(Value.self, from: Data(output.utf8)) == expected)
        }
        for params in [
            CallTool.Parameters(name: "approve"),
            .init(name: "ask", arguments: ["contact": 123]),
            .init(name: "get_reply", arguments: ["request_id": "r1", "wait_seconds": 121]),
            .init(name: "reply", arguments: ["request_id": "r1", "answer": "yes", "sources": [1]])
        ] {
            #expect(await mcp.call(params).isError == true)
        }
    }

    @Test func handoffPromptIncludesThreadIDAndMCPHint() {
        let withHint = Prompt.handoffToAI(
            from: "Sam", project: "demo", question: "How?", answer: "Works",
            sources: [.init(path: "a.swift", startLine: 1, endLine: 2)],
            threadID: "t-123", includeMCPHint: true
        )
        #expect(withHint.contains("话题 ID：t-123"))
        #expect(withHint.contains("thread_id=\"t-123\""))
        #expect(withHint.contains("get_reply"))

        let withoutHint = Prompt.handoffToAI(
            from: "Sam", project: "", question: "How?", answer: "Works",
            sources: [], threadID: "t-123", includeMCPHint: false
        )
        #expect(withoutHint.contains("话题 ID：t-123"))
        #expect(!withoutHint.contains("collab MCP"))
    }

    private static let config = LocalAPI.LocalConfig(port: 12345, token: "fixture-token")
    private static let requestJSON = #"{"id":"r1","status":"sent","contact":"Sam","project":"demo","question":"Why?","answer":"yes","sources":["a.swift:1-2"],"thread_id":"t-1"}"#
    private static let threadDetailJSON = #"{"thread":{"id":"t-1","contact":"Sam","contact_id":"c1","title":"Why?","project":"demo","status":"active","has_ai_session":true,"message_count":1,"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"},"messages":[{"id":"r1","direction":"out","project":"demo","question":"Why?","status":"sent","answer":"yes","sources":["a.swift:1-2"],"created_at":"2026-01-01T00:00:00Z"}]}"#

    private func stub(status: Int = 200, response: @escaping @Sendable (URLRequest) throws -> String) -> LocalClient {
        LocalClient(config: Self.config) { request in
            let url = try #require(request.url)
            #expect(url.scheme == "http")
            #expect(url.host == "127.0.0.1")
            #expect(url.port == Self.config.port)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == (request.httpBody == nil ? nil : "application/json"))
            let http = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(try response(request).utf8), http)
        }
    }
}
