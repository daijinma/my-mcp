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
/// CoreConfig.temporaryGrant, any session. allowToday: until end of today (local calendar). allowAlways: until revoked.
public enum Decision: String, Codable, Sendable { case deny, allowOnce, allowSession, allowTemporary, allowToday, allowAlways }

/// User-facing permission mode used in Settings defaults and incoming message approval.
public enum PermissionMode: String, Codable, CaseIterable, Sendable {
    case autoAI       // 全AI自动 (allowAlways)
    case allowToday   // 今天允许 (allowToday)
    case askEvery     // 每次询问 (allowOnce)

    public var decision: Decision {
        switch self {
        case .autoAI: .allowAlways
        case .allowToday: .allowToday
        case .askEvery: .allowOnce
        }
    }
}

/// A locally installed AI CLI tool detected on this Mac.
public struct LocalAITool: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String          // e.g. "claude", "claude2", "codex", "gemini", "agy", "opencode"
    public var title: String       // display name
    public var binaryPath: String
    public var command: String     // read-only shell command accepting prompt on stdin
    public init(id: String, title: String, binaryPath: String, command: String) {
        self.id = id; self.title = title; self.binaryPath = binaryPath; self.command = command
    }
}

/// Installation status of `collab` MCP in a locally detected AI client.
public struct MCPClientStatus: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String          // "claude", "agy", "codex", "gemini"
    public var title: String       // "Claude Code", "Antigravity (agy)", "Codex", "Gemini CLI"
    public var configPath: String  // e.g. "~/.claude.json"
    public var detected: Bool      // client appears to be installed on this Mac
    public var installed: Bool     // `collab` MCP entry is present
    public var commandPath: String? // configured binary path if installed

    public init(id: String, title: String, configPath: String, detected: Bool,
                installed: Bool, commandPath: String? = nil) {
        self.id = id; self.title = title; self.configPath = configPath
        self.detected = detected; self.installed = installed; self.commandPath = commandPath
    }
}

/// Default incoming-message handling configured in Settings.
public struct ReplyDefaults: Codable, Equatable, Sendable {
    /// Selected local AI tool ID, or nil for manual (copy prompt only).
    public var toolID: String?
    /// Default local folder path used when answering messages.
    public var folderPath: String?
    /// Default permission mode: 全AI自动 / 今天允许 / 每次询问.
    public var permission: PermissionMode
    /// When `permission == .allowToday`, the end-of-day deadline until which auto-approval applies.
    public var allowTodayUntil: Date?
    /// Whether SecretScan / excluded-path safety holds are active before auto-sending replies (default off for now).
    public var safetyHoldEnabled: Bool
    /// When true, follow-up questions in a thread that the owner already approved auto-reply with the thread's tool & folder.
    public var autoApproveThreadFollowUps: Bool

    public init(toolID: String? = nil, folderPath: String? = nil,
                permission: PermissionMode = .askEvery, allowTodayUntil: Date? = nil,
                safetyHoldEnabled: Bool = false, autoApproveThreadFollowUps: Bool = false) {
        self.toolID = toolID
        self.folderPath = folderPath
        self.permission = permission
        self.allowTodayUntil = allowTodayUntil
        self.safetyHoldEnabled = safetyHoldEnabled
        self.autoApproveThreadFollowUps = autoApproveThreadFollowUps
    }

    private enum CodingKeys: String, CodingKey {
        case toolID, folderPath, permission, allowTodayUntil, safetyHoldEnabled, autoApproveThreadFollowUps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolID = try c.decodeIfPresent(String.self, forKey: .toolID)
        folderPath = try c.decodeIfPresent(String.self, forKey: .folderPath)
        permission = try c.decodeIfPresent(PermissionMode.self, forKey: .permission) ?? .askEvery
        allowTodayUntil = try c.decodeIfPresent(Date.self, forKey: .allowTodayUntil)
        safetyHoldEnabled = try c.decodeIfPresent(Bool.self, forKey: .safetyHoldEnabled) ?? false
        autoApproveThreadFollowUps = try c.decodeIfPresent(Bool.self, forKey: .autoApproveThreadFollowUps) ?? false
    }

    /// True if incoming messages without a per-friend grant should auto-process right now.
    public func allowsAutoProcess(at now: Date = Date()) -> Bool {
        switch permission {
        case .autoAI: return true
        case .allowToday:
            guard let until = allowTodayUntil else { return false }
            return now < until
        case .askEvery: return false
        }
    }
}

/// Persisted identity & network settings for the node (port, advertised host, extra allowed CIDRs).
public struct NetworkSettings: Codable, Equatable, Sendable {
    public var nodeName: String?
    public var peerPort: Int
    public var extraAllowedRanges: [String]
    public var advertisedHost: String?

    public init(
        nodeName: String? = nil,
        peerPort: Int = 7443,
        extraAllowedRanges: [String] = [],
        advertisedHost: String? = nil
    ) {
        self.nodeName = nodeName
        self.peerPort = peerPort
        self.extraAllowedRanges = extraAllowedRanges
        self.advertisedHost = advertisedHost
    }

