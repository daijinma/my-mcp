import Foundation

// Frozen contracts (docs/design.md §10–§12). Workers must not rename or remove members.

public enum RequestStatus: String, Codable, Sendable, CaseIterable {
    case received, awaitingApproval, processing, draftReady, held
    case sent, rejected, expired, cancelled, revoked, failed
    case queued                        // outgoing only: not yet delivered to the peer

    public var isTerminal: Bool {
        switch self {
        case .sent, .rejected, .expired, .cancelled, .revoked, .failed: true
        default: false
        }
    }
}

/// allowSession: one requester session (kept for MCP sessions). allowTemporary: this friend + project for
/// CoreConfig.temporaryGrant, any session. allowAlways: this friend + project until revoked.
public enum Decision: String, Codable, Sendable { case deny, allowOnce, allowSession, allowTemporary, allowAlways }

public enum CollabError: Error, Codable, Equatable, Sendable {
    case notPaired, outOfScope, staleDraft, expired, revoked
    case rateLimited, payloadTooLarge, peerUnreachable
    case notFound
    case invalidTransition(from: RequestStatus, event: String)
}

public enum Direction: String, Codable, Sendable { case incoming = "in", outgoing = "out" }

public struct DirectoryEntry: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public init(name: String, description: String) { self.name = name; self.description = description }
}

/// pending = they asked to be my friend, I have not answered. requested = I asked them, no answer yet.
public enum ContactStatus: String, Codable, Sendable { case pending, requested, active, blocked }

public struct Contact: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var nodeID: String          // SHA-256 of peer SPKI, hex
    public var name: String
    public var address: String         // host:port
    public var status: ContactStatus
    public var directory: [DirectoryEntry]
    public var lastSeenAt: Date?
    public init(id: String, nodeID: String, name: String, address: String, status: ContactStatus,
                directory: [DirectoryEntry] = [], lastSeenAt: Date? = nil) {
        self.id = id; self.nodeID = nodeID; self.name = name; self.address = address
        self.status = status; self.directory = directory; self.lastSeenAt = lastSeenAt
    }
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String            // unique; what peers see and request by
    public var description: String
    public var path: String            // absolute root directory
    public var excludes: [String]      // glob patterns, added to the default excludes
    public var exposed: Bool
    public init(id: String, name: String, description: String, path: String, excludes: [String] = [], exposed: Bool = true) {
        self.id = id; self.name = name; self.description = description; self.path = path
        self.excludes = excludes; self.exposed = exposed
    }
}

public struct Request: Codable, Equatable, Identifiable, Sendable {
    public var id: String              // ULID
    public var direction: Direction
    public var contactID: String
    public var sessionID: String
    public var project: String         // Project.name
    public var question: String
    public var status: RequestStatus
    public var grantID: String?
    public var createdAt: Date
    public var expiresAt: Date         // approval / review deadline
    public var clientRequestID: String? // incoming: the requester's local ID (idempotency key per contact)
    public var remoteID: String?        // outgoing: the ID the peer assigned
    public init(id: String, direction: Direction, contactID: String, sessionID: String, project: String,
                question: String, status: RequestStatus, grantID: String? = nil, createdAt: Date, expiresAt: Date,
                clientRequestID: String? = nil, remoteID: String? = nil) {
        self.id = id; self.direction = direction; self.contactID = contactID; self.sessionID = sessionID
        self.project = project; self.question = question; self.status = status; self.grantID = grantID
        self.createdAt = createdAt; self.expiresAt = expiresAt
        self.clientRequestID = clientRequestID; self.remoteID = remoteID
    }
}

public struct SourceRef: Codable, Equatable, Hashable, Sendable {
    public var path: String            // relative to project root
    public var startLine: Int
    public var endLine: Int
    public init(path: String, startLine: Int, endLine: Int) { self.path = path; self.startLine = startLine; self.endLine = endLine }
}

