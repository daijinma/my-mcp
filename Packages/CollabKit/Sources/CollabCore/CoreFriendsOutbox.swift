import CryptoKit
import Foundation
import GRDB

// Revision 1.1 friends, requests and replies (docs/design.md §0).

extension CoreConfig {
    public static let outgoingTTL: TimeInterval = 24 * 3600
}

extension Core {
    // MARK: Friends
    // Tokens: each side issues the token the OTHER side uses to call it. Core stores only SHA-256 hashes of tokens it issued.
    // Tokens we hold for calling peers live in the Node's SecretStore, never in Core/SQLite.

    /// Someone asked to be my friend. Creates Contact(status: .pending, nodeID: fingerprint). If a contact with this
    /// fingerprint already exists and is active, returns it unchanged (idempotent re-add). Blocked → notPaired.
    public func receiveFriendRequest(name: String, address: String, fingerprint: String) throws -> Contact {
        try receiveFriendRequest(name: name, address: address, fingerprint: fingerprint, stage: { _ in })
    }

    package func receiveFriendRequest(name: String, address: String, fingerprint: String,
                                      stage: @Sendable (Contact) throws -> Void) throws -> Contact {
        try store.db.write { db in
            if let existing = try Contact.filter(Column("node_id") == fingerprint).fetchOne(db) {
                guard existing.status != .blocked else { throw CollabError.notPaired }
                try stage(existing)
                return existing
            }
            let contact = Contact(id: ulid(at: clock()), nodeID: fingerprint, name: name, address: address, status: .pending)
            try contact.insert(db)
            try audit(db, at: clock(), actor: "peer", kind: "friendRequested", detail: ["contactID": contact.id])
            try stage(contact)
            return contact
        }
    }

    /// Owner accepts (GUI only). pending → active. Returns a fresh random token (32 bytes, base64url) the friend will use
    /// to call me; only its hash is stored.
    public func acceptFriend(_ contactID: String) throws -> String {
        try acceptFriend(contactID, stageToken: { _ in })
    }

    /// Keep acceptance retryable if the delivery token cannot be staged in the caller's SecretStore.
    package func acceptFriend(_ contactID: String, stageToken: @Sendable (String) throws -> Void) throws -> String {
        try store.db.write { db in
            guard var contact = try Contact.fetchOne(db, key: contactID), contact.status == .pending else { throw CollabError.notPaired }
            contact.status = .active
            try contact.update(db)
            try audit(db, at: clock(), actor: "owner", kind: "friendAccepted", detail: ["contactID": contactID])
            let token = try issueToken(db, contactID: contactID)
            try stageToken(token)
            return token
        }
    }

    /// Owner rejects (GUI only) or cancels an own `requested` entry: deletes the contact row (they may ask again later).
    public func removeFriend(_ contactID: String) throws {
        try store.db.write { db in
            guard let contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            guard [.pending, .requested].contains(contact.status) else { throw CollabError.notPaired }
            try contact.delete(db)
            try audit(db, at: clock(), actor: "owner", kind: "friendRemoved", detail: ["contactID": contactID])
        }
    }

    /// Removes a contact of any status along with its dependent threads, requests, drafts, replies, and grants.
    /// Returns non-terminal incoming request IDs so the caller can terminate any running auto-reply subprocesses.
    @discardableResult
    public func deleteContact(_ contactID: String) throws -> [String] {
        let now = clock()
        return try store.db.write { db in
            guard let contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            let revokedIDs = try removeContactData(db, contact: contact)
            try audit(db, at: now, actor: "owner", kind: "contactDeleted",
                      detail: ["contactID": contactID, "nodeID": contact.nodeID])
            return revokedIDs
        }
    }

