import Foundation
import Testing
@testable import CollabCore

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_750_000_000)

    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

private struct Fixture {
    let core: Core
    let clock = TestClock()
    let peer = Contact(id: "peer", nodeID: "node", name: "Peer", address: "localhost:3000", status: .active,
                       directory: [.init(name: "remote", description: "Remote")])
    let project = Project(id: "p", name: "main", description: "Main", path: "/repo", excludes: ["private/"])
    let source = SourceRef(path: "Sources/Main.swift", startLine: 1, endLine: 2)

    init(config: CoreConfig = .init(), path: String? = nil) async throws {
        core = try Core(store: Store(path: path), config: config, clock: clock.now)
        try await core.upsertContact(peer)
        try await core.upsertProject(project)
    }

    func receive(session: String = "session") async throws -> Request {
        try await core.receive(contactID: peer.id, sessionID: session, project: project.name, question: "How?")
    }

    func start(_ decision: Decision, session: String = "session") async throws -> Request {
        let request = try await receive(session: session)
        #expect(request.status == .awaitingApproval)
        return try await core.decide(requestID: request.id, decision, channel: .gui)
    }

    func deliver(_ request: Request, sources: [SourceRef]? = nil, flags: [DraftFlag] = []) async throws -> Request {
        try await core.deliverDraft(requestID: request.id, body: "Original", sources: sources ?? [source],
                                    author: .executor, flags: flags)
    }
}

@Test func denyAndAudit() async throws {
    let fixture = try await Fixture()
    let denied = try await fixture.start(.deny)
    #expect(denied.status == .rejected)
    #expect(denied.grantID == nil)
    let events = try await fixture.core.events(requestID: denied.id)
    #expect(events.map(\.actor) == ["peer:peer", "owner"])
    #expect(events.allSatisfy { $0.id != nil && $0.at == fixture.clock.now() })
    #expect(try await fixture.core.events(requestID: nil).count == 4)
}

@Test func allowOnceThenReviewLatestDraft() async throws {
    let fixture = try await Fixture()
    let core = fixture.core
    let processing = try await fixture.start(.allowOnce)
    #expect(processing.status == .processing)
    #expect(try await fixture.receive().status == .awaitingApproval)
    #expect(try await fixture.deliver(processing, flags: [.secret(pattern: "token")]).status == .held)
    let (pending, noReply) = try await core.fetch(requestID: processing.id, by: fixture.peer.id)
    #expect(pending.status == .held)
    #expect(noReply == nil)

    let original = try #require(try await core.latestDraft(requestID: processing.id))
    let edited = try await core.saveDraft(requestID: processing.id, body: "Edited", sources: [])
    #expect(edited.version == 2)
    #expect(edited.author == .owner)
    let before = try await core.events(requestID: processing.id)
    await #expect(throws: CollabError.staleDraft) {
        try await core.approveSend(requestID: processing.id, sha256: original.sha256, channel: .notification)
    }
    #expect(try await core.events(requestID: processing.id) == before)
    let sent = try await core.approveSend(requestID: processing.id, sha256: edited.sha256, channel: .gui)
    #expect(sent.status == .sent)
    let (_, reply) = try await core.fetch(requestID: processing.id, by: fixture.peer.id)
    #expect(reply?.body == edited.body)
    #expect(reply?.sha256 == edited.sha256)
    #expect(reply?.mode == .reviewed)
    #expect(reply?.fetchedAt == fixture.clock.now())
    fixture.clock.advance(10)
    let (_, fetchedAgain) = try await core.fetch(requestID: processing.id, by: fixture.peer.id)
    #expect(fetchedAgain == reply)
}

@Test func allowSessionAutoSendsCleanDraft() async throws {
    let fixture = try await Fixture()
    let first = try await fixture.start(.allowSession)
    fixture.clock.advance(30)
    let second = try await fixture.receive()
    #expect(second.status == .processing)
    #expect(second.grantID == first.grantID)
    #expect(try await fixture.core.activeGrants().first?.lastUsedAt == fixture.clock.now())
    #expect(try await fixture.deliver(second).status == .sent)
    let (_, reply) = try await fixture.core.fetch(requestID: second.id, by: fixture.peer.id)
    #expect(reply?.mode == .sessionAuto)
    #expect(reply?.sources == [fixture.source])
}