public enum DraftAuthor: String, Codable, Sendable { case owner, executor }

public enum DraftFlag: Codable, Equatable, Sendable {
    case secret(pattern: String)
    case outOfScope(path: String)
    case executorError(message: String)
}

public struct Draft: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var requestID: String
    public var version: Int            // 1, 2, ... per request
    public var body: String
    public var sources: [SourceRef]
    public var sha256: String          // Draft.hash(body:sources:)
    public var author: DraftAuthor
    public var flags: [DraftFlag]
    public init(id: String, requestID: String, version: Int, body: String, sources: [SourceRef], sha256: String,
                author: DraftAuthor, flags: [DraftFlag] = []) {
        self.id = id; self.requestID = requestID; self.version = version; self.body = body
        self.sources = sources; self.sha256 = sha256; self.author = author; self.flags = flags
    }
}

public enum ReplyMode: String, Codable, Sendable { case reviewed, sessionAuto }

public struct Reply: Codable, Equatable, Sendable {
    public var requestID: String
    public var body: String
    public var sources: [SourceRef]
    public var sha256: String
    public var mode: ReplyMode
    public var sentAt: Date
    public var fetchedAt: Date?
    public init(requestID: String, body: String, sources: [SourceRef], sha256: String, mode: ReplyMode, sentAt: Date, fetchedAt: Date? = nil) {
        self.requestID = requestID; self.body = body; self.sources = sources; self.sha256 = sha256
        self.mode = mode; self.sentAt = sentAt; self.fetchedAt = fetchedAt
    }
}

public enum GrantKind: String, Codable, Sendable { case once, session, temporary, always }

public struct Grant: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var contactID: String
    public var sessionID: String
    public var project: String
    public var kind: GrantKind
    public var requestID: String?      // set for `once`: the only request it covers
    public var createdAt: Date
    public var expiresAt: Date         // hard cap
    public var idleTimeout: TimeInterval
    public var lastUsedAt: Date
    public var revokedAt: Date?
    public init(id: String, contactID: String, sessionID: String, project: String, kind: GrantKind, requestID: String? = nil,
                createdAt: Date, expiresAt: Date, idleTimeout: TimeInterval, lastUsedAt: Date, revokedAt: Date? = nil) {
        self.id = id; self.contactID = contactID; self.sessionID = sessionID; self.project = project; self.kind = kind
        self.requestID = requestID; self.createdAt = createdAt; self.expiresAt = expiresAt; self.idleTimeout = idleTimeout
        self.lastUsedAt = lastUsedAt; self.revokedAt = revokedAt
    }
}

public enum ApprovalStage: String, Codable, Sendable { case process, send, pair }
public enum ApprovalChannel: String, Codable, Sendable { case gui, notification }

public struct Approval: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var requestID: String
    public var stage: ApprovalStage
    public var decision: String        // Decision.rawValue, or "approve"/"reject" for send/pair
    public var grantID: String?
    public var contentSHA256: String?  // send stage only
    public var channel: ApprovalChannel
    public var decidedAt: Date
    public init(id: String, requestID: String, stage: ApprovalStage, decision: String, grantID: String? = nil,
                contentSHA256: String? = nil, channel: ApprovalChannel, decidedAt: Date) {
        self.id = id; self.requestID = requestID; self.stage = stage; self.decision = decision; self.grantID = grantID
        self.contentSHA256 = contentSHA256; self.channel = channel; self.decidedAt = decidedAt
    }
}

public struct AuditEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64?
    public var at: Date
    public var actor: String           // "owner", "peer:<contactID>", "executor", "system"
    public var requestID: String?
    public var kind: String
    public var detail: [String: String]
    public init(id: Int64? = nil, at: Date, actor: String, requestID: String?, kind: String, detail: [String: String] = [:]) {
        self.id = id; self.at = at; self.actor = actor; self.requestID = requestID; self.kind = kind; self.detail = detail
    }
}