    /// Blocks a contact: invalidates inbound bearer tokens, revokes all active grants and non-terminal incoming
    /// requests, and keeps a `.blocked` row so future friend requests from this fingerprint are rejected.
    @discardableResult
    public func blockContact(_ contactID: String) throws -> [String] {
        let now = clock()
        return try store.db.write { db in
            guard var contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            if contact.status != .blocked {
                contact.status = .blocked
                try contact.update(db)
            }
            try db.execute(sql: "UPDATE contacts SET inbound_token_hash = NULL WHERE id = ?", arguments: [contactID])
            try db.execute(
                sql: "UPDATE grants SET revoked_at = ? WHERE contact_id = ? AND revoked_at IS NULL",
                arguments: [now.timeIntervalSinceReferenceDate, contactID]
            )
            let pendingIncoming = try Request
                .filter(Column("contact_id") == contactID && Column("direction") == Direction.incoming.rawValue)
                .filter(RequestStatus.allCases.filter { !$0.isTerminal }.map(\.rawValue).contains(Column("status")))
                .order(Column("created_at"), Column("id"))
                .fetchAll(db)
            var revokedIDs: [String] = []
            for var req in pendingIncoming {
                let from = req.status
                req.status = try StateMachine.apply(.revoke, to: from)
                try req.update(db)
                try audit(db, at: now, actor: "owner", requestID: req.id, kind: RequestEvent.revoke.name,
                          detail: ["from": from.rawValue, "to": req.status.rawValue])
                revokedIDs.append(req.id)
            }
            try audit(db, at: now, actor: "owner", kind: "contactBlocked",
                      detail: ["contactID": contactID, "nodeID": contact.nodeID])
            return revokedIDs
        }
    }

    /// Unblocks a previously blocked contact by removing the blocked record and its stale history so they can pair again.
    public func unblockContact(_ contactID: String) throws {
        let now = clock()
        try store.db.write { db in
            guard let contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            guard contact.status == .blocked else { throw CollabError.notPaired }
            _ = try removeContactData(db, contact: contact)
            try audit(db, at: now, actor: "owner", kind: "contactUnblocked",
                      detail: ["contactID": contactID, "nodeID": contact.nodeID])
        }
    }

    private func removeContactData(_ db: Database, contact: Contact) throws -> [String] {
        let nonTerminalStatuses = RequestStatus.allCases.filter { !$0.isTerminal }.map(\.rawValue)
        let activeIncoming = try Request
            .filter(Column("contact_id") == contact.id && Column("direction") == Direction.incoming.rawValue)
            .filter(nonTerminalStatuses.contains(Column("status")))
            .order(Column("created_at"), Column("id"))
            .fetchAll(db)
        let revokedIDs = activeIncoming.map(\.id)

        // Break circular FK between `requests.grant_id` and `grants.request_id` before deleting.
        try db.execute(sql: "UPDATE requests SET grant_id = NULL WHERE contact_id = ?", arguments: [contact.id])
        try db.execute(sql: "UPDATE grants SET request_id = NULL WHERE contact_id = ?", arguments: [contact.id])
        try db.execute(
            sql: "UPDATE approvals SET grant_id = NULL WHERE grant_id IN (SELECT id FROM grants WHERE contact_id = ?)",
            arguments: [contact.id]
        )
        try db.execute(
            sql: "DELETE FROM drafts WHERE request_id IN (SELECT id FROM requests WHERE contact_id = ?)",
            arguments: [contact.id]
        )
        try db.execute(
            sql: "DELETE FROM replies WHERE request_id IN (SELECT id FROM requests WHERE contact_id = ?)",
            arguments: [contact.id]
        )
        try db.execute(sql: "DELETE FROM grants WHERE contact_id = ?", arguments: [contact.id])
        try db.execute(sql: "DELETE FROM requests WHERE contact_id = ?", arguments: [contact.id])
        try db.execute(sql: "DELETE FROM topics WHERE contact_id = ?", arguments: [contact.id])
        try db.execute(sql: "DELETE FROM threads WHERE contact_id = ?", arguments: [contact.id])
        try contact.delete(db)
        return revokedIDs
    }

    /// I am adding someone. Creates Contact(status: .requested) and returns the token THEY will use to call me
    /// (hash stored). Existing contact with this fingerprint → returns it with a rotated token.
    public func addRequestedFriend(name: String, address: String, fingerprint: String) throws -> (Contact, String) {
        try addRequestedFriend(name: name, address: address, fingerprint: fingerprint, stage: { _, _ in })
    }