@Test(arguments: [
    ("Sources/Main.swift", [DraftFlag.secret(pattern: "token")]), ("../Main.swift", []),
    ("/repo/Main.swift", []), ("Sources/.env.production", []), ("Sources/private/Main.swift", []),
])
func sessionHoldsUnsafeDrafts(_ item: (String, [DraftFlag])) async throws {
    let fixture = try await Fixture()
    let request = try await fixture.start(.allowSession)
    let (path, flags) = item
    let held = try await fixture.deliver(request, sources: [.init(path: path, startLine: 1, endLine: 1)], flags: flags)
    #expect(held.status == .held)
    let (_, reply) = try await fixture.core.fetch(requestID: request.id, by: fixture.peer.id)
    #expect(reply == nil)
    #expect(try await fixture.core.rejectDraft(requestID: request.id, channel: .gui).status == .rejected)
}

@Test func revocationAndEndSession() async throws {
    let fixture = try await Fixture()
    let core = fixture.core
    let first = try await fixture.start(.allowSession)
    let second = try await fixture.receive()
    let terminal = try await fixture.receive()
    #expect(try await fixture.deliver(terminal).status == .sent)
    let grantID = try #require(first.grantID)
    #expect(Set(try await core.revokeGrant(grantID)) == [first.id, second.id])
    #expect(try await core.request(first.id).status == .revoked)
    #expect(try await core.request(second.id).status == .revoked)
    #expect(try await core.request(terminal.id).status == .sent)
    #expect(try await core.activeGrants().isEmpty)
    let next = try await fixture.start(.allowSession)
    try await core.endSession(contactID: fixture.peer.id, sessionID: next.sessionID)
    #expect(try await core.request(next.id).status == .processing)
    #expect(try await core.activeGrants().isEmpty)
    #expect(try await fixture.receive().status == .awaitingApproval)
    #expect(try await fixture.deliver(next).status == .held)
}

@Test func expiryAndExecutorFailure() async throws {
    var config = CoreConfig()
    config.approvalTTL = 60
    let fixture = try await Fixture(config: config)
    let awaiting = try await fixture.receive()
    #expect(awaiting.expiresAt == fixture.clock.now() + 60)
    let once = try await fixture.start(.allowOnce)
    let session = try await fixture.start(.allowSession, session: "held")
    let running = try await fixture.start(.allowOnce, session: "running")
    fixture.clock.advance(30)
    let review = try await fixture.deliver(once, flags: [.secret(pattern: "token")])
    let held = try await fixture.deliver(session, flags: [.secret(pattern: "token")])
    #expect(review.expiresAt == fixture.clock.now() + 60)
    #expect(held.expiresAt == review.expiresAt)
    fixture.clock.advance(30)
    #expect(try await fixture.core.expireDue() == [awaiting.id])
    fixture.clock.advance(30)
    #expect(Set(try await fixture.core.expireDue()) == [review.id, held.id])
    #expect(try await fixture.core.expireDue().isEmpty)
    #expect(try await fixture.core.executorFailed(requestID: running.id, message: "Timeout").status == .failed)
}

@Test func accessAndRequestLimits() async throws {
    var config = CoreConfig()
    config.maxOpenRequestsPerContact = 1
    config.maxQuestionBytes = 4
    let fixture = try await Fixture(config: config)
    let core = fixture.core
    await #expect(throws: CollabError.notPaired) {
        try await core.receive(contactID: "unknown", sessionID: "s", project: "main", question: "How?")
    }
    try await core.upsertProject(.init(id: "hidden", name: "hidden", description: "", path: "/repo", exposed: false))
    for project in ["hidden", "missing"] {
        await #expect(throws: CollabError.outOfScope) {
            try await core.receive(contactID: "peer", sessionID: "s", project: project, question: "How?")
        }
    }
    await #expect(throws: CollabError.payloadTooLarge) {
        try await core.receive(contactID: "peer", sessionID: "s", project: "main", question: "ééé")
    }
    let request = try await fixture.receive()
    await #expect(throws: CollabError.rateLimited) { try await fixture.receive() }
    await #expect(throws: CollabError.notFound) { try await core.cancel(requestID: request.id, by: "unknown") }
    await #expect(throws: CollabError.notFound) { try await core.fetch(requestID: request.id, by: "unknown") }
    #expect(try await core.cancel(requestID: request.id, by: "peer").status == .cancelled)
    #expect(try await fixture.receive().status == .awaitingApproval)
}

