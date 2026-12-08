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
