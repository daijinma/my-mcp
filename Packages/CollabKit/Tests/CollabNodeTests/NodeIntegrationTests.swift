import CollabCore
import Foundation
import Testing
@testable import CollabNode

private func until(_ predicate: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(4)
    while try await !predicate() {
        guard ContinuousClock.now < end else { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(30))
    }
}

private struct Pair {
    let dir: URL
    let a: NodeHost
    let b: NodeHost
    init() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.dir = dir
        func node(_ name: String) throws -> NodeHost {
            var c = NodeConfig(dataDir: dir.appendingPathComponent(name), name: name)
            c.bindHost = "127.0.0.1"
            c.advertisedHost = c.bindHost
            c.peerPort = 0
            c.pollInterval = 0.2
            c.advertise = false
            c.autoReplyShell = ["/bin/sh", "-c"]
            return try NodeHost(config: c, secrets: MemorySecretStore())
        }
        a = try node("Alice")
        b = try node("Bob")
    }
    func connect() async throws -> (String, String) {
        for host in [a, b] {
            try await host.core.upsertProject(.init(id: "p", name: "main", description: "Test", path: dir.path))
            try await host.start()
        }
        let link = await a.myLink
        #expect(FriendLink(url: link.url) == link)
        let alice = try await b.addFriend(link)
        let bob = try #require(try await a.core.contacts().first)
        #expect(bob.status == .pending)
        try await a.acceptFriend(bob.id)
        try await until {
            let left = try await a.core.contacts().first
            let right = try await b.core.contacts().first
            return right?.status == .active && right?.directory.first?.name == "main" && left?.directory.first?.name == "main"
        }
        return (alice.id, bob.id)
    }
    func run(_ body: (String, String) async throws -> Void) async throws {
        do {
            let (alice, bob) = try await connect()
            try await body(alice, bob)
        } catch {
            await close()
            throw error
        }
        await close()
    }
    func close() async {
        await b.stop()
        await a.stop()
        try? FileManager.default.removeItem(at: dir)
    }
}

private func local<T: Decodable>(_ host: NodeHost, _ path: String, _ type: T.Type, body: Data? = nil) async throws -> T {
    let cfg = try LocalAPI.decoder.decode(LocalAPI.LocalConfig.self, from: Data(contentsOf: host.config.dataDir.appendingPathComponent("local.json")))
    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(cfg.port)\(path)")!)
    req.timeoutInterval = 5
    req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
    if let body { req.httpMethod = "POST"; req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    let (data, response) = try await URLSession.shared.data(for: req)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return try LocalAPI.decoder.decode(type, from: data)
}

@Test func localAPISessionAndHeldReply() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        #expect(try await local(pair.b, "/status", LocalAPI.Status.self).online)
        #expect(try await local(pair.b, "/contacts", [LocalAPI.ContactInfo].self).first?.id == alice)
        let body = try LocalAPI.encoder.encode(LocalAPI.AskBody(contact: "aLiCe", project: "main", question: "How?", sessionId: "s"))
        let first = try await local(pair.b, "/ask", LocalAPI.RequestInfo.self, body: body)
        let remote = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: remote.id, .allowSession, channel: .gui)
        #expect(try await local(pair.a, "/incoming", [LocalAPI.IncomingItem].self).first?.id == remote.id)
        async let waited = local(pair.b, "/requests/\(first.id)?wait=4", LocalAPI.RequestInfo.self)
        let reply = try LocalAPI.encoder.encode(LocalAPI.ReplyBody(answer: "Clean", sources: ["main.swift:1-3"]))
        #expect(try await local(pair.a, "/incoming/\(remote.id)/reply", LocalAPI.RequestInfo.self, body: reply).status == .sent)
        let delivered = try await waited
        #expect(delivered.status == .sent && delivered.answer == "Clean" && delivered.sources == ["main.swift:1-3"])
        let next = try await pair.b.ask(contactID: alice, sessionID: "s", project: "main", question: "Again?")
        let allowed = try #require(try await pair.a.core.allowedIncoming().first)
        #expect(try await pair.a.core.answer(requestID: allowed.id, body: "-----BEGIN PRIVATE KEY-----", sources: [], author: .executor).status == .held)
        try await until { try await pair.b.core.request(next.id).status == .held }
        _ = try await pair.a.core.revokeGrant(try #require(allowed.grantID))
        try await until { try await pair.b.core.request(next.id).status == .revoked }
    }
}

@Test func offlineRetryAndCancel() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let port = await pair.a.boundPeerPort
        await pair.a.stop()
        let queued = try await pair.b.ask(contactID: alice, sessionID: "offline", project: "main", question: "Later?")
        #expect(queued.status == .queued)
        try await pair.a.start()
        #expect(await pair.a.boundPeerPort == port)
        try await until { try await pair.b.core.request(queued.id).status == .awaitingApproval }
        let remote = try #require(try await pair.b.core.request(queued.id).remoteID)
        #expect(try await pair.b.cancelOutgoing(queued.id).status == .cancelled)
        #expect(try await pair.a.core.request(remote).status == .cancelled)
    }
}

@Test func peerAndLocalAuthentication() async throws {
    let pair = try Pair()
    defer { try? FileManager.default.removeItem(at: pair.dir) }
    try await pair.a.start()
    do {
        let link = await pair.a.myLink
        for token in [nil, "invalid"] as [String?] {
            let response = try await PeerClient.exchange(address: link.address, fingerprint: link.fingerprint, path: "/v1/directory", token: token)
            #expect(response.1 == 401)
        }
        await #expect(throws: (any Error).self) {
            try await PeerClient.exchange(address: link.address, fingerprint: String(repeating: "0", count: 64), path: "/v1/health")
        }
        let file = pair.a.config.dataDir.appendingPathComponent("local.json")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let config = try LocalAPI.decoder.decode(LocalAPI.LocalConfig.self, from: Data(contentsOf: file))
        let (_, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(config.port)/status")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 401)
    } catch {
        await pair.a.stop()
        throw error
    }
    await pair.a.stop()
}