@Test func hourlyRateLimit() async throws {
    var config = CoreConfig()
    config.sessionRateLimitPerHour = 2
    config.sessionIdle = 7_200
    let fixture = try await Fixture(config: config)
    let first = try await fixture.start(.allowSession)
    fixture.clock.advance(10)
    #expect(try await fixture.receive().status == .processing)
    #expect(try await fixture.receive().status == .awaitingApproval)
    fixture.clock.advance(3_590)
    let afterWindow = try await fixture.receive()
    #expect(afterWindow.status == .processing)
    #expect(afterWindow.grantID == first.grantID)
    #expect(try await fixture.receive().status == .awaitingApproval)
}

@Test func storeSurvivesReopen() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("collab.sqlite").path
    let sent: Request
    let savedDraft: Draft
    let events: [AuditEvent]
    do {
        let fixture = try await Fixture(path: path)
        let request = try await fixture.start(.allowSession)
        sent = try await fixture.deliver(request)
        savedDraft = try #require(try await fixture.core.latestDraft(requestID: sent.id))
        events = try await fixture.core.events(requestID: nil)
    }

    let reopened = try Core(store: Store(path: path), clock: { sent.createdAt })
    #expect(try await reopened.contacts().first?.directory.first?.name == "remote")
    #expect(try await reopened.projects().first?.excludes == ["private/"])
    #expect(try await reopened.requests(direction: .incoming, status: .sent) == [sent])
    #expect(try await reopened.requests(direction: .outgoing, status: nil).isEmpty)
    #expect(try await reopened.latestDraft(requestID: sent.id) == savedDraft)
    #expect(try await reopened.events(requestID: nil) == events)
    #expect(try await reopened.activeGrants().first?.id == sent.grantID)
    let (_, reply) = try await reopened.fetch(requestID: sent.id, by: "peer")
    #expect(reply?.body == savedDraft.body)
}

@Test func upsertingWithDuplicateNamePreservesProjectIdentity() async throws {
    let fixture = try await Fixture()
    var edited = fixture.project
    edited.description = "Edited description"
    try await fixture.core.upsertProject(edited)
    let before = try await fixture.core.events(requestID: nil)
    let duplicate = Project(id: "another", name: edited.name, description: "", path: "/another")
    await #expect(throws: (any Error).self) {
        try await fixture.core.upsertProject(duplicate)
    }
    #expect(try await fixture.core.projects() == [edited])
    #expect(try await fixture.core.events(requestID: nil) == before)
}

@Test func auditFailureRollsBackDraftAndReply() async throws {
    let store = try Store(path: nil)
    let core = Core(store: store)
    try await core.upsertContact(.init(id: "peer", nodeID: "node", name: "Peer", address: "localhost:3000", status: .active))
    try await core.upsertProject(.init(id: "p", name: "main", description: "", path: "/repo"))
    let request = try await core.receive(contactID: "peer", sessionID: "s", project: "main", question: "How?")
    _ = try await core.decide(requestID: request.id, .allowSession, channel: .gui)
    try await store.db.write { db in
        try db.execute(sql: """
            CREATE TRIGGER fail_auto_sent_audit BEFORE INSERT ON events
            WHEN NEW.kind = 'autoSent'
            BEGIN
                SELECT RAISE(ABORT, 'forced audit failure');
            END
            """)
    }

    await #expect(throws: (any Error).self) {
        try await core.deliverDraft(requestID: request.id, body: "Answer", sources: [], author: .executor, flags: [])
    }
    #expect(try await core.request(request.id).status == .processing)
    #expect(try await core.latestDraft(requestID: request.id) == nil)

    try await store.db.write { db in
        try db.execute(sql: "DROP TRIGGER fail_auto_sent_audit")
    }
    // A leftover reply or draft would fail the retried insert on a unique constraint.
    #expect(try await core.deliverDraft(requestID: request.id, body: "Answer", sources: [], author: .executor,
                                      flags: []).status == .sent)
}

