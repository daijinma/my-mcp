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

    // MARK: Outgoing (I ask a friend)

    /// status .queued, expiresAt = now + CoreConfig.outgoingTTL. Contact must be active (notPaired).
    public func createOutgoing(contactID: String, sessionID: String, project: String, question: String) throws -> Request {
        try store.db.write { db in
            guard try Contact.fetchOne(db, key: contactID)?.status == .active else { throw CollabError.notPaired }
            guard question.utf8.count <= config.maxQuestionBytes else { throw CollabError.payloadTooLarge }
            let now = clock()
            var request = Request(id: ulid(at: now), direction: .outgoing, contactID: contactID, sessionID: sessionID,
                                  project: project, question: question, status: .queued, createdAt: now, expiresAt: now + CoreConfig.outgoingTTL)
            if try Bool.fetchOne(db, sql: "SELECT announce FROM topics WHERE contact_id = ?", arguments: [contactID]) == true {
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
    /// "新话题" with this friend: later answers no longer see earlier exchanges, and my next ask tells the friend
    /// so their side starts fresh too.
    public func startNewTopic(contactID: String) throws {
        let now = clock()
        try store.db.write { db in
            try setTopicStart(db, contactID: contactID, at: now, announce: true)
            try audit(db, at: now, actor: "owner", kind: "topicStarted", detail: ["contactID": contactID])
        }
    }

    /// Topic boundary per friend (contact ID → start), for the conversation divider.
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

    /// The conversation with this friend before `requestID`: answered exchanges in both directions, any project,
    /// since the current topic started; oldest first, at most `limit`. Gives the answering AI the context so far.
    public func history(contactID: String, before requestID: String, limit: Int = 10) throws -> [LocalAPI.HistoryItem] {
        let current = try request(requestID)
        let start = try topicStarts()[contactID] ?? .distantPast
        let earlier = try requests(direction: nil, status: .sent).filter { r in
            r.contactID == contactID && r.id != requestID && r.createdAt >= start && r.createdAt <= current.createdAt
        }.prefix(limit)   // requests() is newest first
        return try earlier.reversed().compactMap { r in
            try outgoingReply(r.id).map {
                LocalAPI.HistoryItem(question: r.question, answer: $0.body, askedByMe: r.direction == .outgoing)
            }
        }
    }
}