private final class FaultStore: SecretStore, @unchecked Sendable {
    let backing = MemorySecretStore()
    private let lock = NSLock()
    private var reject = true
    func get(_ key: String) throws -> Data? { try backing.get(key) }
    func set(_ key: String, _ value: Data) throws {
        let fail = lock.withLock {
            guard reject, key.hasPrefix("deliver-token.") else { return false }
            reject = false
            return true
        }
        if fail { throw CocoaError(.fileWriteUnknown) }
        try backing.set(key, value)
    }
    func delete(_ key: String) throws { try backing.delete(key) }
}

@Test func failedTokenWriteKeepsAcceptanceRetryable() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = FaultStore()
    let host = try NodeHost(config: .init(dataDir: dir, name: "Test"), secrets: store)
    let peer = try await host.core.receiveFriendRequest(name: "Peer", address: "localhost:1", fingerprint: "peer")
    await #expect(throws: (any Error).self) { try await host.acceptFriend(peer.id) }
    #expect(try await host.core.contacts().first?.status == .pending)
    try await host.acceptFriend(peer.id)
    let token = try #require(try store.get("deliver-token." + peer.id))
    #expect(try await host.core.authenticate(token: String(decoding: token, as: UTF8.self))?.id == peer.id)
}

private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func mark() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

@Test func directOwnerMutationNotifiesOnChange() async throws {
    let pair = try Pair()
    defer { try? FileManager.default.removeItem(at: pair.dir) }
    let flag = ChangeFlag()
    await pair.a.setOnChange { flag.mark() }
    try await pair.a.core.upsertProject(.init(id: "test", name: "main", description: "", path: pair.dir.path))
    try await until { flag.isSet }
}

@Test func peerLimitsAndSingleUseDelivery() async throws {
    let pair = try Pair()
    defer { try? FileManager.default.removeItem(at: pair.dir) }
    try await pair.a.start()
    do {
        let addr = await pair.a.address
        let pin = pair.a.fingerprint
        let path = "/v1/friend-requests"
        let offer = try LocalAPI.encoder.encode(FriendOffer(name: "Bob", address: "localhost:1234", fingerprint: pair.b.fingerprint, token: "test-token"))
        let large = try await PeerClient.exchange(address: addr, fingerprint: pin, path: path, method: "POST", body: Data(repeating: 65, count: 262_145))
        #expect(large.1 == 413)
        let (data, status) = try await PeerClient.exchange(address: addr, fingerprint: pin, path: path, method: "POST", body: offer)
        #expect(status == 200)
        let ticket = try LocalAPI.decoder.decode(Ticket.self, from: data)
        let peer = try #require(try await pair.a.core.contacts().first)
        try await pair.a.acceptFriend(peer.id)
        for expected in [true, false] {
            let (data, status) = try await PeerClient.exchange(address: addr, fingerprint: pin, path: path + "/" + ticket.id)
            #expect(status == 200)
            let response = try LocalAPI.decoder.decode(FriendStatus.self, from: data)
            #expect(response.status == "accepted" && (response.token != nil) == expected)
        }
        for _ in 1..<10 {
            let (_, status) = try await PeerClient.exchange(address: addr, fingerprint: pin, path: path, method: "POST", body: offer)
            #expect(status == 200)
        }
        let (_, limited) = try await PeerClient.exchange(address: addr, fingerprint: pin, path: path, method: "POST", body: offer)
        #expect(limited == 429)
    } catch {
        await pair.a.stop()
        throw error
    }
    await pair.a.stop()
}

@Test func customAllowlistReplacesDefaultsAndIdentityPersists() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let secrets = MemorySecretStore()
    var config = NodeConfig(dataDir: dir, name: "Test")
    config.advertisedHost = "127.0.0.1"
    config.bindHost = "127.0.0.1"
    config.allowedRanges = ["192.0.2.0/24"]
    config.advertise = false
    config.peerPort = 0
    let host = try NodeHost(config: config, secrets: secrets)
    try await host.start()
    do {
        let (_, status) = try await PeerClient.exchange(address: host.address, fingerprint: host.fingerprint, path: "/v1/health")
        #expect(status == 403)
    } catch {
        await host.stop()
        throw error
    }
    await host.stop()
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("local.json").path))
    let reopened = try NodeHost(config: config, secrets: secrets)
    #expect(host.fingerprint == reopened.fingerprint)
}

@Test func friendAddressFollowsReportedAddress() async throws {
    let pair = try Pair()
    try await pair.run { alice, bob in
        let real = try #require(try await pair.a.core.contacts().first).address
        try await pair.a.core.updatePeer(bob, address: "127.0.0.1:1", directory: nil, seenAt: nil)   // Bob's IP "changed"
        _ = try await pair.b.ask(contactID: alice, sessionID: "s", project: "main", question: "where?")
        try await until { try await pair.a.core.contacts().first?.address == real }
    }
}

@Test func askChecksSharedProjectsAndRefreshesDirectoryOnMiss() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        await #expect(throws: CollabError.outOfScope) {
            _ = try await pair.b.ask(contactID: alice, sessionID: "s", project: "nope", question: "q")
        }
        #expect(try await pair.b.core.requests(direction: .outgoing, status: nil).isEmpty)
        // Alice shares a new project after Bob last refreshed her directory: the ask still goes through.
        try await pair.a.core.upsertProject(.init(id: "p2", name: "later", description: "", path: pair.dir.path))
        let r = try await pair.b.ask(contactID: alice, sessionID: "s", project: "later", question: "q")
        #expect(r.status != .failed)
    }
}

@Test func autoReplyAnswersAllowedRequests() async throws {
    let pair = try Pair()
    try await pair.run { alice, bob in
        // A fake AI CLI: ignores stdin noise, prints shell noise, then the tagged answer.
        let fake = #"cat >/dev/null; echo "login banner"; printf '<answer>\nAuth uses JWT.\n</answer>\n<sources>\nREADME.md:1-2\n</sources>\n'"#
        await pair.a.setAutoReply(command: fake)
        let out = try await pair.b.ask(contactID: alice, sessionID: "s", project: "main", question: "How does auth work?")
        let incoming = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: incoming.id, .allowOnce, channel: .gui)
        await pair.a.scheduleAutoReplies()
        try await until { try await pair.b.core.request(out.id).status == .sent }
        let reply = try #require(try await pair.b.core.outgoingReply(out.id))
        #expect(reply.body == "Auth uses JWT.")
        #expect(reply.sources == [SourceRef(path: "README.md", startLine: 1, endLine: 2)])
        _ = bob

        // A failing command leaves the request answerable by hand and records the error.
        await pair.a.setAutoReply(command: "cat >/dev/null; echo boom >&2; exit 3")
        let second = try await pair.b.ask(contactID: alice, sessionID: "s2", project: "main", question: "Again?")
        let pending = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: pending.id, .allowOnce, channel: .gui)
        await pair.a.scheduleAutoReplies()
        try await until { await pair.a.autoReply.errors[pending.id] != nil }
        #expect(await pair.a.autoReply.errors[pending.id]?.contains("boom") == true)
        #expect(try await pair.a.core.request(pending.id).status == .processing)
        _ = second
    }
}