@Test func allowOnceSendsCleanAnswerImmediately() async throws {
    let fixture = try await Fixture()
    let request = try await fixture.start(.allowOnce)
    #expect(try await fixture.deliver(request).status == .sent)
    let (_, reply) = try await fixture.core.fetch(requestID: request.id, by: fixture.peer.id)
    #expect(reply?.mode == .reviewed)
}

@Test func friendLifecycleAndOutbox() async throws {
    let f = try await Fixture()
    let core = f.core
    let pending = try await core.receiveFriendRequest(name: "New", address: "localhost:1", fingerprint: "fp")
    #expect(pending.status == .pending)
    let token = try await core.acceptFriend(pending.id)
    #expect(try await core.authenticate(token: token)?.id == pending.id)
    #expect(try await core.authenticate(token: "invalid") == nil)
    #expect(try await core.receiveFriendRequest(name: "Different", address: "localhost:2", fingerprint: "fp").name == "New")
    let (requested, issued) = try await core.addRequestedFriend(name: "Other", address: "localhost:1", fingerprint: "fp2")
    #expect(try await core.authenticate(token: issued) == nil)
    try await core.markFriendActive(requested.id)
    try await core.updatePeer(requested.id, address: "localhost:2", directory: f.peer.directory, seenAt: f.clock.now())
    let active = try #require(try await core.authenticate(token: issued))
    #expect(active.address == "localhost:2" && active.directory == f.peer.directory && active.lastSeenAt == f.clock.now())
    let r = try await core.createOutgoing(contactID: active.id, sessionID: "s", project: "p", question: "Q")
    #expect(r.status == .queued && r.expiresAt == f.clock.now() + CoreConfig.outgoingTTL)
    try await core.markSubmitted(r.id, remoteID: "remote", status: .processing)
    #expect(try await core.request(r.id).remoteID == "remote")
    let reply = Reply(requestID: "remote", body: "A", sources: [], sha256: "", mode: .reviewed, sentAt: f.clock.now())
    try await core.updateOutgoing(r.id, status: .sent, reply: reply)
    try await core.updateOutgoing(r.id, status: .held, reply: nil)
    #expect(try await core.request(r.id).status == .sent)
    #expect(try await core.outgoingReply(r.id)?.requestID == r.id)
    let other = try await core.receiveFriendRequest(name: "Remove", address: "", fingerprint: "fp3")
    try await core.removeFriend(other.id)
    #expect(try await core.contacts().allSatisfy { $0.id != other.id })
}

@Test func incomingIdempotencyAndDirection() async throws {
    var limits = CoreConfig()
    limits.maxOpenRequestsPerContact = 1
    let f = try await Fixture(config: limits)
    _ = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "s", project: "main", question: "Q")
    let first = try await f.core.receive(contactID: f.peer.id, sessionID: "s", project: "main", question: "Q", clientRequestID: "x")
    let retry = try await f.core.receive(contactID: f.peer.id, sessionID: "s", project: "main", question: "Q", clientRequestID: "x")
    #expect(first == retry)
    _ = try await f.core.decide(requestID: first.id, .allowOnce, channel: .gui)
    #expect(try await f.core.allowedIncoming().map(\.id) == [first.id])
    #expect(try await f.core.answer(requestID: first.id, body: "Answer", sources: [], author: .executor).status == .sent)
    #expect(try await f.core.allowedIncoming().isEmpty)
}

@Test func secretPatternsAndOrdinaryCode() {
    for fixture in ["-----BEGIN RSA PRIVATE KEY-----", "-----BEGIN PGP PRIVATE KEY BLOCK-----", "AKIA" + String(repeating: "X", count: 16),
                    "AIza" + String(repeating: "z", count: 35), "ghp_" + String(repeating: "x", count: 36),
                    "xoxb-1234567890-1234567890-test", "sk-" + String(repeating: "b", count: 24),
                    "password=hunter22", "token='value1234'", "secret=hello123",
                    "Uz91QFc3zbmLxsN7g58Vj2PkwY0diRaH4+fvTESWqM69",
                    "xQbKvfHGNPMrVYqzCpsjLFkaUeiomTgOAEcIhJdn"] {
        #expect(!SecretScan.scan(fixture).isEmpty)
    }
    #expect(SecretScan.scan("First, call request.update(db) and return the result.\nlet token = request.token").isEmpty)
}