    package func addRequestedFriend(name: String, address: String, fingerprint: String,
                                     stage: @Sendable (Contact, String) throws -> Void) throws -> (Contact, String) {
        try store.db.write { db in
            let contact: Contact
            if let existing = try Contact.filter(Column("node_id") == fingerprint).fetchOne(db) {
                guard existing.status != .blocked else { throw CollabError.notPaired }
                contact = existing
            } else {
                contact = Contact(id: ulid(at: clock()), nodeID: fingerprint, name: name, address: address, status: .requested)
                try contact.insert(db)
            }
            try audit(db, at: clock(), actor: "owner", kind: "friendAdded", detail: ["contactID": contact.id])
            let token = try issueToken(db, contactID: contact.id)
            try stage(contact, token)
            return (contact, token)
        }
    }

    /// They accepted my request. requested → active.
    public func markFriendActive(_ contactID: String) throws {
        try store.db.write { db in
            guard var contact = try Contact.fetchOne(db, key: contactID), contact.status == .requested else { throw CollabError.notPaired }
            contact.status = .active
            try contact.update(db)
            try audit(db, at: clock(), actor: "peer", kind: "friendActivated", detail: ["contactID": contactID])
        }
    }

    /// Bearer-token check for the peer server. Active contacts only.
    public func authenticate(token: String) throws -> Contact? {
        try store.db.read { db in
            try Contact.filter(Column("status") == ContactStatus.active.rawValue && Column("inbound_token_hash") == tokenHash(token)).fetchOne(db)
        }
    }

    /// Peer reachability / directory refresh (address may change after DHCP).
    public func updatePeer(_ contactID: String, address: String?, directory: [DirectoryEntry]?, seenAt: Date?) throws {
        try store.db.write { db in
            guard var contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            if let address { contact.address = address }
            if let directory { contact.directory = directory }
            if let seenAt { contact.lastSeenAt = seenAt }
            try contact.update(db)
            try audit(db, at: clock(), actor: "system", kind: "peerUpdated", detail: ["contactID": contactID])
        }
    }

    /// Owner sets or clears a local remark (nickname) for a friend. Empty / nil restores the peer's original name.
    @discardableResult
    public func setContactAlias(_ contactID: String, alias: String?) throws -> Contact {
        let now = clock()
        return try store.db.write { db in
            guard var contact = try Contact.fetchOne(db, key: contactID) else { throw CollabError.notFound }
            let cleaned = (alias?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines).first ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            contact.alias = cleaned.isEmpty ? nil : String(cleaned.prefix(40))
            try contact.update(db)
            try audit(db, at: now, actor: "owner", kind: "contactAliasUpdated",
                      detail: ["contactID": contactID, "alias": contact.alias ?? ""])
            return contact
        }
    }

    // MARK: Outgoing (I ask a friend)

    /// status .queued, expiresAt = now + CoreConfig.outgoingTTL. Contact must be active (notPaired).
    public func createOutgoing(contactID: String, sessionID: String, project: String, question: String,
                               threadID: String? = nil, threadTitle: String? = nil) throws -> Request {
        try store.db.write { db in
            guard try Contact.fetchOne(db, key: contactID)?.status == .active else { throw CollabError.notPaired }
            guard question.utf8.count <= config.maxQuestionBytes else { throw CollabError.payloadTooLarge }
            let now = clock()
            let announcedNewTopic = try Bool.fetchOne(db, sql: "SELECT announce FROM topics WHERE contact_id = ?", arguments: [contactID]) == true
            let thread = try resolveThread(
                db, contactID: contactID, requestedThreadID: threadID, title: threadTitle,
                project: project, question: question, forceNew: false, at: now
            )
            var request = Request(id: ulid(at: now), direction: .outgoing, contactID: contactID, sessionID: sessionID,
                                  project: project, question: question, status: .queued, createdAt: now,
                                  expiresAt: now + CoreConfig.outgoingTTL, threadID: thread.id)
            if announcedNewTopic {
                request.newTopic = true
                try db.execute(sql: "UPDATE topics SET announce = 0 WHERE contact_id = ?", arguments: [contactID])
            }
            try request.insert(db)
            try audit(db, at: now, actor: "owner", requestID: request.id, kind: "queued")
            return request
        }
    }