@Test func quickSendWithoutSharedProjectsAndSettingsDefaults() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        // Alice unshares all projects — Bob should STILL be able to ask with project == "".
        let existing = try #require(try await pair.a.core.projects().first)
        var unshared = existing
        unshared.exposed = false
        try await pair.a.core.upsertProject(unshared)

        let customDir = pair.dir.appendingPathComponent("chosen-folder")
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)

        // Inject a detected local AI tool that echoes the basename of its current working directory.
        let echoTool = LocalAITool(
            id: "fake-cli",
            title: "Fake CLI",
            binaryPath: "/bin/sh",
            command: #"cat >/dev/null; printf '<answer>\nDIR=%s\n</answer>\n<sources>\n</sources>\n' "$(basename "$(pwd)")""#
        )
        await pair.a.setDetectedTools([echoTool])

        // 1. Bob sends a message without any shared project; Alice receives it awaiting approval.
        let out1 = try await pair.b.ask(contactID: alice, sessionID: "gui", project: "", question: "Where am I?")
        #expect(out1.status == .awaitingApproval || out1.status == .queued)
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let in1 = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)

        // 2. Alice approves with 今天允许 + chosen folder + fake-cli tool.
        let decided1 = try await pair.a.core.decide(requestID: in1.id, .allowToday, channel: .gui,
                                                    folderPath: customDir.path, aiTool: "fake-cli")
        #expect(decided1.status == .processing)
        await pair.a.scheduleAutoReplies()
        try await until {
            let st = try await pair.a.core.request(in1.id).status
            return st != .processing
        }
        #expect(await pair.a.autoReply.errors == [:])
        #expect(try await pair.a.core.request(in1.id).status == .sent)
        try await until { try await pair.b.core.request(out1.id).status == .sent }
        let reply1 = try #require(try await pair.b.core.outgoingReply(out1.id))
        #expect(reply1.body.contains("chosen-folder"))

        // 3. Bob sends a follow-up — matches Alice's .today grant and auto-replies with zero clicks!
        let out2 = try await pair.b.ask(contactID: alice, sessionID: "gui-2", project: "", question: "Still there?")
        try await until { try await pair.b.core.request(out2.id).status == .sent }

        // 4. Revoke the per-friend grant, then enable Settings default = 全AI自动 + folder + tool.
        let grantID = try #require(try await pair.a.core.activeGrants().first?.id)
        _ = try await pair.a.core.revokeGrant(grantID)
        await pair.a.setReplyDefaults(ReplyDefaults(toolID: "fake-cli", folderPath: customDir.path, permission: .autoAI))

        let out3 = try await pair.b.ask(contactID: alice, sessionID: "gui-3", project: "", question: "Auto default?")
        try await until { try await pair.b.core.request(out3.id).status == .sent }

        // 5. Switch Settings default back to 每次询问 -> next message waits for approval.
        await pair.a.setReplyDefaults(ReplyDefaults(toolID: "fake-cli", folderPath: customDir.path, permission: .askEvery))
        _ = try await pair.b.ask(contactID: alice, sessionID: "gui-4", project: "", question: "Ask me?")
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }

        // 6. Bob's local API `/outgoing` returns all outgoing Q&As with received replies for MCP handoff.
        let outgoing = try await local(pair.b, "/outgoing", [LocalAPI.RequestInfo].self)
        #expect(outgoing.count >= 4)
        #expect(outgoing.contains { $0.id == out1.id && $0.status == .sent && ($0.answer?.contains("chosen-folder") ?? false) })
    }
}