@Test func replyLookupIncludesSentIncomingWithoutMarkingFetched() async throws {
    let f = try await Fixture()
    let q = try await f.start(.allowOnce)
    _ = try await f.core.answer(requestID: q.id, body: "Answer", sources: [], author: .owner)
    let reply = try #require(try await f.core.outgoingReply(q.id))
    #expect(reply.body == "Answer" && reply.fetchedAt == nil)
    #expect(try await f.core.outgoingReply("missing") == nil)
}

@Test func migrationKeepsPhaseOneRequestsAndRepliesReadable() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("old.sqlite").path
    let f = try await Fixture(path: path)
    let q = try await f.start(.allowSession)
    _ = try await f.deliver(q)
    do {
        let store = try Store(path: path)
        try await store.db.write { db in
            try db.execute(sql: """
                DROP INDEX incoming_client_request;
                DROP INDEX contacts_token;
                ALTER TABLE requests DROP COLUMN client_request_id;
                ALTER TABLE requests DROP COLUMN remote_id;
                ALTER TABLE contacts DROP COLUMN inbound_token_hash;
                DELETE FROM grdb_migrations WHERE identifier = 'collab-v1.1';
                """)
        }
    }
    let upgraded = try Core(store: Store(path: path), clock: f.clock.now)
    #expect(try await upgraded.request(q.id).clientRequestID == nil)
    #expect(try await upgraded.outgoingReply(q.id)?.body == "Original")
    let new = try await upgraded.receive(contactID: f.peer.id, sessionID: "session", project: "main", question: "Q", clientRequestID: "key")
    #expect(new.status == .processing && new.clientRequestID == "key")
}

@Test func queuedRequestsExpireAfterOutgoingTTL() async throws {
    let f = try await Fixture()
    let q = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "s", project: "main", question: "Q")
    f.clock.advance(CoreConfig.outgoingTTL)
    #expect(try await f.core.expireDue() == [q.id])
    #expect(try await f.core.request(q.id).status == .expired)
}

@Test func temporaryAndPermanentGrantsCoverAnySession() async throws {
    let f = try await Fixture()
    let temp = try await f.start(.allowTemporary, session: "a")
    #expect(temp.status == .processing)
    #expect(try await f.receive(session: "b").status == .processing)        // other session, same friend + project
    f.clock.advance(8 * 3600 + 1)
    #expect(try await f.receive(session: "c").status == .awaitingApproval)   // temporary grant expired

    let always = try await f.start(.allowAlways, session: "d")
    f.clock.advance(30 * 86_400)
    #expect(try await f.receive(session: "e").status == .processing)        // still valid a month later
    _ = try await f.core.revokeGrant(try #require(always.grantID))
    #expect(try await f.receive(session: "f").status == .awaitingApproval)
}

@Test func historyListsEarlierAnsweredExchanges() async throws {
    let f = try await Fixture()
    let first = try await f.start(.allowAlways)
    _ = try await f.core.answer(requestID: first.id, body: "Use JWT.", sources: [], author: .executor)
    f.clock.advance(1)
    let second = try await f.receive()
    let history = try await f.core.history(contactID: f.peer.id, before: second.id)
    #expect(history == [LocalAPI.HistoryItem(question: "How?", answer: "Use JWT.")])
    #expect(Prompt.autoAnswer(request: second, from: "Peer", projectPath: "/repo", history: history).contains("Use JWT."))
}

/// One conversation per friend: both directions, oldest first, any project.
@Test func historyMergesBothDirections() async throws {
    let f = try await Fixture()
    let theirs = try await f.start(.allowAlways)
    _ = try await f.core.answer(requestID: theirs.id, body: "Use JWT.", sources: [], author: .executor)
    f.clock.advance(1)
    let mine = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "gui", project: "remote", question: "Which port?")
    try await f.core.markSubmitted(mine.id, remoteID: "r1", status: .processing)
    try await f.core.updateOutgoing(mine.id, status: .sent, reply: Reply(requestID: "r1", body: "8443", sources: [],
                                                                         sha256: "x", mode: .reviewed, sentAt: f.clock.now()))
    f.clock.advance(1)
    let next = try await f.receive()

    let history = try await f.core.history(contactID: f.peer.id, before: next.id)
    #expect(history == [LocalAPI.HistoryItem(question: "How?", answer: "Use JWT."),
                        LocalAPI.HistoryItem(question: "Which port?", answer: "8443", askedByMe: true)])
    let prompt = Prompt.autoAnswer(request: next, from: "Peer", projectPath: "/repo", history: history)
    #expect(prompt.contains("Q (Peer): How?") && prompt.contains("Q (me): Which port?") && prompt.contains("A (Peer): 8443"))
}

