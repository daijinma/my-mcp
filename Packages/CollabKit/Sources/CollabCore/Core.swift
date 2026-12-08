import Foundation
import GRDB

public struct CoreConfig: Sendable {
    public var approvalTTL: TimeInterval = 2 * 3600        // awaitingApproval / draftReady / held deadline
    public var sessionIdle: TimeInterval = 3600
    public var sessionCap: TimeInterval = 8 * 3600
    public var sessionRateLimitPerHour = 30                // beyond this a session-granted request prompts again
    public var maxOpenRequestsPerContact = 20
    public var maxQuestionBytes = 16 * 1024
    public init() {}
}

/// SQLite persistence (GRDB, with migrations). Internal API is the worker's choice; only Core uses it.
public final class Store: Sendable {
    let db: DatabaseQueue
    /// `path == nil` → in-memory database (tests).
    public init(path: String?) throws {
        db = try path.map { try DatabaseQueue(path: $0) } ?? DatabaseQueue()
        // TODO(phase1): migrations for every table in docs/design.md §10.
    }
}

extension Draft {
    /// SHA-256 hex of the canonical JSON (sorted keys) of `{body, sources}`. Binds send approval.
    public static func hash(body: String, sources: [SourceRef]) -> String { fatalError("TODO(phase1)") }
}

/// The single owner of state transitions and policy (docs/design.md §6). GUI, CLI, MCP and peers go through it.
/// Every mutation appends an AuditEvent. Every status change goes through StateMachine.apply.
public actor Core {
    public init(store: Store, config: CoreConfig = .init(), clock: @escaping @Sendable () -> Date = { Date() }) {
        fatalError("TODO(phase1)")
    }

    // MARK: Setup (owner)
    public func upsertContact(_ contact: Contact) throws { fatalError("TODO(phase1)") }
    public func upsertProject(_ project: Project) throws { fatalError("TODO(phase1)") }
    public func contacts() throws -> [Contact] { fatalError("TODO(phase1)") }
    public func projects() throws -> [Project] { fatalError("TODO(phase1)") }

    // MARK: Peer-facing (incoming)
    /// Validates: contact active (notPaired), project exists and exposed (outOfScope), question size (payloadTooLarge),
    /// open non-terminal requests per contact (rateLimited). Then Policy.evaluate → processing (grant touched) or
    /// awaitingApproval. A session over its hourly rate limit gets awaitingApproval instead of auto.
    public func receive(contactID: String, sessionID: String, project: String, question: String) throws -> Request { fatalError("TODO(phase1)") }
    /// Requester cancel. Only the request's own contact may cancel (else notFound).
    public func cancel(requestID: String, by contactID: String) throws -> Request { fatalError("TODO(phase1)") }
    /// Requester ends a session: revokes that contact's grants for the session. Requests keep their status.
    public func endSession(contactID: String, sessionID: String) throws { fatalError("TODO(phase1)") }
    /// Status plus reply once sent; marks the reply fetched. Wrong contact → notFound.
    public func fetch(requestID: String, by contactID: String) throws -> (Request, Reply?) { fatalError("TODO(phase1)") }

    // MARK: Owner decisions (admin channel only)
    /// allowOnce → `once` grant bound to this request; allowSession → `session` grant (idle + cap from config).
    /// Records an Approval(stage: .process).
    public func decide(requestID: String, _ decision: Decision, channel: ApprovalChannel) throws -> Request { fatalError("TODO(phase1)") }
    /// Owner edit of a draftReady/held request: stores a new draft version, status unchanged.
    public func saveDraft(requestID: String, body: String, sources: [SourceRef]) throws -> Draft { fatalError("TODO(phase1)") }
    /// sha256 must equal the latest draft's hash, else staleDraft. Creates Reply(mode: .reviewed) and Approval(stage: .send).
    public func approveSend(requestID: String, sha256: String, channel: ApprovalChannel) throws -> Request { fatalError("TODO(phase1)") }
    public func rejectDraft(requestID: String, channel: ApprovalChannel) throws -> Request { fatalError("TODO(phase1)") }
    /// Sets revokedAt; every non-terminal request using the grant → revoked. Returns those request IDs
    /// (the caller kills their executor processes).
    public func revokeGrant(_ grantID: String) throws -> [String] { fatalError("TODO(phase1)") }

    // MARK: Executor results
    /// From processing: stores draft v1, then session grant + Policy.canAutoSend → sent (Reply mode .sessionAuto);
    /// session grant otherwise → held; once grant → draftReady. Resets expiresAt to now + approvalTTL for review states.
    public func deliverDraft(requestID: String, body: String, sources: [SourceRef], author: DraftAuthor, flags: [DraftFlag]) throws -> Request { fatalError("TODO(phase1)") }
    public func executorFailed(requestID: String, message: String) throws -> Request { fatalError("TODO(phase1)") }

    // MARK: Housekeeping
    /// awaitingApproval / draftReady / held with expiresAt <= now → expired. Returns expired IDs.
    public func expireDue() throws -> [String] { fatalError("TODO(phase1)") }

    // MARK: Queries
    public func request(_ id: String) throws -> Request { fatalError("TODO(phase1)") }
    public func requests(direction: Direction?, status: RequestStatus?) throws -> [Request] { fatalError("TODO(phase1)") }
    public func latestDraft(requestID: String) throws -> Draft? { fatalError("TODO(phase1)") }
    /// Not revoked, not past cap, not idle-expired.
    public func activeGrants() throws -> [Grant] { fatalError("TODO(phase1)") }
    public func events(requestID: String?) throws -> [AuditEvent] { fatalError("TODO(phase1)") }
}