@Test func mcpInstallerSafelyMergesJSONAndTOML() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }

    // Create fake collab binary
    let fakeBin = home.appendingPathComponent("collab-bin")
    try Data("#!/bin/sh\n".utf8).write(to: fakeBin)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

    // Pre-populate Claude JSON (with existing server), Antigravity JSON, and Codex TOML (with other sections).
    try Data(#"{"numStartups":5,"mcpServers":{"other":{"command":"foo"}}}"#.utf8)
        .write(to: home.appendingPathComponent(".claude.json"))
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini/config"), withIntermediateDirectories: true)
    try Data(#"{"mcpServers":{"memory":{"command":"mem"}}}"#.utf8)
        .write(to: home.appendingPathComponent(".gemini/config/mcp_config.json"))
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    try Data("model = \"gpt\"\n\n[mcp_servers.memory]\ncommand = \"mem\"\n".utf8)
        .write(to: home.appendingPathComponent(".codex/config.toml"))

    let before = MCPInstaller.status(home: home)
    #expect(before.first(where: { $0.id == "claude" })?.detected == true)
    #expect(before.first(where: { $0.id == "claude" })?.installed == false)
    #expect(before.first(where: { $0.id == "codex" })?.detected == true)
    #expect(before.first(where: { $0.id == "agy" })?.detected == true)
    #expect(before.first(where: { $0.id == "gemini" })?.detected == false)

    let after = MCPInstaller.installAllDetected(binaryPath: fakeBin.path, home: home)
    #expect(after.first(where: { $0.id == "claude" })?.installed == true)
    #expect(after.first(where: { $0.id == "agy" })?.installed == true)
    #expect(after.first(where: { $0.id == "codex" })?.installed == true)
    #expect(after.first(where: { $0.id == "gemini" })?.installed == false)

    // Existing keys/sections are preserved untouched.
    let claudeJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: home.appendingPathComponent(".claude.json"))) as! [String: Any]
    #expect(claudeJSON["numStartups"] as? Int == 5)
    let claudeServers = claudeJSON["mcpServers"] as! [String: Any]
    #expect(claudeServers["other"] != nil && claudeServers["collab"] != nil)

    let codexTOML = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
    #expect(codexTOML.contains("[mcp_servers.memory]") && codexTOML.contains("[mcp_servers.collab]"))

    // Uninstall removes only collab.
    let removed = try MCPInstaller.uninstall(clientID: "codex", home: home)
    #expect(removed.first(where: { $0.id == "codex" })?.installed == false)
    let codexAfter = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
    #expect(codexAfter.contains("[mcp_servers.memory]") && !codexAfter.contains("[mcp_servers.collab]"))

    // Symlink creation works safely.
    let link = MCPInstaller.ensureCLISymlink(targetBinary: fakeBin.path, home: home)
    #expect(link == home.appendingPathComponent(".local/bin/collab").path)

    // OpenCode, Cursor, and Claude multi-account variant (.claude2) support.
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
    try Data(#"{"model":"anthropic/claude","mcp":{"memory":{"type":"local","command":["mem"],"enabled":true}}}"#.utf8)
        .write(to: home.appendingPathComponent(".config/opencode/opencode.json"))
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
    try Data(#"{"mcpServers":{"existing":{"command":"foo"}}}"#.utf8)
        .write(to: home.appendingPathComponent(".cursor/mcp.json"))
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude2"), withIntermediateDirectories: true)
    try Data(#"{"mcpServers":{}}"#.utf8)
        .write(to: home.appendingPathComponent(".claude2/.claude.json"))

    let extraStatus = MCPInstaller.installAllDetected(binaryPath: fakeBin.path, home: home)
    #expect(extraStatus.first(where: { $0.id == "opencode" })?.installed == true)
    #expect(extraStatus.first(where: { $0.id == "cursor" })?.installed == true)
    #expect(extraStatus.first(where: { $0.id == "claude2" })?.installed == true)

    let ocJSON = try JSONSerialization.jsonObject(
        with: Data(contentsOf: home.appendingPathComponent(".config/opencode/opencode.json"))
    ) as! [String: Any]
    #expect(ocJSON["model"] as? String == "anthropic/claude")
    let ocMCP = ocJSON["mcp"] as! [String: Any]
    #expect(ocMCP["memory"] != nil)
    let ocCollab = ocMCP["collab"] as! [String: Any]
    #expect(ocCollab["type"] as? String == "local")
    #expect(ocCollab["command"] as? [String] == [fakeBin.path, "mcp"])
    #expect(ocCollab["enabled"] as? Bool == true)

    let removedOC = try MCPInstaller.uninstall(clientID: "opencode", home: home)
    #expect(removedOC.first(where: { $0.id == "opencode" })?.installed == false)
    let ocAfter = try JSONSerialization.jsonObject(
        with: Data(contentsOf: home.appendingPathComponent(".config/opencode/opencode.json"))
    ) as! [String: Any]
    #expect((ocAfter["mcp"] as? [String: Any])?["memory"] != nil)
    #expect((ocAfter["mcp"] as? [String: Any])?["collab"] == nil)
}

@Test func reassignAndRetryRecoverFailedProcessingRequest() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let broken = LocalAITool(id: "broken-cli", title: "Broken", binaryPath: "/bin/sh",
                                 command: "cat >/dev/null; echo 'Not logged in'; exit 1")
        let working = LocalAITool(id: "good-cli", title: "Good", binaryPath: "/bin/sh",
                                  command: #"cat >/dev/null; printf '<answer>\nRecovered!\n</answer>\n<sources>\n</sources>\n'"#)
        await pair.a.setDetectedTools([broken, working])

        let out = try await pair.b.ask(contactID: alice, sessionID: "s1", project: "main", question: "Test recovery")
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let incoming = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: incoming.id, .allowAlways, channel: .gui,
                                         folderPath: pair.dir.path, aiTool: "broken-cli")
        await pair.a.scheduleAutoReplies()
        try await until { await pair.a.autoReply.errors[incoming.id] != nil }
        #expect(await pair.a.autoReply.errors[incoming.id]?.contains("Not logged in") == true)

        // Owner switches the failing request to good-cli and retries -> recovers and updates the grant too!
        try await pair.a.retryAutoReply(incoming.id, folderPath: pair.dir.path, aiTool: "good-cli")
        try await until { try await pair.b.core.request(out.id).status == .sent }
        #expect(try await pair.b.core.outgoingReply(out.id)?.body == "Recovered!")
        #expect(try await pair.a.core.activeGrants().first?.aiTool == "good-cli")
    }
}

/// Bob starts a new topic with Alice: his next ask carries it over the peer API, so Alice's AI starts fresh too.
@Test func newTopicTravelsToThePeer() async throws {
    let pair = try Pair()
    try await pair.run { alice, bob in
        let first = try await pair.b.ask(contactID: alice, sessionID: "s", project: "main", question: "Old?")
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let old = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: old.id, .allowAlways, channel: .gui)
        _ = try await pair.a.core.answer(requestID: old.id, body: "Old answer.", sources: [], author: .executor)
        try await until { try await pair.b.core.request(first.id).status == .sent }

        try await pair.b.core.startNewTopic(contactID: alice)
        let fresh = try await pair.b.ask(contactID: alice, sessionID: "s", project: "main", question: "New?")
        #expect(fresh.newTopic == true)
        try await until { try await pair.a.core.requests(direction: .incoming, status: nil).count == 2 }
        let received = try #require(try await pair.a.core.requests(direction: .incoming, status: nil).first)
        #expect(received.newTopic == true && received.question == "New?")
        #expect(try await pair.a.core.history(contactID: bob, before: received.id).isEmpty)
    }
}