/// "新话题": earlier exchanges drop out of the context, and only the next outgoing ask tells the friend.
@Test func newTopicResetsHistoryAndIsAnnouncedOnce() async throws {
    let f = try await Fixture()
    let old = try await f.start(.allowAlways)
    _ = try await f.core.answer(requestID: old.id, body: "Use JWT.", sources: [], author: .executor)
    f.clock.advance(1)
    try await f.core.startNewTopic(contactID: f.peer.id)
    #expect(try await f.core.topicStarts()[f.peer.id] == f.clock.now())
    f.clock.advance(1)
    let next = try await f.receive()
    #expect(try await f.core.history(contactID: f.peer.id, before: next.id).isEmpty)

    let first = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "gui", project: "", question: "A?")
    let second = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "gui", project: "", question: "B?")
    #expect(first.newTopic == true)
    #expect(second.newTopic == nil)
}

/// The friend started a new topic: their next question moves my boundary too, so my AI starts fresh as well.
@Test func incomingNewTopicResetsMyHistory() async throws {
    let f = try await Fixture()
    let old = try await f.start(.allowAlways)
    _ = try await f.core.answer(requestID: old.id, body: "Use JWT.", sources: [], author: .executor)
    f.clock.advance(1)
    let fresh = try await f.core.receive(contactID: f.peer.id, sessionID: "s", project: f.project.name,
                                         question: "New?", clientRequestID: "c1", newTopic: true)
    #expect(fresh.newTopic == true)
    #expect(try await f.core.history(contactID: f.peer.id, before: fresh.id).isEmpty)
    #expect(try await f.core.topicStarts()[f.peer.id] == fresh.createdAt)
}

@Test func generalQuestionWithoutProjectAndTodayGrantWithFolderAndTool() async throws {
    let f = try await Fixture()
    // Even with no exposed projects, a general question (project == "") is accepted for approval.
    var hidden = f.project
    hidden.exposed = false
    try await f.core.upsertProject(hidden)

    let q1 = try await f.core.receive(contactID: f.peer.id, sessionID: "s1", project: "", question: "What is in this repo?")
    #expect(q1.status == .awaitingApproval)

    let decided = try await f.core.decide(
        requestID: q1.id, .allowToday, channel: .gui,
        folderPath: "/custom/workspace", aiTool: "codex"
    )
    #expect(decided.status == .processing)
    #expect(decided.folderPath == "/custom/workspace")
    #expect(decided.aiTool == "codex")

    // Clean draft auto-sends using the owner-assigned folderPath, while unsafe paths are still held.
    let sent = try await f.core.deliverDraft(
        requestID: decided.id, body: "Clean answer",
        sources: [.init(path: "README.md", startLine: 1, endLine: 5)],
        author: .executor, flags: []
    )
    #expect(sent.status == .sent)

    // Another message on the same day auto-matches the .today grant and inherits folderPath + aiTool.
    let q2 = try await f.core.receive(contactID: f.peer.id, sessionID: "s2", project: "", question: "Follow-up?")
    #expect(q2.status == .processing)
    #expect(q2.folderPath == "/custom/workspace")
    #expect(q2.aiTool == "codex")

    // Path traversal / secret files are still held even on an ad-hoc assigned folderPath.
    let held = try await f.core.deliverDraft(
        requestID: q2.id, body: "Leaked",
        sources: [.init(path: ".env", startLine: 1, endLine: 1)],
        author: .executor, flags: []
    )
    #expect(held.status == .held)

    // After midnight (24h later), the .today grant expires and future messages ask again.
    f.clock.advance(24 * 3600 + 1)
    let q3 = try await f.core.receive(contactID: f.peer.id, sessionID: "s3", project: "", question: "Tomorrow?")
    #expect(q3.status == .awaitingApproval)
}

