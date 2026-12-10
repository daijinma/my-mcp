import Foundation
import GRDB

public struct CoreConfig: Sendable {
    public var approvalTTL: TimeInterval = 2 * 3600        // awaitingApproval / draftReady / held deadline
    public var sessionIdle: TimeInterval = 3600
    public var sessionCap: TimeInterval = 8 * 3600
    public var sessionRateLimitPerHour = 30                // beyond this a session-granted request prompts again
    public var maxOpenRequestsPerContact = 20
    public var maxQuestionBytes = 16 * 1024
    public var temporaryGrant: TimeInterval = 8 * 3600
    public var enforceSafetyHold = true
    public init() {}
}

/// The single owner of state transitions and policy (docs/design.md §6). GUI, CLI, MCP and peers go through it.
/// Every mutation appends an AuditEvent. Every status change goes through StateMachine.apply.
public actor Core {
    let store: Store
    let config: CoreConfig
    let clock: @Sendable () -> Date
    private var safetyHoldEnabled: Bool

    public init(store: Store, config: CoreConfig = .init(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.config = config
        self.clock = clock
        self.safetyHoldEnabled = config.enforceSafetyHold
    }

    public func setSafetyHoldEnabled(_ enabled: Bool) {
        safetyHoldEnabled = enabled
    }

    // MARK: Setup (owner)

    public func upsertContact(_ contact: Contact) throws {
        let now = clock()
        try store.db.write { db in
            _ = try contact.upsertAndFetch(db, onConflict: ["id"])
            try audit(db, at: now, actor: "owner", kind: "contactUpserted", detail: ["contactID": contact.id])
        }
    }

    public func upsertProject(_ project: Project) throws {
        let now = clock()
        try store.db.write { db in
            _ = try project.upsertAndFetch(db, onConflict: ["id"])
            try audit(db, at: now, actor: "owner", kind: "projectUpserted", detail: ["projectID": project.id])
        }
    }

    public func deleteProject(_ projectID: String) throws {
        let now = clock()
        try store.db.write { db in
            guard let project = try Project.fetchOne(db, key: projectID) else { throw CollabError.notFound }
            try project.delete(db)
            try audit(db, at: now, actor: "owner", kind: "projectDeleted",
                      detail: ["projectID": projectID, "name": project.name])
        }
    }

    public func contacts() throws -> [Contact] {
        try store.db.read { try Contact.order(Column("name"), Column("id")).fetchAll($0) }
    }

    public func projects() throws -> [Project] {
        try store.db.read { try Project.order(Column("name")).fetchAll($0) }
    }

    // MARK: Peer-facing (incoming)

    /// Validates: contact active (notPaired), project exists and exposed (outOfScope), question size (payloadTooLarge),
    /// open non-terminal requests per contact (rateLimited). Then Policy.evaluate → processing (grant touched) or
    /// awaitingApproval. A session over its hourly rate limit gets awaitingApproval instead of auto.
    public func receive(contactID: String, sessionID: String, project: String, question: String,
                        clientRequestID: String? = nil, newTopic: Bool = false,
                        threadID: String? = nil, threadTitle: String? = nil) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            guard try Contact.fetchOne(db, key: contactID)?.status == .active else { throw CollabError.notPaired }
            let incoming = Request.filter(Column("contact_id") == contactID && Column("direction") == Direction.incoming.rawValue)
            if let clientRequestID, let existing = try incoming.filter(Column("client_request_id") == clientRequestID).fetchOne(db) {
                return existing
            }
            if !project.isEmpty {
                guard try Project.filter(Column("name") == project).fetchOne(db)?.exposed == true else {
                    throw CollabError.outOfScope
                }
            }
            guard question.utf8.count <= config.maxQuestionBytes else { throw CollabError.payloadTooLarge }
            let open = try incoming
                .filter(Self.nonTerminal).fetchCount(db)
            guard open < config.maxOpenRequestsPerContact else { throw CollabError.rateLimited }

            if newTopic { try setTopicStart(db, contactID: contactID, at: now, announce: false) }
            let thread = try resolveThread(
                db, contactID: contactID, requestedThreadID: threadID, title: threadTitle,
                project: project, question: question, forceNew: newTopic && threadID == nil, at: now
            )
            var request = Request(id: ulid(at: now), direction: .incoming, contactID: contactID, sessionID: sessionID,
                                  project: project, question: question, status: .received, createdAt: now,
                                  expiresAt: now + config.approvalTTL, clientRequestID: clientRequestID,
                                  newTopic: newTopic ? true : nil, threadID: thread.id)
            let grants = try Grant
                .filter(Column("contact_id") == contactID && Column("revoked_at") == nil)
                .order(Column("created_at").desc, Column("rowid").desc)
                .fetchAll(db)
            var event = RequestEvent.needsApproval
            if case let .autoProcess(grantID) = Policy.evaluate(request, grants: grants, now: now),
               var grant = grants.first(where: { $0.id == grantID }),
               try grant.kind == .once ||
                   grantUses(db, grantID: grantID, since: now - 3_600) < config.sessionRateLimitPerHour {
                grant.lastUsedAt = now
                try grant.update(db)
                request.grantID = grantID
                if let grantFolder = grant.folderPath, !grantFolder.isEmpty {
                    request.folderPath = grantFolder
                } else if let threadFolder = thread.folderPath, !threadFolder.isEmpty {
                    request.folderPath = threadFolder
                }
                if let grantTool = grant.aiTool, !grantTool.isEmpty {
                    request.aiTool = grantTool
                } else if let threadTool = thread.aiTool, !threadTool.isEmpty {
                    request.aiTool = threadTool
                }
                event = .grantMatched
            }
            let from = request.status
            try request.apply(event)
            try request.insert(db)
            try auditTransition(db, at: now, actor: "peer:\(contactID)", request: request, from: from, event: event)
            return request
        }
    }

    /// Requester cancel. Only the request's own contact may cancel (else notFound).
    public func cancel(requestID: String, by contactID: String) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            let request = try requireRequest(db, id: requestID, contactID: contactID)
            return try transition(db, request: request, event: .cancel, at: now, actor: "peer:\(contactID)")
        }
    }

    /// Requester ends a session: revokes that contact's grants for the session. Requests keep their status.
    public func endSession(contactID: String, sessionID: String) throws {
        let now = clock()
        try store.db.write { db in
            let grants = try Grant
                .filter(Column("contact_id") == contactID && Column("session_id") == sessionID &&
                        Column("revoked_at") == nil)
                .fetchAll(db)
            for var grant in grants {
                grant.revokedAt = now
                try grant.update(db)
                try audit(db, at: now, actor: "peer:\(contactID)", requestID: grant.requestID,
                          kind: "sessionEnded", detail: ["sessionID": sessionID, "grantID": grant.id])
            }
        }
    }

    /// Status plus reply once sent; marks the reply fetched. Wrong contact → notFound.
    public func fetch(requestID: String, by contactID: String) throws -> (Request, Reply?) {
        let now = clock()
        return try store.db.write { db in
            let request = try requireRequest(db, id: requestID, contactID: contactID)
            guard request.status == .sent, var reply = try Reply.fetchOne(db, key: requestID) else {
                return (request, nil)
            }
            if reply.fetchedAt == nil {
                reply.fetchedAt = now
                try reply.update(db)
                try audit(db, at: now, actor: "peer:\(contactID)", requestID: requestID, kind: "replyFetched")
            }
            return (request, reply)
        }
    }

    // MARK: Owner decisions (admin channel only)

    /// allowOnce → `once` grant bound to this request; allowSession → `session` grant (idle + cap from config);
    /// allowToday → valid until end of local day; allowAlways → permanent until revoked.
    /// Optionally binds a specific local `folderPath` and `aiTool` to both the request and grant.
    /// Records an Approval(stage: .process).
    public func decide(requestID: String, _ decision: Decision, channel: ApprovalChannel,
                       folderPath: String? = nil, aiTool: String? = nil) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            var request = try requireRequest(db, id: requestID)
            let from = request.status
            let event = RequestEvent.decided(decision)
            try request.apply(event)
            guard now < request.expiresAt else { throw CollabError.expired }
            let cleanFolder = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedFolder = (cleanFolder?.isEmpty == false) ? cleanFolder : nil
            let cleanTool = aiTool?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedTool = (cleanTool?.isEmpty == false) ? cleanTool : nil
            if decision != .deny {
                let century: TimeInterval = 100 * 365 * 86_400
                let startOfToday = Calendar.current.startOfDay(for: now)
                let endOfToday = Calendar.current.date(byAdding: .day, value: 1, to: startOfToday) ?? now + 86_400
                let remainingToday = max(60, endOfToday.timeIntervalSince(now))
                let (kind, session, expires, idle): (GrantKind, String, Date, TimeInterval) = switch decision {
                case .allowSession: (.session, request.sessionID, now + config.sessionCap, config.sessionIdle)
                case .allowTemporary: (.temporary, "*", now + config.temporaryGrant, config.temporaryGrant)
                case .allowToday: (.today, "*", endOfToday, remainingToday)
                case .allowAlways: (.always, "*", now + century, century)
                default: (.once, request.sessionID, now + config.approvalTTL, config.approvalTTL)
                }
                request.expiresAt = max(request.expiresAt, now + config.approvalTTL)
                let grant = Grant(id: ulid(at: now), contactID: request.contactID, sessionID: session,
                                  project: request.project, kind: kind,
                                  requestID: kind == .once ? requestID : nil, createdAt: now,
                                  expiresAt: expires, idleTimeout: idle, lastUsedAt: now,
                                  folderPath: normalizedFolder, aiTool: normalizedTool)
                try grant.insert(db)
                request.grantID = grant.id
                if let normalizedFolder { request.folderPath = normalizedFolder }
                if let normalizedTool { request.aiTool = normalizedTool }
                if let tid = request.threadID, var thread = try ConversationThread.fetchOne(db, key: tid) {
                    var resetSession = false
                    if let normalizedFolder, thread.folderPath != normalizedFolder {
                        if thread.folderPath != nil { resetSession = true }
                        thread.folderPath = normalizedFolder
                    }
                    if let normalizedTool, normalizedTool != "manual", thread.aiTool != normalizedTool {
                        if thread.aiTool != nil { resetSession = true }
                        thread.aiTool = normalizedTool
                    }
                    if resetSession {
                        thread.aiSessionID = nil
                        thread.aiSessionSyncedAt = nil
                    }
                    thread.updatedAt = max(thread.updatedAt, now)
                    try thread.update(db)
                }
            }
            try request.update(db)
            try Approval(id: ulid(at: now), requestID: requestID, stage: .process, decision: decision.rawValue,
                         grantID: request.grantID, channel: channel, decidedAt: now).insert(db)
            try auditTransition(db, at: now, actor: "owner", request: request, from: from, event: event,
                                detail: ["channel": channel.rawValue])
            return request
        }
    }

    /// Owner edit of a draftReady/held request: stores a new draft version, status unchanged.
    public func saveDraft(requestID: String, body: String, sources: [SourceRef]) throws -> Draft {
        let now = clock()
        return try store.db.write { db in
            let request = try requireRequest(db, id: requestID)
            guard request.status == .draftReady || request.status == .held else {
                throw CollabError.invalidTransition(from: request.status, event: "saveDraft")
            }
            guard now < request.expiresAt else { throw CollabError.expired }
            guard let previous = try findLatestDraft(db, requestID: requestID) else { throw CollabError.notFound }
            let draft = makeDraft(requestID: requestID, version: previous.version + 1, body: body, sources: sources,
                                  author: .owner, flags: previous.flags, at: now)
            try draft.insert(db)
            try audit(db, at: now, actor: "owner", requestID: requestID, kind: "draftSaved",
                      detail: ["version": String(draft.version), "sha256": draft.sha256])
            return draft
        }
    }

    /// sha256 must equal the latest draft's hash, else staleDraft. Creates Reply(mode: .reviewed) and Approval(stage: .send).
    public func approveSend(requestID: String, sha256: String, channel: ApprovalChannel) throws -> Request {
        try reviewDraft(requestID: requestID, event: .approveSend, channel: channel, expectedHash: sha256)
    }

    public func rejectDraft(requestID: String, channel: ApprovalChannel) throws -> Request {
        try reviewDraft(requestID: requestID, event: .reject, channel: channel, expectedHash: nil)
    }

    /// Sets revokedAt; every non-terminal request using the grant → revoked. Returns those request IDs
    /// (the caller kills their executor processes).
    public func revokeGrant(_ grantID: String) throws -> [String] {
        let now = clock()
        return try store.db.write { db in
            guard var grant = try Grant.fetchOne(db, key: grantID) else { throw CollabError.notFound }
            if grant.revokedAt == nil {
                grant.revokedAt = now
                try grant.update(db)
                try audit(db, at: now, actor: "owner", requestID: grant.requestID, kind: "grantRevoked",
                          detail: ["grantID": grantID])
            }
            let requests = try Request.filter(Column("grant_id") == grantID).filter(Self.nonTerminal)
                .order(Column("created_at"), Column("id")).fetchAll(db)
            return try requests.map {
                try transition(db, request: $0, event: .revoke, at: now, actor: "owner").id
            }
        }
    }

    // MARK: Executor results

    /// Clean, authorized answers go directly to the requester. Other answers await owner review.
    public func deliverDraft(requestID: String, body: String, sources: [SourceRef], author: DraftAuthor,
                             flags: [DraftFlag]) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            var request = try requireRequest(db, id: requestID)
            let draft = makeDraft(requestID: requestID, version: 1, body: body, sources: sources,
                                  author: author, flags: flags, at: now)
            var event = RequestEvent.hold
            var mode = ReplyMode.reviewed
            if let grantID = request.grantID, let grant = try Grant.fetchOne(db, key: grantID) {
                mode = grant.kind == .once ? .reviewed : .sessionAuto
                let resolvedProject: Project?
                if let assignedFolder = request.folderPath, !assignedFolder.isEmpty {
                    if let matching = try Project.filter(Column("path") == assignedFolder).fetchOne(db) {
                        resolvedProject = matching
                    } else {
                        resolvedProject = Project(
                            id: "assigned",
                            name: request.project.isEmpty ? URL(fileURLWithPath: assignedFolder).lastPathComponent : request.project,
                            description: "",
                            path: assignedFolder,
                            excludes: [],
                            exposed: true
                        )
                    }
                } else if let matching = try Project.filter(Column("name") == request.project).fetchOne(db), matching.exposed {
                    resolvedProject = matching
                } else {
                    resolvedProject = nil
                }
                if Policy.isActive(grant, at: now),
                   let project = resolvedProject,
                   try Contact.fetchOne(db, key: request.contactID)?.status == .active,
                   (!safetyHoldEnabled || Policy.canAutoSend(draft, grant: grant, project: project)) {
                    event = .autoSent
                }
            }
            let from = request.status
            try request.apply(event)
            try draft.insert(db)
            if event == .autoSent {
                try insertReply(db, draft: draft, mode: mode, at: now)
            } else {
                request.expiresAt = now + config.approvalTTL
            }
            try request.update(db)
            try auditTransition(db, at: now, actor: author.rawValue, request: request, from: from, event: event,
                                detail: ["sha256": draft.sha256])
            return request
        }
    }

    public func executorFailed(requestID: String, message: String) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            let request = try requireRequest(db, id: requestID)
            // Executor diagnostics can contain private output. Audit the failure without storing the message.
            return try transition(db, request: request, event: .executorFailed, at: now, actor: "executor")
        }
    }

    /// Reassigns the local folder and/or AI tool on an in-progress incoming request (e.g. when a chosen CLI
    /// is not logged in or hung and the owner switches to another local AI tool to retry).
    /// If the request uses a recurring grant (`today`/`temporary`/`always`), updates that grant too so
    /// future auto-replies don't keep failing on the same broken tool.
    public func reassignProcessing(requestID: String, folderPath: String?, aiTool: String?) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            var request = try requireRequest(db, id: requestID)
            guard request.status == .processing else {
                throw CollabError.invalidTransition(from: request.status, event: "reassignProcessing")
            }
            if let folder = folderPath?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty {
                request.folderPath = folder
            }
            if let tool = aiTool?.trimmingCharacters(in: .whitespacesAndNewlines), !tool.isEmpty {
                request.aiTool = tool
            }
            try request.update(db)

            if let grantID = request.grantID, var grant = try Grant.fetchOne(db, key: grantID),
               grant.revokedAt == nil, grant.kind != .once {
                if let folder = request.folderPath, !folder.isEmpty { grant.folderPath = folder }
                if let tool = request.aiTool, !tool.isEmpty { grant.aiTool = tool }
                try grant.update(db)
            }
            if let tid = request.threadID, var thread = try ConversationThread.fetchOne(db, key: tid) {
                if let folder = request.folderPath, !folder.isEmpty, thread.folderPath != folder {
                    thread.folderPath = folder
                    thread.aiSessionID = nil
                    thread.aiSessionSyncedAt = nil
                }
                if let tool = request.aiTool, !tool.isEmpty, tool != "manual", thread.aiTool != tool {
                    thread.aiTool = tool
                    thread.aiSessionID = nil
                    thread.aiSessionSyncedAt = nil
                }
                thread.updatedAt = max(thread.updatedAt, now)
                try thread.update(db)
            }
            try audit(db, at: now, actor: "owner", requestID: requestID, kind: "reassigned", detail: [
                "folderPath": request.folderPath ?? "",
                "aiTool": request.aiTool ?? "",
            ])
            return request
        }
    }

    // MARK: Housekeeping

    /// awaitingApproval / draftReady / held with expiresAt <= now → expired. Returns expired IDs.
    public func expireDue() throws -> [String] {
        let now = clock()
        return try store.db.write { db in
            let reviewStatuses: [RequestStatus] = [.awaitingApproval, .draftReady, .held]
            let incomingReview = Column("direction") == Direction.incoming.rawValue && reviewStatuses.map(\.rawValue).contains(Column("status"))
            let outgoing = Column("direction") == Direction.outgoing.rawValue && Self.nonTerminal
            let due = try Request.filter(incomingReview || outgoing)
                .filter(Column("expires_at") <= now.timeIntervalSinceReferenceDate)
                .order(Column("expires_at"), Column("id")).fetchAll(db)
            return try due.map {
                if $0.direction == .outgoing {
                    var request = $0
                    request.status = try StateMachine.apply(outgoing: .expired, to: request)
                    try request.update(db)
                    try audit(db, at: now, actor: "system", requestID: request.id, kind: "timeout")
                    return request.id
                }
                return try transition(db, request: $0, event: .timeout, at: now, actor: "system").id
            }
        }
    }

    // MARK: Queries

    public func request(_ id: String) throws -> Request {
        try store.db.read { db in
            guard let request = try Request.fetchOne(db, key: id) else { throw CollabError.notFound }
            return request
        }
    }

    public func requests(direction: Direction?, status: RequestStatus?) throws -> [Request] {
        try store.db.read { db in
            var query = Request.order(Column("created_at").desc, Column("id").desc)
            if let direction { query = query.filter(Column("direction") == direction.rawValue) }
            if let status { query = query.filter(Column("status") == status.rawValue) }
            return try query.fetchAll(db)
        }
    }

    public func latestDraft(requestID: String) throws -> Draft? {
        try store.db.read { try findLatestDraft($0, requestID: requestID) }
    }

    /// Not revoked, not past cap, not idle-expired.
    public func activeGrants() throws -> [Grant] {
        let now = clock()
        return try store.db.read { db in
            try Grant.filter(Column("revoked_at") == nil)
                .order(Column("created_at").desc, Column("rowid").desc)
                .fetchAll(db).filter { Policy.isActive($0, at: now) }
        }
    }

    public func events(requestID: String?) throws -> [AuditEvent] {
        try store.db.read { db in
            let query = AuditEvent.order(Column("id"))
            if let requestID { return try query.filter(Column("request_id") == requestID).fetchAll(db) }
            return try query.fetchAll(db)
        }
    }

    /// True if `contactID` has an incoming request in `threadID` that the owner previously approved (or answered)
    /// within `within` seconds, with no newer `deny` in the thread or newer grant revocation for this contact.
    public func hasApprovedIncoming(contactID: String, threadID: String, within: TimeInterval = 8 * 3600) throws -> Bool {
        let cleanThreadID = threadID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanThreadID.isEmpty else { return false }
        let cutoff = clock().addingTimeInterval(-within).timeIntervalSinceReferenceDate
        return try store.db.read { db in
            guard let lastApprovedAt = try Double.fetchOne(db, sql: """
                SELECT MAX(COALESCE(approvals.decided_at, requests.created_at))
                FROM requests
                LEFT JOIN approvals
                  ON approvals.request_id = requests.id
                 AND approvals.stage = 'process'
                WHERE requests.direction = 'in'
                  AND requests.contact_id = ?
                  AND requests.thread_id = ?
                  AND (requests.status = 'sent' OR (approvals.id IS NOT NULL AND approvals.decision != 'deny'))
                """, arguments: [contactID, cleanThreadID]),
                lastApprovedAt >= cutoff
            else {
                return false
            }
            if let deniedAt = try Double.fetchOne(db, sql: """
                SELECT MAX(approvals.decided_at)
                FROM approvals
                JOIN requests ON requests.id = approvals.request_id
                WHERE requests.direction = 'in'
                  AND requests.contact_id = ?
                  AND requests.thread_id = ?
                  AND approvals.stage = 'process'
                  AND approvals.decision = 'deny'
                """, arguments: [contactID, cleanThreadID]),
               deniedAt >= lastApprovedAt {
                return false
            }
            if let revokedAt = try Double.fetchOne(db, sql: """
                SELECT MAX(revoked_at)
                FROM grants
                WHERE contact_id = ? AND revoked_at IS NOT NULL
                """, arguments: [contactID]),
               revokedAt >= lastApprovedAt {
                return false
            }
            return true
        }
    }

    // MARK: Transaction helpers

    private static var nonTerminal: SQLExpression {
        RequestStatus.allCases.filter { !$0.isTerminal }.map(\.rawValue).contains(Column("status"))
    }

    private func reviewDraft(requestID: String, event: RequestEvent, channel: ApprovalChannel,
                             expectedHash: String?) throws -> Request {
        let now = clock()
        return try store.db.write { db in
            var request = try requireRequest(db, id: requestID)
            let from = request.status
            try request.apply(event)
            guard now < request.expiresAt else { throw CollabError.expired }
            guard let draft = try findLatestDraft(db, requestID: requestID) else { throw CollabError.notFound }
            if let expectedHash {
                guard expectedHash == draft.sha256 else { throw CollabError.staleDraft }
                try insertReply(db, draft: draft, mode: .reviewed, at: now)
            }
            try Approval(id: ulid(at: now), requestID: requestID, stage: .send,
                         decision: expectedHash == nil ? "reject" : "approve", grantID: request.grantID,
                         contentSHA256: draft.sha256, channel: channel, decidedAt: now).insert(db)
            try request.update(db)
            try auditTransition(db, at: now, actor: "owner", request: request, from: from, event: event,
                                detail: ["channel": channel.rawValue, "sha256": draft.sha256])
            return request
        }
    }
}