@Test func cliSessionCommandBuildersAndParsersCoverAllFiveTools() throws {
    // 1. Claude Code (fresh + resume + JSON output + error detection)
    let cFresh = AutoReplySessionCLI.invocation(
        toolID: "claude2", binaryPath: "/usr/local/bin/claude2", fallbackCommand: "fallback",
        resumeSessionID: nil, freshSessionUUID: "11111111-2222-3333-4444-555555555555"
    )
    #expect(!cFresh.isResume)
    #expect(cFresh.outputMode == .claudeJSON)
    #expect(cFresh.preassignedSessionID == "11111111-2222-3333-4444-555555555555")
    #expect(cFresh.command.contains("--session-id '11111111-2222-3333-4444-555555555555'"))
    #expect(cFresh.command.contains("--output-format json"))
    #expect(cFresh.command.contains("--permission-mode dontAsk"))
    let claudeJSON = #"{"type":"result","subtype":"success","is_error":false,"session_id":"c-sid-1","result":"<answer>\nClaude ok\n</answer>\n<sources>\n</sources>"}"#
    let parsedClaude = try AutoReplySessionCLI.parseOutput(claudeJSON, mode: .claudeJSON, fallbackSessionID: nil)
    #expect(parsedClaude.sessionID == "c-sid-1")
    #expect(Prompt.parseAutoAnswer(parsedClaude.text).body == "Claude ok")
    #expect(throws: (any Error).self) {
        _ = try AutoReplySessionCLI.parseOutput(#"{"type":"result","is_error":true,"result":"Not logged in"}"#, mode: .claudeJSON, fallbackSessionID: nil)
    }

    let cResume = AutoReplySessionCLI.invocation(
        toolID: "claude2", binaryPath: "/usr/local/bin/claude2", fallbackCommand: "fallback",
        resumeSessionID: "11111111-2222-3333-4444-555555555555"
    )
    #expect(cResume.isResume)
    #expect(cResume.command.contains("--resume '11111111-2222-3333-4444-555555555555'"))

    // 2. Codex (JSONL thread.started + item.completed + resume + error detection)
    let codexFresh = AutoReplySessionCLI.invocation(
        toolID: "codex", binaryPath: "/opt/homebrew/bin/codex", fallbackCommand: "fallback", resumeSessionID: nil
    )
    #expect(codexFresh.outputMode == .codexJSONL)
    #expect(codexFresh.command.contains("exec --sandbox read-only --skip-git-repo-check --json"))
    #expect(codexFresh.command.contains("approval_policy=\"never\""))
    let codexJSONL = """
    {"type":"thread.started","thread_id":"0194-codex-thread"}
    {"type":"item.completed","item":{"type":"reasoning","text":"thinking..."}}
    {"type":"item.completed","item":{"type":"agent_message","text":"<answer>\\nCodex ok\\n</answer>\\n<sources>\\n</sources>"}}
    """
    let parsedCodex = try AutoReplySessionCLI.parseOutput(codexJSONL, mode: .codexJSONL, fallbackSessionID: nil)
    #expect(parsedCodex.sessionID == "0194-codex-thread")
    #expect(Prompt.parseAutoAnswer(parsedCodex.text).body == "Codex ok")
    #expect(throws: (any Error).self) {
        _ = try AutoReplySessionCLI.parseOutput(#"{"type":"turn.failed","error":{"message":"rate limit"}}"#, mode: .codexJSONL, fallbackSessionID: nil)
    }

    let codexResume = AutoReplySessionCLI.invocation(
        toolID: "codex", binaryPath: "/opt/homebrew/bin/codex", fallbackCommand: "fallback",
        resumeSessionID: "0194-codex-thread"
    )
    #expect(codexResume.isResume)
    #expect(codexResume.command.contains("exec resume --skip-git-repo-check --json"))
    #expect(codexResume.command.contains("approval_policy=\"never\""))
    #expect(codexResume.command.contains("'0194-codex-thread' -"))

    // 3. Gemini CLI
    let gFresh = AutoReplySessionCLI.invocation(
        toolID: "gemini", binaryPath: "/usr/local/bin/gemini", fallbackCommand: "fallback",
        resumeSessionID: nil, freshSessionUUID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    )
    #expect(gFresh.command.contains("--session-id 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'"))
    let gResume = AutoReplySessionCLI.invocation(
        toolID: "gemini", binaryPath: "/usr/local/bin/gemini", fallbackCommand: "fallback",
        resumeSessionID: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    )
    #expect(gResume.command.contains("--resume 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'"))

    // 4. Antigravity (agy) JSON + error detection
    let agyFresh = AutoReplySessionCLI.invocation(
        toolID: "agy", binaryPath: "/Users/me/.local/bin/agy", fallbackCommand: "fallback", resumeSessionID: nil
    )
    #expect(agyFresh.outputMode == .agyJSON)
    #expect(agyFresh.command.contains("--output-format json"))
    #expect(agyFresh.command.contains("--dangerously-skip-permissions"))
    let agyOut = """
    login noise
    {"conversation_id":"conv-99","status":"SUCCESS","result":"<answer>\\nAgy ok\\n</answer>\\n<sources>\\n</sources>"}
    """
    let parsedAgy = try AutoReplySessionCLI.parseOutput(agyOut, mode: .agyJSON, fallbackSessionID: nil)
    #expect(parsedAgy.sessionID == "conv-99")
    #expect(Prompt.parseAutoAnswer(parsedAgy.text).body == "Agy ok")
    #expect(throws: (any Error).self) {
        _ = try AutoReplySessionCLI.parseOutput(#"{"id":"msg-1","status":"ERROR","message":"bad auth"}"#, mode: .agyJSON, fallbackSessionID: nil)
    }
    let agyResume = AutoReplySessionCLI.invocation(
        toolID: "agy", binaryPath: "/Users/me/.local/bin/agy", fallbackCommand: "fallback", resumeSessionID: "conv-99"
    )
    #expect(agyResume.command.contains("--resume 'conv-99'"))

    // 5. OpenCode JSONL + error detection (exit 0 error event must throw)
    let ocFresh = AutoReplySessionCLI.invocation(
        toolID: "opencode", binaryPath: "/Users/me/.opencode/bin/opencode", fallbackCommand: "fallback", resumeSessionID: nil
    )
    #expect(ocFresh.outputMode == .openCodeJSONL)
    #expect(ocFresh.command.contains("--format json"))
    let ocOut = """
    {"type":"step_start","sessionID":"ses_abc123"}
    {"type":"text","sessionID":"ses_abc123","part":{"type":"text","text":"<answer>\\nOpenCode ok\\n</answer>\\n<sources>\\n</sources>"}}
    """
    let parsedOC = try AutoReplySessionCLI.parseOutput(ocOut, mode: .openCodeJSONL, fallbackSessionID: nil)
    #expect(parsedOC.sessionID == "ses_abc123")
    #expect(Prompt.parseAutoAnswer(parsedOC.text).body == "OpenCode ok")
    #expect(throws: (any Error).self) {
        _ = try AutoReplySessionCLI.parseOutput(
            #"{"type":"error","sessionID":"ses_err","error":{"name":"UnknownError","data":{"message":"unknown certificate verification error"}}}"#,
            mode: .openCodeJSONL, fallbackSessionID: nil
        )
    }
    let ocResume = AutoReplySessionCLI.invocation(
        toolID: "opencode", binaryPath: "/Users/me/.opencode/bin/opencode", fallbackCommand: "fallback", resumeSessionID: "ses_abc123"
    )
    #expect(ocResume.command.contains("-s 'ses_abc123'"))
}