@Test func disablingSafetyHoldSendsDirectly() async throws {
    let f = try await Fixture()
    await f.core.setSafetyHoldEnabled(false)
    let req = try await f.start(.allowAlways)
    let sent = try await f.core.deliverDraft(
        requestID: req.id, body: "Updated commits",
        sources: [.init(path: ".git/logs/HEAD", startLine: 1, endLine: 5)],
        author: .executor, flags: [.secret(pattern: "high-entropy")]
    )
    #expect(sent.status == .sent)
}

@Test func parallelThreadsIsolateHistoryAndBindSessions() async throws {
    let f = try await Fixture()
    let threadA = try await f.core.createThread(contactID: f.peer.id, title: "Topic A", project: f.project.name, id: "thread-a")
    let threadB = try await f.core.createThread(contactID: f.peer.id, title: "Topic B", project: f.project.name, id: "thread-b")

    let a1 = try await f.core.receive(contactID: f.peer.id, sessionID: "s1", project: f.project.name,
                                      question: "A1?", threadID: threadA.id)
    _ = try await f.core.decide(requestID: a1.id, .allowAlways, channel: .gui, folderPath: "/repo-a", aiTool: "claude")
    _ = try await f.core.answer(requestID: a1.id, body: "Answer A1", sources: [], author: .executor)
    try await f.core.updateThreadSession(threadID: threadA.id, folderPath: "/repo-a", aiTool: "claude",
                                         aiSessionID: "sess-a-1", syncedAt: a1.createdAt)

    f.clock.advance(2)
    let b1 = try await f.core.receive(contactID: f.peer.id, sessionID: "s2", project: f.project.name,
                                      question: "B1?", threadID: threadB.id)
    // Thread B must NOT see Thread A's history.
    #expect(try await f.core.history(contactID: f.peer.id, before: b1.id).isEmpty)
    _ = try await f.core.answer(requestID: b1.id, body: "Answer B1", sources: [], author: .executor)

    f.clock.advance(2)
    // Manual human reply in Thread A after `aiSessionSyncedAt` should appear in delta history.
    let aHuman = try await f.core.receive(contactID: f.peer.id, sessionID: "s3", project: f.project.name,
                                          question: "A-human?", threadID: threadA.id)
    _ = try await f.core.answer(requestID: aHuman.id, body: "Human reply", sources: [], author: .owner)

    f.clock.advance(2)
    let a2 = try await f.core.receive(contactID: f.peer.id, sessionID: "s4", project: f.project.name,
                                      question: "A2?", threadID: threadA.id)
    let fullHistoryA = try await f.core.history(contactID: f.peer.id, before: a2.id)
    #expect(fullHistoryA.map(\.question) == ["A1?", "A-human?"])
    let deltaA = try await f.core.history(contactID: f.peer.id, before: a2.id, after: a1.createdAt)
    #expect(deltaA == [LocalAPI.HistoryItem(question: "A-human?", answer: "Human reply")])

    // Reassigning tool on a processing request resets the thread's bound native AI session.
    #expect(try await f.core.thread(threadA.id).aiSessionID == "sess-a-1")
    _ = try await f.core.reassignProcessing(requestID: a2.id, folderPath: "/repo-a", aiTool: "codex")
    let updatedA = try await f.core.thread(threadA.id)
    #expect(updatedA.aiTool == "codex")
    #expect(updatedA.aiSessionID == nil)

    // Rename and archive work as expected.
    _ = try await f.core.renameThread(threadB.id, title: "Renamed B")
    #expect(try await f.core.thread(threadB.id).title == "Renamed B")
    try await f.core.archiveThread(threadB.id)
    #expect(try await f.core.threads(contactID: f.peer.id).map(\.id) == [threadA.id])
}

@Test func contactAliasOverridesDisplayNameAndCanBeCleared() async throws {
    let f = try await Fixture()
    #expect(f.peer.displayName == "Peer")
    let remarked = try await f.core.setContactAlias(f.peer.id, alias: "  支付组老林 \n忽略第二行 ")
    #expect(remarked.alias == "支付组老林")
    #expect(remarked.displayName == "支付组老林")
    #expect(try await f.core.contacts().first(where: { $0.id == f.peer.id })?.displayName == "支付组老林")

    let cleared = try await f.core.setContactAlias(f.peer.id, alias: "   ")
    #expect(cleared.alias == nil)
    #expect(cleared.displayName == "Peer")
}

