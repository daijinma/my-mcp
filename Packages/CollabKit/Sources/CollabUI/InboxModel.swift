import CollabCore
import Observation
import SwiftUI

public struct ReviewItem: Identifiable, Equatable, Sendable {
    public var request: Request
    public var draft: Draft
    public var id: String { request.id }
    public init(request: Request, draft: Draft) { self.request = request; self.draft = draft }
}

/// Owner-side actions. The agent wiring (Phase 2/4) supplies real closures over admin XPC; previews use no-ops.
public struct InboxActions {
    public var decide: (_ requestID: String, _ decision: Decision) -> Void = { _, _ in }
    public var saveDraft: (_ requestID: String, _ body: String) -> Void = { _, _ in }
    public var approveSend: (_ requestID: String, _ sha256: String) -> Void = { _, _ in }
    public var rejectDraft: (_ requestID: String) -> Void = { _ in }
    public var revokeGrant: (_ grantID: String) -> Void = { _ in }
    public var setServiceRunning: (_ running: Bool) -> Void = { _ in }
    public var createInvite: () -> String = { "" }
    public var acceptPairing: (_ contactID: String) -> Void = { _ in }
    public var rejectPairing: (_ contactID: String) -> Void = { _ in }
    public var addProject: () -> Void = {}
    public var setProjectExposed: (_ projectID: String, _ exposed: Bool) -> Void = { _, _ in }
    public var quit: () -> Void = {}
    public init() {}
}

/// Frozen view state for the menu bar app. UI work may add members; do not rename or remove these.
@MainActor @Observable
public final class InboxModel {
    public var serviceOnline = true
    public var address = ""                       // e.g. "10.0.3.7:7443"
    public var pending: [Request] = []            // awaitingApproval
    public var reviews: [ReviewItem] = []         // draftReady + held
    public var outbox: [Request] = []             // outgoing
    public var outboxReplies: [String: Reply] = [:]
    public var contacts: [Contact] = []           // includes .pending pairing requests
    public var projects: [Project] = []
    public var sessions: [Grant] = []             // active grants
    public var actions = InboxActions()

    public init() {}

    public func contactName(_ id: String) -> String { contacts.first { $0.id == id }?.name ?? "Unknown" }

    public var pendingBadgeCount: Int { pending.count + reviews.count }

    public var pendingPairings: [Contact] { contacts.filter { $0.status == .pending } }

    public var knownContacts: [Contact] { contacts.filter { $0.status != .pending } }

    public func activeSessions(for contactID: String) -> [Grant] {
        sessions.filter { $0.contactID == contactID && $0.revokedAt == nil }
    }
}