/// End-to-end test: fixed `thread_id` shared across peers, native CLI `--session-id` -> `--resume` reuse,
/// delta sync for manual human replies, automatic fallback on resume failure, and Local API `/threads`.
@Test func persistentThreadNativeSessionResumeAndFallback() async throws {
    let pair = try Pair()
    try await pair.run { alice, bob in
        let binDir = pair.dir.appendingPathComponent("fake-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let fakeClaude = binDir.appendingPathComponent("claude")
        let failFlag = pair.dir.appendingPathComponent("fail-resume.flag")
        let logFile = pair.dir.appendingPathComponent("claude.log")

        // Fake `claude` binary: echoes mode/sessionID and whether stdin had <recent_updates> or <history>.
        // If `fail-resume.flag` exists when called with --resume, removes the flag and exits 1 to test fallback.
        let script = """
        #!/bin/sh
        MODE="unknown"
        SID=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --session-id) MODE="fresh"; SID="$2"; shift 2 ;;
                --resume) MODE="resume"; SID="$2"; shift 2 ;;
                *) shift ;;
            esac
        done
        PROMPT="$(cat)"
        if [ "$MODE" = "resume" ] && [ -f "\(failFlag.path)" ]; then
            rm -f "\(failFlag.path)"
            echo "session expired" >&2
            exit 1
        fi
        HAS_HISTORY="no"
        HAS_DELTA="no"
        echo "$PROMPT" | grep -q "<history>" && HAS_HISTORY="yes"
        echo "$PROMPT" | grep -q "<recent_updates>" && HAS_DELTA="yes"
        printf '%s|%s|hist=%s|delta=%s\\n' "$MODE" "$SID" "$HAS_HISTORY" "$HAS_DELTA" >> "\(logFile.path)"
        printf '<answer>\\nmode=%s sid=%s hist=%s delta=%s\\n</answer>\\n<sources>\\n</sources>\\n' "$MODE" "$SID" "$HAS_HISTORY" "$HAS_DELTA"
        """
        try Data(script.utf8).write(to: fakeClaude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        let tool = LocalAITool(id: "claude", title: "Claude Code", binaryPath: fakeClaude.path, command: "\(fakeClaude.path) -p")
        await pair.a.setDetectedTools([tool])
        await pair.a.setReplyDefaults(ReplyDefaults(toolID: "claude", folderPath: pair.dir.path, permission: .autoAI))

        // Turn 1: Bob creates a persistent thread and asks first question -> Alice runs `--session-id <uuid>`
        let sharedThread = try await pair.b.core.createThread(contactID: alice, title: "长期排查", project: "main", id: "thread-fixed-1")
        let q1 = try await pair.b.ask(contactID: alice, sessionID: "s1", project: "main", question: "First question?", threadID: sharedThread.id)
        try await until { try await pair.b.core.request(q1.id).status == .sent }
        let r1 = try #require(try await pair.b.core.outgoingReply(q1.id))
        #expect(r1.body.contains("mode=fresh"))
        #expect(r1.body.contains("hist=no"))

        let aliceThread1 = try await pair.a.core.thread(sharedThread.id)
        #expect(aliceThread1.title == "长期排查")
        let boundSessionID = try #require(aliceThread1.aiSessionID)
        #expect(r1.body.contains("sid=\(boundSessionID)"))

        // Turn 2: Follow-up in same thread -> Alice reuses `--resume <boundSessionID>` without full `<history>`
        let q2 = try await pair.b.ask(contactID: alice, sessionID: "s2", project: "main", question: "Second question?", threadID: sharedThread.id)
        try await until { try await pair.b.core.request(q2.id).status == .sent }
        let r2 = try #require(try await pair.b.core.outgoingReply(q2.id))
        #expect(r2.body.contains("mode=resume"))
        #expect(r2.body.contains("sid=\(boundSessionID)"))
        #expect(r2.body.contains("hist=no"))
        #expect(r2.body.contains("delta=no"))

        // Turn 3: Simulate a human manual reply in between (outside AI session); manual reply must NOT wipe the bound AI session,
        // and the next AI turn should resume the same session with `<recent_updates>` delta.
        let manualIn = try await pair.a.core.receive(contactID: bob, sessionID: "s3", project: "main",
                                                     question: "Human note?", threadID: sharedThread.id)
        _ = try await pair.a.core.decide(requestID: manualIn.id, .allowOnce, channel: .gui,
                                         folderPath: pair.dir.path, aiTool: "manual")
        _ = try await pair.a.core.answer(requestID: manualIn.id, body: "Human clarified.", sources: [], author: .owner)
        #expect(try await pair.a.core.thread(sharedThread.id).aiSessionID == boundSessionID)

        let q3 = try await pair.b.ask(contactID: alice, sessionID: "s4", project: "main", question: "Third question?", threadID: sharedThread.id)
        try await until { try await pair.b.core.request(q3.id).status == .sent }
        let r3 = try #require(try await pair.b.core.outgoingReply(q3.id))
        #expect(r3.body.contains("mode=resume"))
        #expect(r3.body.contains("sid=\(boundSessionID)"))
        #expect(r3.body.contains("delta=yes"))

        // Turn 4: Simulate expired/corrupted local session -> `--resume` fails once, automatically falls back to fresh `--session-id` with `<history>`!
        try Data("1".utf8).write(to: failFlag)
        let q4 = try await pair.b.ask(contactID: alice, sessionID: "s5", project: "main", question: "Fourth after expire?", threadID: sharedThread.id)
        try await until { try await pair.b.core.request(q4.id).status == .sent }
        let r4 = try #require(try await pair.b.core.outgoingReply(q4.id))
        #expect(r4.body.contains("mode=fresh"))
        #expect(r4.body.contains("hist=yes"))
        let newSessionID = try #require(try await pair.a.core.thread(sharedThread.id).aiSessionID)
        #expect(newSessionID != boundSessionID)

        // Verify Local API `/threads` and `/threads/{id}` on Bob's node
        let cfgData = try Data(contentsOf: pair.dir.appendingPathComponent("Bob").appendingPathComponent(LocalAPI.configFile))
        let cfg = try LocalAPI.decoder.decode(LocalAPI.LocalConfig.self, from: cfgData)
        var listReq = URLRequest(url: URL(string: "http://127.0.0.1:\(cfg.port)/threads?contact=Alice")!)
        listReq.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        let (listData, _) = try await URLSession.shared.data(for: listReq)
        let threads = try LocalAPI.decoder.decode([LocalAPI.ThreadInfo].self, from: listData)
        #expect(threads.first?.id == sharedThread.id)
        #expect(threads.first?.title == "长期排查")

        var detailReq = URLRequest(url: URL(string: "http://127.0.0.1:\(cfg.port)/threads/\(sharedThread.id)")!)
        detailReq.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        let (detailData, _) = try await URLSession.shared.data(for: detailReq)
        let detail = try LocalAPI.decoder.decode(LocalAPI.ThreadDetail.self, from: detailData)
        #expect(detail.thread.id == sharedThread.id)
        #expect(detail.messages.count == 4)

        // Verify `/outgoing?contact=` matches both friend alias AND original name, and `/threads?include_archived=1`.
        _ = try await pair.b.core.setContactAlias(alice, alias: "阿里斯")
        let filteredByAlias = try await local(pair.b, "/outgoing?contact=%E9%98%BF%E9%87%8C%E6%96%AF", [LocalAPI.RequestInfo].self)
        #expect(filteredByAlias.count == 4)
        let filteredByOriginal = try await local(pair.b, "/outgoing?contact=Alice", [LocalAPI.RequestInfo].self)
        #expect(filteredByOriginal.count == 4)

        try await pair.b.core.archiveThread(sharedThread.id, archived: true)
        #expect(try await local(pair.b, "/threads", [LocalAPI.ThreadInfo].self).isEmpty)
        let withArchived = try await local(pair.b, "/threads?include_archived=1", [LocalAPI.ThreadInfo].self)
        #expect(withArchived.first?.id == sharedThread.id)
    }
}

@Test func tailscaleLANDefaultsAndCIDRValidation() {
    #expect(LAN.allows("100.64.1.25", ranges: []))
    #expect(LAN.allows("100.127.255.254", ranges: []))
    #expect(!LAN.allows("8.8.8.8", ranges: []))
    #expect(LAN.isValidCIDR("198.51.100.0/24"))
    #expect(LAN.isValidCIDR("100.64.0.0/10"))
    #expect(!LAN.isValidCIDR("198.51.100.0/33"))
    #expect(!LAN.isValidCIDR("not-an-ip/24"))
}

@Test func blockAndDeleteFriendInvalidateTokenAndCancelRunningSubprocess() async throws {
    let pair = try Pair()
    try await pair.run { alice, bob in
        // Launch a slow auto-reply subprocess, then revoke its grant and confirm it cancels cleanly with no error.
        let slowTool = LocalAITool(
            id: "slow-cli", title: "Slow CLI", binaryPath: "/bin/sh",
            command: "cat >/dev/null; sleep 30"
        )
        await pair.a.setDetectedTools([slowTool])
        let out = try await pair.b.ask(contactID: alice, sessionID: "s-slow", project: "main", question: "Slow?")
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let req = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        let decided = try await pair.a.core.decide(requestID: req.id, .allowAlways, channel: .gui,
                                                 folderPath: pair.dir.path, aiTool: "slow-cli")
        await pair.a.scheduleAutoReplies()
        try await until { await pair.a.autoReply.running.contains(req.id) }

        let revokedIDs = try await pair.a.core.revokeGrant(try #require(decided.grantID))
        await pair.a.cancelAutoReplies(for: revokedIDs)
        try await until { await !pair.a.autoReply.running.contains(req.id) }
        #expect(await pair.a.autoReply.errors[req.id] == nil)
        #expect(try await pair.a.core.request(req.id).status == .revoked)
        _ = out

        // Block Bob on Alice -> Bob's token gets 401 immediately & Alice rejects re-add.
        let aAddr = await pair.a.address
        let bobToken = try #require(try await pair.b.secrets.string("peer-token." + alice))
        #expect(try await PeerClient.exchange(address: aAddr, fingerprint: pair.a.fingerprint,
                                              path: "/v1/directory", token: bobToken).1 == 200)
        try await pair.a.blockFriend(bob)
        #expect(try await PeerClient.exchange(address: aAddr, fingerprint: pair.a.fingerprint,
                                              path: "/v1/directory", token: bobToken).1 == 401)
        let blockedOut = try await pair.b.ask(contactID: alice, sessionID: "s2", project: "main", question: "Blocked?")
        #expect(blockedOut.status == .queued)
        // Unblock Bob -> contact removed so Bob can be deleted/re-added cleanly.
        try await pair.a.unblockFriend(bob)
        #expect(try await pair.a.core.contacts().isEmpty)
    }

    // Delete friend end-to-end
    let pair2 = try Pair()
    try await pair2.run { alice, bob in
        let aAddr = await pair2.a.address
        let bobToken = try #require(try await pair2.b.secrets.string("peer-token." + alice))
        try await pair2.a.deleteFriend(bob)
        #expect(try await pair2.a.core.contacts().isEmpty)
        #expect(try await PeerClient.exchange(address: aAddr, fingerprint: pair2.a.fingerprint,
                                              path: "/v1/directory", token: bobToken).1 == 401)
    }
}