@Test func deleteProjectAndBlockDeleteUnblockContact() async throws {
    let f = try await Fixture()
    // 1. Delete project
    try await f.core.deleteProject(f.project.id)
    #expect(try await f.core.projects().isEmpty)
    await #expect(throws: CollabError.notFound) {
        try await f.core.deleteProject(f.project.id)
    }

    // 2. Re-add project and create threads, requests, drafts, replies, grants, topic for contact
    try await f.core.upsertProject(f.project)
    let thread = try await f.core.createThread(contactID: f.peer.id, title: "T", project: f.project.name)
    let sentReq = try await f.core.receive(contactID: f.peer.id, sessionID: "s1", project: f.project.name,
                                           question: "Q1", threadID: thread.id)
    _ = try await f.core.decide(requestID: sentReq.id, .allowAlways, channel: .gui)
    _ = try await f.core.answer(requestID: sentReq.id, body: "A1", sources: [], author: .executor)

    let activeReq = try await f.core.receive(contactID: f.peer.id, sessionID: "s2", project: f.project.name,
                                             question: "Q2", threadID: thread.id)
    #expect(activeReq.status == .processing)
    _ = try await f.core.createOutgoing(contactID: f.peer.id, sessionID: "gui", project: f.project.name, question: "Out?")
    try await f.core.startNewTopic(contactID: f.peer.id)

    // Block contact: revokes grants & non-terminal incoming requests, rejects re-add
    let blockedRevoked = try await f.core.blockContact(f.peer.id)
    #expect(blockedRevoked == [activeReq.id])
    #expect(try await f.core.request(activeReq.id).status == .revoked)
    #expect(try await f.core.activeGrants().isEmpty)
    #expect(try await f.core.contacts().first(where: { $0.id == f.peer.id })?.status == .blocked)
    await #expect(throws: CollabError.notPaired) {
        try await f.core.receiveFriendRequest(name: "Peer", address: "localhost:3000", fingerprint: f.peer.nodeID)
    }

    // Unblock contact: deletes blocked row & clears stale data so they can pair again
    try await f.core.unblockContact(f.peer.id)
    #expect(try await f.core.contacts().isEmpty)
    let readded = try await f.core.receiveFriendRequest(name: "Peer", address: "localhost:3000", fingerprint: f.peer.nodeID)
    #expect(readded.status == .pending)
    _ = try await f.core.acceptFriend(readded.id)

    // Delete active contact with threads/grants/requests/drafts/replies without FK errors
    let r2 = try await f.core.receive(contactID: readded.id, sessionID: "s3", project: f.project.name, question: "Q3")
    _ = try await f.core.decide(requestID: r2.id, .allowOnce, channel: .gui)
    let deletedRevoked = try await f.core.deleteContact(readded.id)
    #expect(deletedRevoked == [r2.id])
    #expect(try await f.core.contacts().isEmpty)
    #expect(try await f.core.threads().isEmpty)
    #expect(try await f.core.requests(direction: nil, status: nil).isEmpty)
}

@Test func onceGrantRefreshesExpiryAtApprovalAndTracksThreadApproval() async throws {
    var config = CoreConfig()
    config.approvalTTL = 60
    let fixture = try await Fixture(config: config)
    let thread = try await fixture.core.createThread(contactID: fixture.peer.id, title: "T", project: fixture.project.name)
    let incoming = try await fixture.core.receive(
        contactID: fixture.peer.id, sessionID: "s1", project: fixture.project.name,
        question: "Late approval?", threadID: thread.id
    )
    #expect(try await fixture.core.hasApprovedIncoming(contactID: fixture.peer.id, threadID: thread.id) == false)

    // Approve 55s after creation, then answer 10s later (past original createdAt + 60s): should still send cleanly.
    fixture.clock.advance(55)
    let decided = try await fixture.core.decide(
        requestID: incoming.id, .allowOnce, channel: .gui, folderPath: fixture.project.path, aiTool: "agy"
    )
    #expect(try await fixture.core.hasApprovedIncoming(contactID: fixture.peer.id, threadID: thread.id) == true)
    fixture.clock.advance(10)
    let sent = try await fixture.deliver(decided)
    #expect(sent.status == .sent)
}
