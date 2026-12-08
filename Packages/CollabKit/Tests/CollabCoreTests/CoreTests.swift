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
    #expect(try await fixture.deliver(processing).status == .draftReady)
    let (pending, noReply) = try await core.fetch(requestID: processing.id, by: fixture.peer.id)
    #expect(pending.status == .draftReady)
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
    let review = try await fixture.deliver(once)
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