    /// Peer accepted the submission. Stores remoteID and mirrors the peer's status.
    public func markSubmitted(_ requestID: String, remoteID: String, status: RequestStatus) throws {
        try mirror(requestID, remoteID: remoteID, status: status, reply: nil)
    }

    package func markSubmitted(_ requestID: String, remoteID: String, status: RequestStatus, reply: Reply?) throws {
        try mirror(requestID, remoteID: remoteID, status: status, reply: reply)
    }

    /// Mirror the peer's status. With `reply` (status .sent) store it in `replies` under the local request ID.
    /// Terminal outgoing requests are not updated again.
    public func updateOutgoing(_ requestID: String, status: RequestStatus, reply: Reply?) throws {
        try mirror(requestID, remoteID: nil, status: status, reply: reply)
    }

    /// Locally stored reply for an incoming or outgoing request. Reading it leaves fetchedAt unchanged.
    public func outgoingReply(_ requestID: String) throws -> Reply? {
        try store.db.read { try Reply.fetchOne($0, key: requestID) }
    }

    // MARK: Answering (my AI or me replies to an allowed incoming request)

    /// Incoming requests in `.processing` (owner allowed, not yet answered), oldest first.
    public func allowedIncoming() throws -> [Request] {
        try store.db.read { db in
            try Request.filter(Column("direction") == Direction.incoming.rawValue && Column("status") == RequestStatus.processing.rawValue)
                .order(Column("created_at"), Column("rowid")).fetchAll(db)
        }
    }

    /// Entry point for MCP/CLI `reply` and the GUI's typed reply. Runs SecretScan on the answer, then deliverDraft:
    /// clean + in-scope → sent; else held.
    public func answer(requestID: String, body: String, sources: [SourceRef], author: DraftAuthor) throws -> Request {
        try deliverDraft(requestID: requestID, body: body, sources: sources, author: author,
                         flags: SecretScan.scan(([body] + sources.map(\.path)).joined(separator: "\n")))
    }

    private func mirror(_ id: String, remoteID: String?, status: RequestStatus, reply: Reply?) throws {
        try store.db.write { db in
            guard var request = try Request.fetchOne(db, key: id), request.direction == .outgoing else { throw CollabError.notFound }
            guard !request.status.isTerminal else { return }
            if let remoteID { request.remoteID = remoteID }
            request.status = try StateMachine.apply(outgoing: status, to: request)
            if status == .sent, var reply {
                reply.requestID = id
                try reply.insert(db)
            }
            try request.update(db)
            try audit(db, at: clock(), actor: "system", requestID: id, kind: "outgoingUpdated",
                      detail: ["status": request.status.rawValue])
        }
    }
}

