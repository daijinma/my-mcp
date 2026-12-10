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
    /// Deny / allow once / allow this session.
    public var decide: (_ requestID: String, _ decision: Decision) -> Void = { _, _ in }
    /// Approve/deny an incoming request with explicit local folder path and local AI tool choice ("manual" = copy prompt only).
    public var decideWithOptions: (_ requestID: String, _ decision: Decision, _ folderPath: String?, _ aiToolID: String?) -> Void = { _, _, _, _ in }
    /// Copy the answer prompt of an allowed (processing) incoming request (with the conversation so far) to the clipboard.
    public var copyPrompt: (_ requestID: String) -> Void = { _ in }
    /// "新话题" with this friend: starts a brand-new persistent consultation thread and selects it.
    public var startNewTopic: (_ contactID: String) -> Void = { _ in }
    /// Create a new persistent thread with an optional title & project, returning its ID immediately.
    public var createThread: (_ contactID: String, _ title: String, _ project: String) -> String = { _, _, _ in UUID().uuidString.lowercased() }
    /// Rename an existing thread.
    public var renameThread: (_ threadID: String, _ title: String) -> Void = { _, _ in }
    /// Clear the bound local AI CLI session on a thread (messages stay; next turn starts a fresh CLI session with history).
    public var resetThreadSession: (_ threadID: String) -> Void = { _ in }
    /// Archive (hide) or unarchive (restore) a thread.
    public var archiveThread: (_ threadID: String) -> Void = { _ in }
    public var unarchiveThread: (_ threadID: String) -> Void = { _ in }
    /// The owner has seen this friend's conversation: clear its unread replies.
    public var markRead: (_ contactID: String) -> Void = { _ in }
    /// The owner has seen a specific thread: clear unread replies in that thread.
    public var markThreadRead: (_ contactID: String, _ threadID: String) -> Void = { _, _ in }
    /// Owner types the answer instead of using an AI tool.
    public var replyManually: (_ requestID: String, _ text: String) -> Void = { _, _ in }
    /// Held reply (flagged by secret scan / out of scope): send as is, or reject.
    public var approveSend: (_ requestID: String, _ sha256: String) -> Void = { _, _ in }
    public var rejectDraft: (_ requestID: String) -> Void = { _ in }
    public var revokeGrant: (_ grantID: String) -> Void = { _ in }
    /// Ask a friend about one of their shared projects (or empty string for a general question).
    public var ask: (_ contactID: String, _ project: String, _ question: String) -> Void = { _, _, _ in }
    /// Ask a friend inside a specific persistent thread.
    public var askInThread: (_ contactID: String, _ threadID: String?, _ project: String, _ question: String) -> Void = { _, _, _, _ in }
    /// Cancel a pending/processing outgoing question.
    public var cancelOutgoing: (_ requestID: String) -> Void = { _ in }
    /// "claude" / "codex" / nil (off): local AI CLI that answers allowed requests by itself.
    public var setAutoReply: (_ preset: String?) -> Void = { _ in }
    public var retryAutoReply: (_ requestID: String) -> Void = { _ in }
    /// Reassign local AI tool and/or folder on a processing request (stopping any stuck run) and retry.
    public var retryWithOptions: (_ requestID: String, _ folderPath: String?, _ aiToolID: String?) -> Void = { _, _, _ in }
    /// Immediately terminate a hung/running auto-reply process.
    public var stopAutoReply: (_ requestID: String) -> Void = { _ in }
    /// Persist and apply default incoming-message handling (AI tool, folder, permission).
    public var setReplyDefaults: (_ defaults: ReplyDefaults) -> Void = { _ in }
    /// Re-scan locally installed AI CLI tools.
    public var refreshAITools: () -> Void = {}
    /// Open NSOpenPanel to choose a local folder and return its path.
    public var pickFolder: (_ onPicked: @escaping @MainActor (String) -> Void) -> Void = { _ in }
    /// MCP setup actions.
    public var installMCP: (_ clientID: String) -> Void = { _ in }
    public var installAllMCP: () -> Void = {}
    public var uninstallMCP: (_ clientID: String) -> Void = { _ in }
    public var refreshMCPStatus: () -> Void = {}
    public var mcpSetupPrompt: () -> String = { "" }
    /// Bring the main spacious window to front (used from menu bar popover).
    public var openMainWindow: () -> Void = {}
    /// Ask GitHub for the latest release; result lands in `model.availableUpdate` / `model.updateState`.
    public var checkForUpdates: () -> Void = {}
    /// Download `model.availableUpdate`, replace the app bundle and relaunch (falls back to opening the release page).
    public var installUpdate: () -> Void = {}

    public var acceptFriend: (_ contactID: String) -> Void = { _ in }
    public var rejectFriend: (_ contactID: String) -> Void = { _ in }      // also cancels my own `requested` entry
    public var deleteFriend: (_ contactID: String) -> Void = { _ in }      // removes contact & local history
    public var blockFriend: (_ contactID: String) -> Void = { _ in }
    public var unblockFriend: (_ contactID: String) -> Void = { _ in }
    public var setContactAlias: (_ contactID: String, _ alias: String?) -> Void = { _, _ in }
    public var addNearby: (_ peer: NearbyPeer) -> Void = { _ in }
    public var addFriendLink: (_ link: String) -> Void = { _ in }          // collabinbox://add?...
    public var myFriendLink: () -> String = { "" }

    public var addProject: () -> Void = {}                                  // app shows NSOpenPanel
    public var updateProject: (_ project: Project) -> Void = { _ in }
    public var deleteProject: (_ projectID: String) -> Void = { _ in }
    public var setProjectExposed: (_ projectID: String, _ exposed: Bool) -> Void = { _, _ in }
    public var saveNetworkSettings: (_ settings: NetworkSettings) -> Void = { _ in }
    public var setServiceRunning: (_ running: Bool) -> Void = { _ in }
    public var setLaunchAtLogin: (_ on: Bool) -> Void = { _ in }
    public var quit: () -> Void = {}
    public init() {}
}