private extension Request {
    mutating func apply(_ event: RequestEvent) throws {
        status = try StateMachine.apply(event, to: status)
    }
}

private func requireRequest(_ db: Database, id: String, contactID: String? = nil) throws -> Request {
    guard let request = try Request.fetchOne(db, key: id), request.direction == .incoming,
          contactID == nil || request.contactID == contactID else { throw CollabError.notFound }
    return request
}

private func findLatestDraft(_ db: Database, requestID: String) throws -> Draft? {
    try Draft.filter(Column("request_id") == requestID).order(Column("version").desc).fetchOne(db)
}

private func makeDraft(requestID: String, version: Int, body: String, sources: [SourceRef], author: DraftAuthor,
                       flags: [DraftFlag], at now: Date) -> Draft {
    Draft(id: ulid(at: now), requestID: requestID, version: version, body: body, sources: sources,
          sha256: Draft.hash(body: body, sources: sources), author: author, flags: flags)
}

private func grantUses(_ db: Database, grantID: String, since: Date) throws -> Int {
    // An owner-approved request starts using the grant at approval, even if it waited in the inbox.
    try Int.fetchOne(db, sql: """
        SELECT COUNT(*)
        FROM requests
        LEFT JOIN approvals ON approvals.request_id = requests.id AND approvals.stage = 'process'
            AND approvals.grant_id = requests.grant_id
        WHERE requests.direction = 'in' AND requests.grant_id = ? AND COALESCE(approvals.decided_at, requests.created_at) > ?
        """, arguments: [grantID, since.timeIntervalSinceReferenceDate]) ?? 0
}

private func insertReply(_ db: Database, draft: Draft, mode: ReplyMode, at now: Date) throws {
    try Reply(requestID: draft.requestID, body: draft.body, sources: draft.sources, sha256: draft.sha256,
              mode: mode, sentAt: now).insert(db)
}

private func transition(_ db: Database, request: Request, event: RequestEvent, at now: Date,
                        actor: String) throws -> Request {
    var updated = request
    try updated.apply(event)
    try updated.update(db)
    try auditTransition(db, at: now, actor: actor, request: updated, from: request.status, event: event)
    return updated
}

private func auditTransition(_ db: Database, at now: Date, actor: String, request: Request, from: RequestStatus,
                             event: RequestEvent, detail: [String: String] = [:]) throws {
    var detail = detail
    detail["from"] = from.rawValue
    detail["to"] = request.status.rawValue
    detail["grantID"] = request.grantID
    try audit(db, at: now, actor: actor, requestID: request.id, kind: event.name, detail: detail)
}

func audit(_ db: Database, at now: Date, actor: String, requestID: String? = nil, kind: String,
           detail: [String: String] = [:]) throws {
    try AuditEvent(at: now, actor: actor, requestID: requestID, kind: kind, detail: detail).insert(db)
}