    private enum CodingKeys: String, CodingKey {
        case nodeName, peerPort, extraAllowedRanges, advertisedHost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeName = try c.decodeIfPresent(String.self, forKey: .nodeName)
        peerPort = try c.decodeIfPresent(Int.self, forKey: .peerPort) ?? 7443
        extraAllowedRanges = try c.decodeIfPresent([String].self, forKey: .extraAllowedRanges) ?? []
        advertisedHost = try c.decodeIfPresent(String.self, forKey: .advertisedHost)
    }
}

public enum CollabError: Error, Codable, Equatable, Sendable {
    case notPaired, outOfScope, staleDraft, expired, revoked
    case rateLimited, payloadTooLarge, peerUnreachable
    case notFound
    case invalidTransition(from: RequestStatus, event: String)
}

public enum Direction: String, Codable, Sendable { case incoming = "in", outgoing = "out" }

public enum ThreadStatus: String, Codable, Sendable { case active, archived }

/// A persistent, bidirectional consultation topic shared between two friends under a fixed `id` (`thread_id`).
/// Each peer binds its own local AI tool, folder, and native CLI session ID (`aiSessionID`) to this thread.
public struct ConversationThread: Codable, Equatable, Identifiable, Sendable {
    public var id: String               // Shared thread ID across both peers
    public var contactID: String
    public var title: String
    public var project: String
    public var folderPath: String?
    public var aiTool: String?
    public var aiSessionID: String?
    public var aiSessionSyncedAt: Date?
    public var status: ThreadStatus
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String, contactID: String, title: String = "", project: String = "",
                folderPath: String? = nil, aiTool: String? = nil, aiSessionID: String? = nil,
                aiSessionSyncedAt: Date? = nil, status: ThreadStatus = .active,
                createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.contactID = contactID
        self.title = title
        self.project = project
        self.folderPath = folderPath
        self.aiTool = aiTool
        self.aiSessionID = aiSessionID
        self.aiSessionSyncedAt = aiSessionSyncedAt
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}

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
    public var alias: String?          // Owner-set local remark / nickname (overrides `name` in UI & MCP)

    /// Display name shown everywhere: local remark (`alias`) if set, otherwise the peer's advertised `name`.
    public var displayName: String {
        let trimmed = alias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? name : trimmed
    }

    public init(id: String, nodeID: String, name: String, address: String, status: ContactStatus,
                directory: [DirectoryEntry] = [], lastSeenAt: Date? = nil, alias: String? = nil) {
        self.id = id; self.nodeID = nodeID; self.name = name; self.address = address
        self.status = status; self.directory = directory; self.lastSeenAt = lastSeenAt; self.alias = alias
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
    public var folderPath: String?      // incoming: local folder assigned by owner (overrides project lookup)
    public var aiTool: String?          // incoming: local AI tool ID chosen by owner ("manual" = no auto-reply)
    public var newTopic: Bool?          // true: this ask starts a new conversation topic with the friend
    public var threadID: String?        // shared conversation thread ID across both peers (v1.4+)
    public init(id: String, direction: Direction, contactID: String, sessionID: String, project: String,
                question: String, status: RequestStatus, grantID: String? = nil, createdAt: Date, expiresAt: Date,
                clientRequestID: String? = nil, remoteID: String? = nil,
                folderPath: String? = nil, aiTool: String? = nil, newTopic: Bool? = nil, threadID: String? = nil) {
        self.id = id; self.direction = direction; self.contactID = contactID; self.sessionID = sessionID
        self.project = project; self.question = question; self.status = status; self.grantID = grantID
        self.createdAt = createdAt; self.expiresAt = expiresAt
        self.clientRequestID = clientRequestID; self.remoteID = remoteID
        self.folderPath = folderPath; self.aiTool = aiTool; self.newTopic = newTopic; self.threadID = threadID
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

public enum GrantKind: String, Codable, Sendable { case once, session, temporary, today, always }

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
    public var folderPath: String?     // local folder bound to this grant
    public var aiTool: String?         // local AI tool ID bound to this grant
    public init(id: String, contactID: String, sessionID: String, project: String, kind: GrantKind, requestID: String? = nil,
                createdAt: Date, expiresAt: Date, idleTimeout: TimeInterval, lastUsedAt: Date, revokedAt: Date? = nil,
                folderPath: String? = nil, aiTool: String? = nil) {
        self.id = id; self.contactID = contactID; self.sessionID = sessionID; self.project = project; self.kind = kind
        self.requestID = requestID; self.createdAt = createdAt; self.expiresAt = expiresAt; self.idleTimeout = idleTimeout
        self.lastUsedAt = lastUsedAt; self.revokedAt = revokedAt
        self.folderPath = folderPath; self.aiTool = aiTool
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