private func tokenHash(_ token: String) -> String {
    SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func issueToken(_ db: Database, contactID: String) throws -> String {
    let token = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    try db.execute(sql: "UPDATE contacts SET inbound_token_hash = ? WHERE id = ?", arguments: [tokenHash(token), contactID])
    return token
}

extension Core {
    // MARK: Persistent Conversation Threads (v1.4)

    /// Creates a new persistent consultation thread with a friend under a fixed `id` shared across both peers.
    @discardableResult
    public func createThread(contactID: String, title: String = "", project: String = "", id: String? = nil) throws -> ConversationThread {
        let now = clock()
        return try store.db.write { db in
            guard try Contact.fetchOne(db, key: contactID)?.status == .active else { throw CollabError.notPaired }
            let threadID = (id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? UUID().uuidString.lowercased()
            let cleanTitle = Self.normalizeTitle(title)
            let thread = ConversationThread(
                id: threadID, contactID: contactID, title: cleanTitle, project: project,
                status: .active, createdAt: now, updatedAt: now
            )
            try thread.insert(db)
            try audit(db, at: now, actor: "owner", kind: "threadCreated",
                      detail: ["contactID": contactID, "threadID": thread.id])
            return thread
        }
    }

    public func threads(contactID: String? = nil, includeArchived: Bool = false) throws -> [ConversationThread] {
        try store.db.read { db in
            var query = ConversationThread.order(Column("updated_at").desc, Column("rowid").desc)
            if let contactID { query = query.filter(Column("contact_id") == contactID) }
            if !includeArchived { query = query.filter(Column("status") == ThreadStatus.active.rawValue) }
            return try query.fetchAll(db)
        }
    }

    public func thread(_ id: String) throws -> ConversationThread {
        try store.db.read { db in
            guard let found = try ConversationThread.fetchOne(db, key: id) else { throw CollabError.notFound }
            return found
        }
    }

    public func renameThread(_ id: String, title: String) throws -> ConversationThread {
        let now = clock()
        return try store.db.write { db in
            guard var thread = try ConversationThread.fetchOne(db, key: id) else { throw CollabError.notFound }
            thread.title = Self.normalizeTitle(title)
            thread.updatedAt = max(thread.updatedAt, now)
            try thread.update(db)
            try audit(db, at: now, actor: "owner", kind: "threadRenamed",
                      detail: ["threadID": id, "title": thread.title])
            return thread
        }
    }

    /// Binds or updates the native local AI CLI session for a thread after a successful turn.
    public func updateThreadSession(threadID: String, folderPath: String?, aiTool: String?,
                                    aiSessionID: String?, syncedAt: Date?) throws {
        let now = clock()
        try store.db.write { db in
            guard var thread = try ConversationThread.fetchOne(db, key: threadID) else { return }
            if let folderPath, !folderPath.isEmpty { thread.folderPath = folderPath }
            if let aiTool, !aiTool.isEmpty { thread.aiTool = aiTool }
            thread.aiSessionID = aiSessionID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? aiSessionID : nil
            thread.aiSessionSyncedAt = thread.aiSessionID == nil ? nil : syncedAt
            thread.updatedAt = max(thread.updatedAt, now)
            try thread.update(db)
            try audit(db, at: now, actor: "executor", kind: "threadSessionUpdated",
                      detail: ["threadID": threadID, "aiTool": thread.aiTool ?? "", "hasSession": thread.aiSessionID != nil ? "1" : "0"])
        }
    }

    /// Clears the bound local AI CLI session so the next turn starts a fresh CLI session seeded with thread history.
    public func resetThreadSession(_ id: String) throws {
        let now = clock()
        try store.db.write { db in
            guard var thread = try ConversationThread.fetchOne(db, key: id) else { throw CollabError.notFound }
            thread.aiSessionID = nil
            thread.aiSessionSyncedAt = nil
            try thread.update(db)
            try audit(db, at: now, actor: "owner", kind: "threadSessionReset", detail: ["threadID": id])
        }
    }

    public func archiveThread(_ id: String, archived: Bool = true) throws {
        let now = clock()
        try store.db.write { db in
            guard var thread = try ConversationThread.fetchOne(db, key: id) else { throw CollabError.notFound }
            thread.status = archived ? .archived : .active
            try thread.update(db)
            try audit(db, at: now, actor: "owner", kind: archived ? "threadArchived" : "threadUnarchived",
                      detail: ["threadID": id])
        }
    }

    /// "新话题" with this friend: creates a new thread and marks `topics` so older peers also start fresh on the next ask.
    public func startNewTopic(contactID: String) throws {
        let now = clock()
        try store.db.write { db in
            try setTopicStart(db, contactID: contactID, at: now, announce: true)
            let thread = ConversationThread(
                id: UUID().uuidString.lowercased(), contactID: contactID, title: "", project: "",
                status: .active, createdAt: now, updatedAt: now
            )
            try thread.insert(db)
            try audit(db, at: now, actor: "owner", kind: "topicStarted",
                      detail: ["contactID": contactID, "threadID": thread.id])
        }
    }

    /// Topic boundary per friend (contact ID → start), for backward compatibility.
    public func topicStarts() throws -> [String: Date] {
        try store.db.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT contact_id, started_at FROM topics").map {
                (($0["contact_id"] as String), Date(timeIntervalSinceReferenceDate: $0["started_at"]))
            })
        }
    }

    func setTopicStart(_ db: Database, contactID: String, at date: Date, announce: Bool) throws {
        try db.execute(sql: """
            INSERT INTO topics (contact_id, started_at, announce) VALUES (?, ?, ?)
            ON CONFLICT(contact_id) DO UPDATE SET started_at = excluded.started_at, announce = excluded.announce
            """, arguments: [contactID, date.timeIntervalSinceReferenceDate, announce])
    }

    func resolveThread(_ db: Database, contactID: String, requestedThreadID: String?, title: String?,
                       project: String, question: String, forceNew: Bool, at now: Date) throws -> ConversationThread {
        let requested = requestedThreadID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedTitle = Self.deriveTitle(explicit: title, question: question)
        if let tid = requested, !tid.isEmpty {
            if var existing = try ConversationThread.fetchOne(db, key: tid), existing.contactID == contactID {
                if existing.title.isEmpty && !derivedTitle.isEmpty { existing.title = derivedTitle }
                if existing.project.isEmpty && !project.isEmpty { existing.project = project }
                if existing.status == .archived { existing.status = .active }
                existing.updatedAt = max(existing.updatedAt, now)
                try existing.update(db)
                return existing
            }
            let created = ConversationThread(
                id: tid, contactID: contactID, title: derivedTitle, project: project,
                status: .active, createdAt: now, updatedAt: now
            )
            try created.insert(db)
            return created
        }

        if !forceNew,
           var latest = try ConversationThread
            .filter(Column("contact_id") == contactID && Column("status") == ThreadStatus.active.rawValue)
            .order(Column("updated_at").desc, Column("rowid").desc)
            .fetchOne(db) {
            if latest.title.isEmpty && !derivedTitle.isEmpty { latest.title = derivedTitle }
            if latest.project.isEmpty && !project.isEmpty { latest.project = project }
            latest.updatedAt = max(latest.updatedAt, now)
            try latest.update(db)
            return latest
        }

        let created = ConversationThread(
            id: UUID().uuidString.lowercased(), contactID: contactID, title: derivedTitle, project: project,
            status: .active, createdAt: now, updatedAt: now
        )
        try created.insert(db)
        return created
    }

    private static func normalizeTitle(_ raw: String) -> String {
        let singleLine = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first ?? ""
        return String(singleLine.prefix(40))
    }

    private static func deriveTitle(explicit: String?, question: String) -> String {
        if let explicit {
            let clean = normalizeTitle(explicit)
            if !clean.isEmpty { return clean }
        }
        let firstLine = question.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        return String(firstLine.prefix(28))
    }

    /// Answered exchanges in the same conversation thread before `requestID`; oldest first, at most `limit`.
    /// When `after` is supplied, only returns exchanges created strictly after `after` (delta since last AI session sync).
    public func history(contactID: String, before requestID: String, limit: Int = 20, after: Date? = nil) throws -> [LocalAPI.HistoryItem] {
        let current = try request(requestID)
        let start = try topicStarts()[contactID] ?? .distantPast
        let earlier = try requests(direction: nil, status: .sent).filter { r in
            guard r.contactID == contactID, r.id != requestID, r.createdAt <= current.createdAt else { return false }
            if let after, r.createdAt <= after { return false }
            if let tid = current.threadID {
                return r.threadID == tid
            }
            return r.threadID == nil && r.createdAt >= start
        }.prefix(limit)   // requests() is newest first
        return try earlier.reversed().compactMap { r in
            try outgoingReply(r.id).map {
                LocalAPI.HistoryItem(question: r.question, answer: $0.body, askedByMe: r.direction == .outgoing)
            }
        }
    }
}
