import Foundation
import GRDB

/// SQLite persistence (GRDB, with migrations). Internal API is the worker's choice; only Core uses it.
public final class Store: Sendable {
    let db: DatabaseQueue

    /// `path == nil` → in-memory database (tests).
    public init(path: String?) throws {
        db = try path.map { try DatabaseQueue(path: $0) } ?? DatabaseQueue()
        var migrator = DatabaseMigrator()
        migrator.registerMigration("collab-v1") { db in
            try db.execute(sql: """
                CREATE TABLE settings (
                    key TEXT NOT NULL PRIMARY KEY,
                    value TEXT NOT NULL
                );
                CREATE TABLE contacts (
                    id TEXT NOT NULL PRIMARY KEY,
                    node_id TEXT NOT NULL UNIQUE,
                    name TEXT NOT NULL,
                    address TEXT NOT NULL,
                    status TEXT NOT NULL,
                    directory_json TEXT NOT NULL,
                    last_seen_at REAL
                );
                CREATE TABLE projects (
                    id TEXT NOT NULL PRIMARY KEY,
                    name TEXT NOT NULL UNIQUE,
                    description TEXT NOT NULL,
                    path TEXT NOT NULL,
                    excludes_json TEXT NOT NULL,
                    exposed INTEGER NOT NULL
                );
                CREATE TABLE requests (
                    id TEXT NOT NULL PRIMARY KEY,
                    direction TEXT NOT NULL,
                    contact_id TEXT NOT NULL REFERENCES contacts(id),
                    session_id TEXT NOT NULL,
                    project TEXT NOT NULL,
                    question TEXT NOT NULL,
                    status TEXT NOT NULL,
                    grant_id TEXT REFERENCES grants(id),
                    created_at REAL NOT NULL,
                    expires_at REAL NOT NULL
                );
                CREATE INDEX requests_contact_status ON requests(contact_id, status);
                CREATE INDEX requests_grant_created ON requests(grant_id, created_at);
                CREATE INDEX requests_status_expiry ON requests(status, expires_at);
                CREATE TABLE drafts (
                    id TEXT NOT NULL PRIMARY KEY,
                    request_id TEXT NOT NULL REFERENCES requests(id),
                    version INTEGER NOT NULL,
                    body TEXT NOT NULL,
                    sources_json TEXT NOT NULL,
                    sha256 TEXT NOT NULL,
                    author TEXT NOT NULL,
                    flags_json TEXT NOT NULL,
                    UNIQUE(request_id, version)
                );
                CREATE TABLE replies (
                    request_id TEXT NOT NULL PRIMARY KEY REFERENCES requests(id),
                    body TEXT NOT NULL,
                    sources_json TEXT NOT NULL,
                    sha256 TEXT NOT NULL,
                    mode TEXT NOT NULL,
                    sent_at REAL NOT NULL,
                    fetched_at REAL
                );
                CREATE TABLE grants (
                    id TEXT NOT NULL PRIMARY KEY,
                    contact_id TEXT NOT NULL REFERENCES contacts(id),
                    session_id TEXT NOT NULL,
                    project TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    request_id TEXT REFERENCES requests(id),
                    created_at REAL NOT NULL,
                    expires_at REAL NOT NULL,
                    idle_timeout_s REAL NOT NULL,
                    last_used_at REAL NOT NULL,
                    revoked_at REAL
                );
                CREATE INDEX grants_scope ON grants(contact_id, session_id, project);
                CREATE TABLE approvals (
                    id TEXT NOT NULL PRIMARY KEY,
                    request_id TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    decision TEXT NOT NULL,
                    grant_id TEXT REFERENCES grants(id),
                    content_sha256 TEXT,
                    channel TEXT NOT NULL,
                    decided_at REAL NOT NULL
                );
                CREATE INDEX approvals_request_stage ON approvals(request_id, stage);
                CREATE TABLE events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    at REAL NOT NULL,
                    actor TEXT NOT NULL,
                    request_id TEXT,
                    kind TEXT NOT NULL,
                    detail_json TEXT NOT NULL
                );
                CREATE INDEX events_request ON events(request_id, id);
                CREATE TABLE invites (
                    code_hash TEXT NOT NULL PRIMARY KEY,
                    expires_at REAL NOT NULL,
                    used_at REAL
                );
                """)
        }
        migrator.registerMigration("collab-v1.1") { db in
            try db.execute(sql: """
                ALTER TABLE requests ADD COLUMN client_request_id TEXT;
                ALTER TABLE requests ADD COLUMN remote_id TEXT;
                ALTER TABLE contacts ADD COLUMN inbound_token_hash TEXT;
                CREATE UNIQUE INDEX incoming_client_request ON requests(contact_id, client_request_id) WHERE direction = 'in';
                CREATE UNIQUE INDEX contacts_token ON contacts(inbound_token_hash);
                """)
        }
        migrator.registerMigration("collab-v1.2") { db in
            try db.execute(sql: """
                ALTER TABLE requests ADD COLUMN folder_path TEXT;
                ALTER TABLE requests ADD COLUMN ai_tool TEXT;
                ALTER TABLE grants ADD COLUMN folder_path TEXT;
                ALTER TABLE grants ADD COLUMN ai_tool TEXT;
                """)
        }
        migrator.registerMigration("collab-v1.3") { db in
            // One conversation per friend. started_at = "新话题" boundary; announce = tell the friend on my next ask.
            try db.execute(sql: """
                CREATE TABLE topics (
                    contact_id TEXT NOT NULL PRIMARY KEY REFERENCES contacts(id) ON DELETE CASCADE,
                    started_at REAL NOT NULL,
                    announce INTEGER NOT NULL DEFAULT 0
                );
                ALTER TABLE requests ADD COLUMN new_topic INTEGER;
                """)
        }
        migrator.registerMigration("collab-v1.4") { db in
            // Persistent multi-thread conversations per friend, each binding its own local AI session ID.
            try db.execute(sql: """
                CREATE TABLE threads (
                    id TEXT NOT NULL PRIMARY KEY,
                    contact_id TEXT NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    title TEXT NOT NULL DEFAULT '',
                    project TEXT NOT NULL DEFAULT '',
                    folder_path TEXT,
                    ai_tool TEXT,
                    ai_session_id TEXT,
                    ai_session_synced_at REAL,
                    status TEXT NOT NULL DEFAULT 'active',
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL
                );
                CREATE INDEX threads_contact_updated ON threads(contact_id, updated_at DESC);
                ALTER TABLE requests ADD COLUMN thread_id TEXT;
                CREATE INDEX requests_thread_created ON requests(contact_id, thread_id, created_at);
                """)
            // Migrate existing pre-1.4 requests into one default thread per contact so history stays intact.
            let contactRows = try Row.fetchAll(db, sql: """
                SELECT contact_id, MIN(created_at) AS first_at, MAX(created_at) AS last_at
                FROM requests
                GROUP BY contact_id
                """)
            for row in contactRows {
                let contactID: String = row["contact_id"]
                let firstAt: Double = row["first_at"]
                let lastAt: Double = row["last_at"]
                let threadID = "default-\(contactID)"
                let firstQuestion: String = try String.fetchOne(
                    db,
                    sql: "SELECT question FROM requests WHERE contact_id = ? ORDER BY created_at ASC, rowid ASC LIMIT 1",
                    arguments: [contactID]
                ) ?? ""
                let trimmed = firstQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                    .components(separatedBy: .newlines).first ?? ""
                let title = trimmed.isEmpty ? "默认话题" : String(trimmed.prefix(28))
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO threads (id, contact_id, title, project, status, created_at, updated_at)
                        VALUES (?, ?, ?, '', 'active', ?, ?)
                        """,
                    arguments: [threadID, contactID, title, firstAt, lastAt]
                )
                try db.execute(
                    sql: "UPDATE requests SET thread_id = ? WHERE contact_id = ? AND thread_id IS NULL",
                    arguments: [threadID, contactID]
                )
            }
        }
        migrator.registerMigration("collab-v1.5") { db in
            // Local owner-set remark / nickname per friend.
            try db.execute(sql: "ALTER TABLE contacts ADD COLUMN alias TEXT;")
        }
        try migrator.migrate(db)
    }
}

private struct RecordColumn: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

protocol CollabRecord: Codable, FetchableRecord, PersistableRecord {}

extension CollabRecord {
    // Keep database names independent from the public Codable representation.
    private static var columns: [String: String] { [
        "nodeID": "node_id", "directory": "directory_json", "lastSeenAt": "last_seen_at",
        "excludes": "excludes_json", "contactID": "contact_id", "sessionID": "session_id",
        "grantID": "grant_id", "createdAt": "created_at", "expiresAt": "expires_at",
        "clientRequestID": "client_request_id", "remoteID": "remote_id",
        "folderPath": "folder_path", "aiTool": "ai_tool", "newTopic": "new_topic",
        "threadID": "thread_id", "aiSessionID": "ai_session_id", "aiSessionSyncedAt": "ai_session_synced_at",
        "updatedAt": "updated_at",
        "requestID": "request_id", "sources": "sources_json", "flags": "flags_json",
        "sentAt": "sent_at", "fetchedAt": "fetched_at", "idleTimeout": "idle_timeout_s",
        "lastUsedAt": "last_used_at", "revokedAt": "revoked_at", "contentSHA256": "content_sha256",
        "decidedAt": "decided_at", "detail": "detail_json",
    ] }

    public static var databaseColumnEncodingStrategy: DatabaseColumnEncodingStrategy {
        let columns = Self.columns
        return .custom { columns[$0.stringValue] ?? $0.stringValue }
    }

    public static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy {
        let keys = Dictionary(uniqueKeysWithValues: columns.map { ($0.value, $0.key) })
        return .custom { RecordColumn(stringValue: keys[$0] ?? $0) }
    }

    public static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    public static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }
}

extension Contact: CollabRecord { public static let databaseTableName = "contacts" }
extension ConversationThread: CollabRecord { public static let databaseTableName = "threads" }
extension Project: CollabRecord { public static let databaseTableName = "projects" }
extension Request: CollabRecord { public static let databaseTableName = "requests" }
extension Draft: CollabRecord { public static let databaseTableName = "drafts" }
extension Reply: CollabRecord { public static let databaseTableName = "replies" }
extension Grant: CollabRecord { public static let databaseTableName = "grants" }
extension Approval: CollabRecord { public static let databaseTableName = "approvals" }
extension AuditEvent: CollabRecord { public static let databaseTableName = "events" }

extension ReplyMode: DatabaseValueConvertible {
    public var databaseValue: DatabaseValue {
        (self == .sessionAuto ? "session_auto" : rawValue).databaseValue
    }

    public static func fromDatabaseValue(_ dbValue: DatabaseValue) -> ReplyMode? {
        guard let value = String.fromDatabaseValue(dbValue) else { return nil }
        return value == "session_auto" ? .sessionAuto : ReplyMode(rawValue: value)
    }
}

// Database callbacks run serially on the writer. Wake the UI only after a successful audited mutation.
private final class AuditObserver: TransactionObserver {
    let notify: @Sendable () -> Void
    private var dirty = false
    init(_ notify: @escaping @Sendable () -> Void) { self.notify = notify }
    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { eventKind.tableName == "events" }
    func databaseDidChange(with event: DatabaseEvent) { dirty = true }
    func databaseDidRollback(_ db: Database) { dirty = false }
    func databaseDidCommit(_ db: Database) {
        if dirty { notify() }
        dirty = false
    }
}

extension Core {
    package nonisolated func observeChanges(_ notify: @escaping @Sendable () -> Void) {
        store.db.add(transactionObserver: AuditObserver(notify), extent: .databaseLifetime)
    }
}