/// Main window destination. The popover sets `InboxModel.pendingSelection`; MainWindowView consumes and clears it.
public enum WorkspaceSelection: Equatable, Hashable, Sendable {
    case friend(String)
    case thread(contactID: String, threadID: String)
    case settings
    case projects
}

/// A GitHub release newer than the running app.
public struct AppUpdate: Equatable, Sendable {
    public var version: String          // "1.3.0"
    public var notes: String            // release body (markdown)
    public var pageURL: URL             // release page
    public init(version: String, notes: String, pageURL: URL) { self.version = version; self.notes = notes; self.pageURL = pageURL }
}

public enum UpdateState: Equatable, Sendable {
    case idle, checking, upToDate, installing
    case failed(String)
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
    public var availableAITools: [LocalAITool] = []
    public var replyDefaults = ReplyDefaults()
    public var networkSettings = NetworkSettings()
    public var mcpClients: [MCPClientStatus] = []
    public var collabBinaryPath = ""
    /// Active persistent conversation threads across all friends, most recently updated first.
    public var threads: [ConversationThread] = []
    /// Start of the current topic per friend (contact ID → date); kept for legacy divider compatibility.
    public var topicStarts: [String: Date] = [:]
    /// Outgoing request IDs whose reply arrived since the owner last looked at that friend's conversation.
    public var unreadReplies: Set<String> = []
    /// Running app version (CFBundleShortVersionString); empty when run outside a bundle.
    public var appVersion = ""
    public var availableUpdate: AppUpdate?
    public var updateState: UpdateState = .idle
    /// Set by the popover before `actions.openMainWindow()`; MainWindowView selects it and sets it back to nil.
    public var pendingSelection: WorkspaceSelection?
    public var actions = InboxActions()

    public init() {}

    public func contactName(_ id: String) -> String { contacts.first { $0.id == id }?.displayName ?? "Unknown" }
    /// Incoming requests waiting for me (awaitingApproval + held) for one contact.
    public func waitingCount(_ contactID: String) -> Int {
        incoming.filter { $0.contactID == contactID && ($0.status == .awaitingApproval || $0.status == .held) }.count
    }

    public func waitingCount(contactID: String, threadID: String) -> Int {
        incoming.filter {
            $0.contactID == contactID && $0.threadID == threadID && ($0.status == .awaitingApproval || $0.status == .held)
        }.count
    }

    public func unreadCount(_ contactID: String) -> Int {
        outgoing.filter { $0.contactID == contactID && unreadReplies.contains($0.id) }.count
    }

    public func unreadCount(contactID: String, threadID: String) -> Int {
        outgoing.filter {
            $0.contactID == contactID && $0.threadID == threadID && unreadReplies.contains($0.id)
        }.count
    }

    /// Menu bar and Dock badge: friend requests + questions/held replies waiting for me + unread replies.
    public var attentionCount: Int {
        contacts.filter { $0.status == .pending }.count
            + incoming.filter { $0.status == .awaitingApproval || $0.status == .held }.count
            + outgoing.filter { unreadReplies.contains($0.id) }.count
    }

    public func aiToolTitle(_ id: String?) -> String {
        guard let id, !id.isEmpty, id != "manual" else { return "手动回复" }
        return availableAITools.first(where: { $0.id == id })?.title ?? id
    }

    public func folderDisplayName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "未选择文件夹" }
        if let project = projects.first(where: { $0.path == path }) { return project.name }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}