@Test func autoReplyDoesNotHangOnGrandchildHoldingFD() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let pidFile = pair.dir.appendingPathComponent("sleep.pid")
        let cmd = """
        sleep 600 &
        echo $! > '\(pidFile.path)'
        cat >/dev/null
        printf '<answer>\\nFast\\n</answer>\\n<sources>\\n</sources>\\n'
        """
        await pair.a.setAutoReply(command: cmd)
        let out = try await pair.b.ask(contactID: alice, sessionID: "s-bg", project: "main", question: "Background child?")
        let incoming = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(requestID: incoming.id, .allowOnce, channel: .gui)
        await pair.a.scheduleAutoReplies()
        try await until { try await pair.b.core.request(out.id).status == .sent }
        #expect(try await pair.b.core.outgoingReply(out.id)?.body == "Fast")

        let pidText = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let sleepPID = try #require(Int32(pidText))
        try await until { kill(sleepPID, 0) != 0 }
    }
}

@Test func autoReplyFreeQuestionAutoAIWithoutFolderUsesFreeChatDir() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let existing = try #require(try await pair.a.core.projects().first)
        var unshared = existing
        unshared.exposed = false
        try await pair.a.core.upsertProject(unshared)

        let dirCLI = LocalAITool(
            id: "dir-cli", title: "Dir CLI", binaryPath: "/bin/sh",
            command: #"cat >/dev/null; printf '<answer>\nDIR=%s\n</answer>\n<sources>\n</sources>\n' "$(basename "$(pwd)")""#
        )
        await pair.a.setDetectedTools([dirCLI])
        await pair.a.setReplyDefaults(ReplyDefaults(toolID: "dir-cli", folderPath: nil, permission: .autoAI))

        let out = try await pair.b.ask(contactID: alice, sessionID: "s-free", project: "", question: "Who are you?")
        try await until { try await pair.b.core.request(out.id).status == .sent }
        let reply = try #require(try await pair.b.core.outgoingReply(out.id))
        #expect(reply.body.contains("DIR=free-chat"))
    }
}

