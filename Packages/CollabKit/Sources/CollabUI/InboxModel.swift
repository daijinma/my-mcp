import CollabCore
import Observation
import SwiftUI

/// A node seen on the LAN (Bonjour) that is not a friend yet. Mirrors CollabNode.NearbyNode so CollabUI stays network-free.
public struct NearbyPeer: Identifiable, Equatable, Hashable, Sendable {
    public var name: String; public var address: String; public var fingerprint: String
    public var id: String { fingerprint }
    public init(name: String, address: String, fingerprint: String) { self.name = name; self.address = address; self.fingerprint = fingerprint }
}

/// Owner actions. The app supplies real closures (Core / NodeHost); previews use no-ops.
/// All are fire-and-forget; the app refreshes the model afterwards and reports errors through `model.lastError`.
public struct InboxActions {
    /// Deny / allow once / allow this session. For allowOnce and allowSession the UI also copies `prompt(requestID)`.
    public var decide: (_ requestID: String, _ decision: Decision) -> Void = { _, _ in }
    /// Prompt text for an allowed (processing) incoming request; empty if unknown.
    public var prompt: (_ requestID: String) -> String = { _ in "" }
    /// Owner types the answer instead of using an AI tool.
    public var replyManually: (_ requestID: String, _ text: String) -> Void = { _, _ in }
    /// Held reply (flagged by secret scan / out of scope): send as is, or reject.
    public var approveSend: (_ requestID: String, _ sha256: String) -> Void = { _, _ in }
    public var rejectDraft: (_ requestID: String) -> Void = { _ in }
    public var revokeGrant: (_ grantID: String) -> Void = { _ in }
    /// Ask a friend about one of their shared projects (GUI thread = one session per friend).
    public var ask: (_ contactID: String, _ project: String, _ question: String) -> Void = { _, _, _ in }
    /// "claude" / "codex" / nil (off): local AI CLI that answers allowed requests by itself.
    public var setAutoReply: (_ preset: String?) -> Void = { _ in }
    public var retryAutoReply: (_ requestID: String) -> Void = { _ in }

    public var acceptFriend: (_ contactID: String) -> Void = { _ in }
    public var rejectFriend: (_ contactID: String) -> Void = { _ in }      // also cancels my own `requested` entry
    public var addNearby: (_ peer: NearbyPeer) -> Void = { _ in }
    public var addFriendLink: (_ link: String) -> Void = { _ in }          // collabinbox://add?...
    public var myFriendLink: () -> String = { "" }

    public var addProject: () -> Void = {}                                  // app shows NSOpenPanel
    public var setProjectExposed: (_ projectID: String, _ exposed: Bool) -> Void = { _, _ in }
    public var setServiceRunning: (_ running: Bool) -> Void = { _ in }
    public var setLaunchAtLogin: (_ on: Bool) -> Void = { _ in }
    public var quit: () -> Void = {}
    public init() {}
}

/// View state for the menu bar app (design §0). UI work may add members; do not rename or remove these.
@MainActor @Observable
public final class InboxModel {
    public var myName = ""
    public var serviceOnline = true
    public var address = ""                         // "10.0.3.7:7443"
    public var fingerprint = ""
    public var launchAtLogin = false
    public var lastError: String?

    /// Every contact: .pending (they asked me), .requested (I asked them), .active friends.
    public var contacts: [Contact] = []
    public var nearby: [NearbyPeer] = []
    /// Incoming requests, newest first (all statuses; UI groups them per contact).
    public var incoming: [Request] = []
    /// Outgoing requests (my AI asked a friend), newest first.
    public var outgoing: [Request] = []
    /// Replies by request ID: sent replies for incoming, received replies for outgoing.
    public var replies: [String: Reply] = [:]
    /// Latest draft of each `held` incoming request (shows the flags and the text that would be sent).
    public var heldDrafts: [String: Draft] = [:]
    public var sessions: [Grant] = []               // active grants
    public var projects: [Project] = []
    public var autoReplyPreset: String?             // nil = off
    public var autoReplyRunning: Set<String> = []
    public var autoReplyErrors: [String: String] = [:]
    public var actions = InboxActions()

    public init() {}

    public func contactName(_ id: String) -> String { contacts.first { $0.id == id }?.name ?? "Unknown" }
    /// Incoming requests waiting for me (awaitingApproval + held) for one contact.
    public func waitingCount(_ contactID: String) -> Int {
        incoming.filter { $0.contactID == contactID && ($0.status == .awaitingApproval || $0.status == .held) }.count
    }
}
