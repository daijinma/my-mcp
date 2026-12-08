import Foundation

// Revision 1.1 additions (docs/design.md §0). Signatures frozen; bodies are Phase 2 work.

extension CoreConfig {
    public static let outgoingTTL: TimeInterval = 24 * 3600
}

extension Core {
    // MARK: Friends
    // Tokens: each side issues the token the OTHER side uses to call it. Core stores only SHA-256 hashes of tokens it issued.
    // Tokens we hold for calling peers live in the Node's SecretStore, never in Core/SQLite.

    /// Someone asked to be my friend. Creates Contact(status: .pending, nodeID: fingerprint). If a contact with this
    /// fingerprint already exists and is active, returns it unchanged (idempotent re-add). Blocked → notPaired.
    public func receiveFriendRequest(name: String, address: String, fingerprint: String) throws -> Contact { fatalError("TODO(phase2)") }

    /// Owner accepts (GUI only). pending → active. Returns a fresh random token (32 bytes, base64url) the friend will use
    /// to call me; only its hash is stored.
    public func acceptFriend(_ contactID: String) throws -> String { fatalError("TODO(phase2)") }

    /// Owner rejects (GUI only) or cancels an own `requested` entry: deletes the contact row (they may ask again later).
    public func removeFriend(_ contactID: String) throws { fatalError("TODO(phase2)") }

    /// I am adding someone. Creates Contact(status: .requested) and returns the token THEY will use to call me
    /// (hash stored). Existing contact with this fingerprint → returns it with a rotated token.
    public func addRequestedFriend(name: String, address: String, fingerprint: String) throws -> (Contact, String) { fatalError("TODO(phase2)") }

    /// They accepted my request. requested → active.
    public func markFriendActive(_ contactID: String) throws { fatalError("TODO(phase2)") }

    /// Bearer-token check for the peer server. Active contacts only.
    public func authenticate(token: String) throws -> Contact? { fatalError("TODO(phase2)") }

    /// Peer reachability / directory refresh (address may change after DHCP).
    public func updatePeer(_ contactID: String, address: String?, directory: [DirectoryEntry]?, seenAt: Date?) throws { fatalError("TODO(phase2)") }

    // MARK: Outgoing (I ask a friend)

    /// status .queued, expiresAt = now + CoreConfig.outgoingTTL. Contact must be active (notPaired).
    public func createOutgoing(contactID: String, sessionID: String, project: String, question: String) throws -> Request { fatalError("TODO(phase2)") }

    /// Peer accepted the submission. Stores remoteID and mirrors the peer's status.
    public func markSubmitted(_ requestID: String, remoteID: String, status: RequestStatus) throws { fatalError("TODO(phase2)") }

    /// Mirror the peer's status. With `reply` (status .sent) store it in `replies` under the local request ID.
    /// Terminal outgoing requests are not updated again.
    public func updateOutgoing(_ requestID: String, status: RequestStatus, reply: Reply?) throws { fatalError("TODO(phase2)") }

    /// Reply stored for an outgoing request (nil until it arrives).
    public func outgoingReply(_ requestID: String) throws -> Reply? { fatalError("TODO(phase2)") }

    // MARK: Answering (my AI or me replies to an allowed incoming request)

    /// Incoming requests in `.processing` (owner allowed, not yet answered), oldest first.
    public func allowedIncoming() throws -> [Request] { fatalError("TODO(phase2)") }

    /// Entry point for MCP/CLI `reply` and the GUI's typed reply. Runs SecretScan on the answer, then deliverDraft:
    /// clean + in-scope → sent; else held.
    public func answer(requestID: String, body: String, sources: [SourceRef], author: DraftAuthor) throws -> Request { fatalError("TODO(phase2)") }
}

public enum SecretScan {
    /// Private-key headers, AWS/GCP/GitHub/Slack/OpenAI-style keys, `password=`/`token=`/`secret=` assignments with a
    /// non-trivial value, long high-entropy strings. One flag per distinct pattern.
    public static func scan(_ text: String) -> [DraftFlag] { fatalError("TODO(phase2)") }
}