@Test func threadFollowUpAutoApprovesAfterInitialApproval() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let fakeTool = LocalAITool(
            id: "fake-cli", title: "Fake CLI", binaryPath: "/bin/sh",
            command: #"cat >/dev/null; printf '<answer>\nThread ok\n</answer>\n<sources>\n</sources>\n'"#
        )
        await pair.a.setDetectedTools([fakeTool])
        await pair.a.setReplyDefaults(ReplyDefaults(
            toolID: "fake-cli", folderPath: nil, permission: .askEvery, autoApproveThreadFollowUps: true
        ))

        let t1 = try await pair.b.core.createThread(contactID: alice, title: "Topic 1", project: "", id: "thread-follow-1")
        let q1 = try await pair.b.ask(contactID: alice, sessionID: "s1", project: "", question: "First?", threadID: t1.id)
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let in1 = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(
            requestID: in1.id, .allowOnce, channel: .gui, folderPath: pair.dir.path, aiTool: "fake-cli"
        )
        await pair.a.scheduleAutoReplies()
        try await until { try await pair.b.core.request(q1.id).status == .sent }

        // Follow-up in the same thread auto-approves even under .askEvery!
        let q2 = try await pair.b.ask(contactID: alice, sessionID: "s2", project: "", question: "Follow-up?", threadID: t1.id)
        try await until { try await pair.b.core.request(q2.id).status == .sent }

        // A different thread still awaits owner approval.
        let t2 = try await pair.b.core.createThread(contactID: alice, title: "Topic 2", project: "", id: "thread-follow-2")
        let q3 = try await pair.b.ask(contactID: alice, sessionID: "s3", project: "", question: "Other topic?", threadID: t2.id)
        try await until { try await pair.b.core.request(q3.id).status == .awaitingApproval }
    }
}

@Test func missingAutoReplyToolRecordsExplicitError() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let out = try await pair.b.ask(contactID: alice, sessionID: "s-miss", project: "main", question: "Missing tool?")
        try await until { try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).count == 1 }
        let incoming = try #require(try await pair.a.core.requests(direction: .incoming, status: .awaitingApproval).first)
        _ = try await pair.a.core.decide(
            requestID: incoming.id, .allowOnce, channel: .gui, folderPath: pair.dir.path, aiTool: "nonexistent-cli"
        )
        await pair.a.scheduleAutoReplies()
        try await until { await pair.a.autoReply.errors[incoming.id] != nil }
        #expect(await pair.a.autoReply.errors[incoming.id]?.contains("未找到") == true)
        _ = out
    }
}

@Test func realCLIFallbackChainRecoversFromFailingPrimaryTool() async throws {
    let pair = try Pair()
    try await pair.run { alice, _ in
        let binDir = pair.dir.appendingPathComponent("fallback-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let fakeClaude = binDir.appendingPathComponent("claude")
        let claudeScript = """
        #!/bin/sh
        echo '{"type":"result","is_error":true,"result":"Not logged in"}'
        exit 1
        """
        try Data(claudeScript.utf8).write(to: fakeClaude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        let fakeCodex = binDir.appendingPathComponent("codex")
        let codexScript = """
        #!/bin/sh
        cat >/dev/null
        printf '%s\\n' '{"type":"thread.started","thread_id":"codex-fb-1"}'
        printf '%s\\n' '{"type":"item.completed","item":{"type":"agent_message","text":"<answer>\\nFallback ok\\n</answer>\\n<sources>\\n</sources>"}}'
        """
        try Data(codexScript.utf8).write(to: fakeCodex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCodex.path)

        let claudeTool = LocalAITool(
            id: "claude", title: "Claude Code", binaryPath: fakeClaude.path,
            command: AutoReplySessionCLI.invocation(toolID: "claude", binaryPath: fakeClaude.path, fallbackCommand: "claude", resumeSessionID: nil).command
        )
        let codexTool = LocalAITool(
            id: "codex", title: "Codex", binaryPath: fakeCodex.path,
            command: AutoReplySessionCLI.invocation(toolID: "codex", binaryPath: fakeCodex.path, fallbackCommand: "codex", resumeSessionID: nil).command
        )
        await pair.a.setDetectedTools([claudeTool, codexTool])
        await pair.a.setReplyDefaults(ReplyDefaults(toolID: "claude", folderPath: pair.dir.path, permission: .autoAI))

        let thread = try await pair.b.core.createThread(contactID: alice, title: "Fallback", project: "main", id: "thread-fb-1")
        let out = try await pair.b.ask(contactID: alice, sessionID: "s-fb", project: "main", question: "Fallback test?", threadID: thread.id)
        try await until { try await pair.b.core.request(out.id).status == .sent }
        #expect(try await pair.b.core.outgoingReply(out.id)?.body == "Fallback ok")
        #expect(try await pair.a.core.thread(thread.id).aiTool == "codex")
    }
}
