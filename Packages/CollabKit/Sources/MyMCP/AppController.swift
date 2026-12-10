import AppKit
import CollabCore
import CollabNode
import CollabUI
import OSLog
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppController: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = InboxModel()

    private let logger = Logger(subsystem: "MyMCP", category: "App")
    private var node: NodeHost?
    private var launchOptions: LaunchOptions?
    private var cachedFriendLink = ""
    private var mainWindow: NSWindow?
    private var refreshTimer: Timer?
    private var automaticUpdateTask: Task<Void, Never>?
    private var availableRelease: ReleaseInfo?
    private var refreshTask: Task<Void, Never>?
    private var refreshPending = false
    private var serviceTask: Task<Void, Never>?
    private var isQuitting = false
    private var launchFinished = false
    private var openedURLs: [URL] = []
    private var isConfirmingLinks = false
    private var isChoosingProject = false
    private var notificationAuthorization: Task<Bool, Never>?
    private var seededNotifications = false
    private var seenRequests: Set<String> = []
    private var seenFriendRequests: Set<String> = []
    private var seenReplies: Set<String> = []       // outgoing requests whose reply was already announced
    private var seenHeld: Set<String> = []
    private var seenFailures: Set<String> = []      // auto-reply errors already announced (cleared when the error goes)

    private struct LaunchOptions {
        var dataDir: URL
        var nameOverride: String?
        var portOverride: Int?
        var hostOverride: String?
        var allowedOverrides: [String]?
    }

    private enum AppError: Error {
        case invalidArguments
        case nodeUnavailable
        case invalidFriendLink
        case projectNotFound
        case duplicateProjectName
        case invalidNetworkSettings(String)
        case loginNeedsApproval

        var message: String {
            switch self {
            case .invalidArguments: "启动参数无效，请检查 --data-dir、--port、--name、--host 和 --allow。"
            case .nodeUnavailable: "协作服务尚未就绪。"
            case .invalidFriendLink: "好友链接无效。"
            case .projectNotFound: "找不到该项目。"
            case .duplicateProjectName: "已有同名共享目录，请换一个名称。"
            case .invalidNetworkSettings(let detail): detail
            case .loginNeedsApproval: "请在系统设置中允许登录时启动。"
            }
        }
    }

    override init() {
        super.init()
        model.serviceOnline = false
        model.appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        configureActions()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let notifications = UNUserNotificationCenter.current()
        notifications.delegate = self
        notificationAuthorization = Task {
            do {
                return try await notifications.requestAuthorization(options: [.alert])
            } catch {
                logger.error("Notification authorization failed: \(String(describing: error), privacy: .private)")
                return false
            }
        }

        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer

        if !model.appVersion.isEmpty {
            automaticUpdateTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(5))
                    while self != nil && !Task.isCancelled {
                        await self?.checkForUpdates()
                        try await Task.sleep(for: .seconds(24 * 60 * 60))
                    }
                } catch {
                    return
                }
            }
        }

        showMainWindow()
        let startup = setServiceRunning(true)
        Task {
            await startup?.value
            launchFinished = true
            confirmOpenedLinks()
        }
    }

    /// Double-clicking the app while it runs: show the window, since the menu bar icon may sit under the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    /// Spacious resizable two-column desktop window.
    func showMainWindow() {
        if mainWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: MainWindowView(model: model)))
            window.title = model.myName.isEmpty ? "MyMCP" : "MyMCP · \(model.myName)"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.minSize = NSSize(width: 700, height: 480)
            window.setContentSize(NSSize(width: 800, height: 580))
            window.isReleasedWhenClosed = false
            window.center()
            mainWindow = window
        }
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        openedURLs.append(contentsOf: urls)
        confirmOpenedLinks()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    /// Clicking a notification opens the main window at that friend's exact conversation thread.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let contactID = info["contactID"] as? String
        let threadID = info["threadID"] as? String
        await MainActor.run {
            if let contactID, let threadID {
                model.pendingSelection = .thread(contactID: contactID, threadID: threadID)
            } else if let contactID {
                model.pendingSelection = .friend(contactID)
            }
            showMainWindow()
        }
    }

    private static var defaultSystemName: String {
        let userName = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return userName.isEmpty ? ProcessInfo.processInfo.hostName : userName
    }

    private static func parseLaunchOptions(
        _ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> LaunchOptions {
        var dataDir = environment["COLLAB_DATA_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "~/Library/Application Support/CollabInbox"
        var nameOverride: String?
        var portOverride: Int?
        var hostOverride: String?
        var allowedOverrides: [String]?
        var args = arguments.makeIterator()
        var seen: Set<String> = []

        while let option = args.next() {
            if option.hasPrefix("-psn_") { continue }
            guard seen.insert(option).inserted, let value = args.next(), !value.hasPrefix("--"), !value.isEmpty else {
                throw AppError.invalidArguments
            }
            switch option {
            case "--data-dir": dataDir = value
            case "--name": nameOverride = value
            case "--port":
                guard let parsed = Int(value), (0...65535).contains(parsed) else { throw AppError.invalidArguments }
                portOverride = parsed
            case "--host":
                hostOverride = value
            case "--allow":
                let ranges = value.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                guard !ranges.isEmpty, ranges.allSatisfy(LAN.isValidCIDR) else { throw AppError.invalidArguments }
                allowedOverrides = ranges
            default: throw AppError.invalidArguments
            }
        }

        let path = (dataDir as NSString).expandingTildeInPath
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return LaunchOptions(
            dataDir: directory,
            nameOverride: nameOverride,
            portOverride: portOverride,
            hostOverride: hostOverride,
            allowedOverrides: allowedOverrides
        )
    }

    /// Auto-reply preset, reply defaults & network settings per data dir, so test instances keep their own choice.
    var autoReplyKey: String { "autoReply:" + (node?.config.dataDir.path ?? launchOptions?.dataDir.path ?? "") }
    var replyDefaultsKey: String { "replyDefaults:" + (node?.config.dataDir.path ?? launchOptions?.dataDir.path ?? "") }
    func networkSettingsKey(for dataDir: URL) -> String { "networkSettings:" + dataDir.path }

    private func loadNetworkSettings(for dataDir: URL) -> NetworkSettings {
        if let data = UserDefaults.standard.data(forKey: networkSettingsKey(for: dataDir)),
           let decoded = try? LocalAPI.decoder.decode(NetworkSettings.self, from: data) {
            return decoded
        }
        return NetworkSettings()
    }

    private func saveNetworkSettings(_ settings: NetworkSettings, for dataDir: URL) {
        if let data = try? LocalAPI.encoder.encode(settings) {
            UserDefaults.standard.set(data, forKey: networkSettingsKey(for: dataDir))
        }
    }

    private func buildNodeConfig(options: LaunchOptions, saved: NetworkSettings) -> NodeConfig {
        let resolvedName = options.nameOverride
            ?? saved.nodeName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            ?? Self.defaultSystemName
        var config = NodeConfig(dataDir: options.dataDir, name: resolvedName)
        config.peerPort = options.portOverride ?? saved.peerPort
        config.advertisedHost = options.hostOverride
            ?? saved.advertisedHost.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if let overrideRanges = options.allowedOverrides, !overrideRanges.isEmpty {
            config.allowedRanges = overrideRanges
        } else if !saved.extraAllowedRanges.isEmpty {
            config.allowedRanges = LAN.defaults + saved.extraAllowedRanges
        }
        return config
    }

    private func effectiveNetworkSettings(options: LaunchOptions, saved: NetworkSettings) -> NetworkSettings {
        NetworkSettings(
            nodeName: options.nameOverride ?? saved.nodeName,
            peerPort: options.portOverride ?? saved.peerPort,
            extraAllowedRanges: options.allowedOverrides ?? saved.extraAllowedRanges,
            advertisedHost: options.hostOverride ?? saved.advertisedHost
        )
    }

    private var isDefaultDataDir: Bool {
        let defaultPath = ("~/Library/Application Support/CollabInbox" as NSString).expandingTildeInPath
        let defaultURL = URL(fileURLWithPath: defaultPath, isDirectory: true).standardizedFileURL
        return node?.config.dataDir.standardizedFileURL == defaultURL
    }

    private var preferredCollabBinary: String {
        let bundled = MCPInstaller.defaultCollabBinary()
        if let link = MCPInstaller.ensureCLISymlink(targetBinary: bundled) {
            return link
        }
        return bundled
    }

    private func loadReplyDefaults(availableTools: [LocalAITool]) -> ReplyDefaults {
        if let data = UserDefaults.standard.data(forKey: replyDefaultsKey),
           let decoded = try? LocalAPI.decoder.decode(ReplyDefaults.self, from: data) {
            return decoded
        }
        if let legacy = UserDefaults.standard.string(forKey: autoReplyKey), !legacy.isEmpty {
            return ReplyDefaults(toolID: legacy, folderPath: nil, permission: .askEvery)
        }
        return ReplyDefaults(
            toolID: availableTools.first?.id,
            folderPath: nil,
            permission: .autoAI,
            autoApproveThreadFollowUps: true
        )
    }

    private func saveReplyDefaults(_ defaults: ReplyDefaults) {
        if let data = try? LocalAPI.encoder.encode(defaults) {
            UserDefaults.standard.set(data, forKey: replyDefaultsKey)
        }
        UserDefaults.standard.set(defaults.toolID, forKey: autoReplyKey)
    }

    private func requireNode() throws -> NodeHost {
        guard let node else { throw AppError.nodeUnavailable }
        return node
    }

    private func startNode() async throws {
        if launchOptions == nil {
            launchOptions = try Self.parseLaunchOptions(Array(CommandLine.arguments.dropFirst()))
        }
        guard let options = launchOptions else { throw AppError.invalidArguments }
        let savedNetwork = loadNetworkSettings(for: options.dataDir)
        model.networkSettings = effectiveNetworkSettings(options: options, saved: savedNetwork)
        if node == nil {
            let config = buildNodeConfig(options: options, saved: savedNetwork)
            model.myName = config.name
            node = try NodeHost(config: config, secrets: KeychainSecretStore(service: "CollabInbox " + config.dataDir.path))
        }
        let node = try requireNode()
        if !seededNotifications {
            // Read the persisted baseline before opening the peer listener.
            // ponytail: seen/unread sets live in memory; items from before launch count as read.
            let contacts = try await node.core.contacts()
            let requests = try await node.core.requests(direction: nil, status: nil)
            seenFriendRequests.formUnion(contacts.filter { $0.status == .pending }.map(\.id))
            seenRequests.formUnion(requests.filter { $0.direction == .incoming && $0.status == .awaitingApproval }.map(\.id))
            seenReplies.formUnion(requests.filter { $0.direction == .outgoing && $0.status == .sent }.map(\.id))
            seenHeld.formUnion(requests.filter { $0.direction == .incoming && $0.status == .held }.map(\.id))
            seededNotifications = true
        }
        await node.setOnChange { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        if await !node.isRunning {
            try await node.start()
        }
        let tools = await node.refreshDetectedTools()
        let defaults = loadReplyDefaults(availableTools: tools)
        await node.setReplyDefaults(defaults)
        let binary = preferredCollabBinary
        model.collabBinaryPath = binary
        if isDefaultDataDir {
            model.mcpClients = MCPInstaller.installAllDetected(binaryPath: binary, availableTools: tools)
        } else {
            model.mcpClients = MCPInstaller.status(availableTools: tools)
        }
    }

    @discardableResult
    private func setServiceRunning(_ running: Bool) -> Task<Void, Never>? {
        let previous = serviceTask
        let next = perform(running ? "无法启动协作服务。" : "无法停止协作服务。") { controller in
            await previous?.value
            guard !controller.isQuitting else { return }
            if running {
                do {
                    try await controller.startNode()
                } catch {
                    controller.model.serviceOnline = false
                    throw error
                }
            } else {
                await controller.node?.stop()
            }
        }
        serviceTask = next
        return next
    }

    private func refresh() {
        guard !isQuitting else { return }
        refreshPending = true
        guard refreshTask == nil else { return }
        refreshTask = Task {
            while refreshPending && !isQuitting {
                refreshPending = false
                await reloadModel()
            }
            refreshTask = nil
        }
    }

    private func reloadModel() async {
        let loginStatus = SMAppService.mainApp.status
        model.launchAtLogin = loginStatus == .enabled || loginStatus == .requiresApproval
        guard let node else { return }
        let running = await node.isRunning
        model.serviceOnline = running
        mainWindow?.title = model.myName.isEmpty ? "MyMCP" : "MyMCP · \(model.myName)"
        model.fingerprint = node.fingerprint
        model.address = running ? await node.address : ""
        cachedFriendLink = running ? await node.myLink.url : ""
        let auto = await node.autoReply
        let tools = await node.availableTools
        let defaults = await node.currentReplyDefaults
        model.availableAITools = tools
        model.replyDefaults = defaults
        model.autoReplyPreset = defaults.toolID
        model.autoReplyRunning = auto.running
        model.autoReplyErrors = auto.errors
        model.nearby = await node.nearby.map {
            NearbyPeer(name: $0.name, address: $0.address, fingerprint: $0.fingerprint)
        }

        let refreshError = "MyMCP 刷新失败。"
        do {
            let core = node.core
            let contacts = try await core.contacts()
            let requests = try await core.requests(direction: nil, status: nil)
            let incoming = requests.filter { $0.direction == .incoming }
            let outgoing = requests.filter { $0.direction == .outgoing }
            let sessions = try await core.activeGrants()
            let projects = try await core.projects()
            var replies: [String: Reply] = [:]
            var heldDrafts: [String: Draft] = [:]
            for request in requests {
                replies[request.id] = try await core.outgoingReply(request.id)
                if request.direction == .incoming && request.status == .held {
                    heldDrafts[request.id] = try await core.latestDraft(requestID: request.id)
                }
            }

            model.contacts = contacts
            model.incoming = incoming
            model.outgoing = outgoing
            model.replies = replies
            model.heldDrafts = heldDrafts
            model.sessions = sessions
            model.projects = projects
            model.threads = try await core.threads(includeArchived: true)
            model.topicStarts = try await core.topicStarts()
            if model.lastError == refreshError { model.lastError = nil }
            notifyNewItems(incoming: incoming, outgoing: outgoing, contacts: contacts)
            updateBadge()
        } catch {
            if model.lastError == nil { model.lastError = refreshError }
            logger.error("Inbox refresh failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func notifyNewItems(incoming: [Request], outgoing: [Request], contacts: [Contact]) {
        guard seededNotifications, !isQuitting else { return }

        for request in incoming where request.status == .awaitingApproval {
            guard seenRequests.insert(request.id).inserted else { continue }
            let sender = model.contactName(request.contactID)
            let title = request.project.isEmpty ? "\(sender) 发来一条提问" : "\(sender) 问 \(request.project)"
            postNotification(
                id: "approval-\(request.id)", contactID: request.contactID, threadID: request.threadID,
                title: title, body: String(request.question.prefix(80))
            )
        }
        for request in outgoing where request.status == .sent {
            guard seenReplies.insert(request.id).inserted else { continue }
            model.unreadReplies.insert(request.id)
            postNotification(id: "reply-\(request.id)", contactID: request.contactID, threadID: request.threadID,
                             title: "\(model.contactName(request.contactID)) 回复了你",
                             body: String((model.replies[request.id]?.body ?? request.question).prefix(80)))
        }
        for request in incoming where request.status == .held {
            guard seenHeld.insert(request.id).inserted else { continue }
            postNotification(id: "held-\(request.id)", contactID: request.contactID, threadID: request.threadID,
                             title: "回复已拦截，等你确认",
                             body: "发给 \(model.contactName(request.contactID)) 的回复疑似含敏感信息或超出目录范围。")
        }
        let failing = Set(model.autoReplyErrors.keys)
        seenFailures.formIntersection(failing)
        for request in incoming where failing.contains(request.id) {
            guard seenFailures.insert(request.id).inserted else { continue }
            postNotification(id: "autofail-\(request.id)", contactID: request.contactID, threadID: request.threadID,
                             title: "自动回复失败",
                             body: String((model.autoReplyErrors[request.id] ?? "").prefix(80)))
        }
        for contact in contacts where contact.status == .pending {
            guard seenFriendRequests.insert(contact.id).inserted else { continue }
            postNotification(id: "friend-\(contact.id)", contactID: nil, threadID: nil,
                             title: "\(contact.name) 请求添加好友",
                             body: "在 MyMCP 中查看。")
        }
    }

    private func updateBadge() {
        let count = model.attentionCount
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    private func copyPrompt(for requestID: String) async throws {
        let node = try requireNode()
        let request = try await node.core.request(requestID)
        let thread: ConversationThread? = if let tid = request.threadID { try? await node.core.thread(tid) } else { nil }
        guard let folder = try await node.resolveFolder(for: request, thread: thread) else { return }
        let history = try await node.core.history(contactID: request.contactID, before: requestID)
        let prompt = Prompt.answer(request: request, from: model.contactName(request.contactID), projectPath: folder,
                                   history: history)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
    }

    private func postNotification(id: String, contactID: String?, threadID: String? = nil, title: String, body: String) {
        Task {
            guard await notificationAuthorization?.value == true, !isQuitting else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            var info: [AnyHashable: Any] = [:]
            if let contactID { info["contactID"] = contactID }
            if let threadID { info["threadID"] = threadID }
            if !info.isEmpty { content.userInfo = info }
            do {
                try await UNUserNotificationCenter.current().add(
                    UNNotificationRequest(identifier: id, content: content, trigger: nil)
                )
            } catch {
                logger.error("Inbox notification failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    @discardableResult
    private func perform(
        _ failureMessage: String, _ operation: @escaping @MainActor (AppController) async throws -> Void
    ) -> Task<Void, Never>? {
        guard !isQuitting else { return nil }
        return Task {
            guard !isQuitting else { return }
            model.lastError = nil
            do {
                try await operation(self)
            } catch {
                model.lastError = (error as? AppError)?.message ?? failureMessage
                logger.error("Inbox action failed: \(String(describing: error), privacy: .private)")
            }
            refresh()
        }
    }
}

extension AppController {
    private func configureActions() {
        var actions = InboxActions()
        actions.decide = { [weak self] id, decision in
            self?.perform("无法处理请求。") { app in
                let node = try app.requireNode()
                _ = try await node.core.decide(requestID: id, decision, channel: .gui)
                await node.scheduleAutoReplies()
            }
        }
        actions.decideWithOptions = { [weak self] id, decision, folderPath, aiToolID in
            self?.perform("无法处理请求。") { app in
                let node = try app.requireNode()
                _ = try await node.core.decide(requestID: id, decision, channel: .gui,
                                               folderPath: folderPath, aiTool: aiToolID)
                await node.scheduleAutoReplies()
                // Manual answer: copy the prompt only now, so it names the folder that was just approved.
                if aiToolID == "manual", decision != .deny { try await app.copyPrompt(for: id) }
            }
        }
        actions.copyPrompt = { [weak self] id in
            self?.perform("无法生成提示词。") { app in try await app.copyPrompt(for: id) }
        }
        actions.createThread = { [weak self] contactID, title, project in
            let id = UUID().uuidString.lowercased()
            let now = Date()
            if let self {
                self.model.threads.insert(
                    ConversationThread(id: id, contactID: contactID, title: title, project: project, createdAt: now, updatedAt: now),
                    at: 0
                )
                self.model.pendingSelection = .thread(contactID: contactID, threadID: id)
                self.perform("无法新建话题。") { app in
                    _ = try await app.requireNode().core.createThread(contactID: contactID, title: title, project: project, id: id)
                }
            }
            return id
        }
        actions.startNewTopic = { [weak self] contactID in
            _ = self?.model.actions.createThread(contactID, "", "")
        }
        actions.renameThread = { [weak self] threadID, title in
            self?.perform("无法重命名话题。") { app in
                _ = try await app.requireNode().core.renameThread(threadID, title: title)
            }
        }
        actions.resetThreadSession = { [weak self] threadID in
            self?.perform("无法重置 AI 会话。") { app in
                try await app.requireNode().core.resetThreadSession(threadID)
            }
        }
        actions.archiveThread = { [weak self] threadID in
            self?.perform("无法归档话题。") { app in
                try await app.requireNode().core.archiveThread(threadID, archived: true)
            }
        }
        actions.unarchiveThread = { [weak self] threadID in
            self?.perform("无法恢复话题。") { app in
                let core = try app.requireNode().core
                let thread = try await core.thread(threadID)
                try await core.archiveThread(threadID, archived: false)
                app.model.pendingSelection = .thread(contactID: thread.contactID, threadID: threadID)
            }
        }
        actions.markRead = { [weak self] contactID in
            guard let self else { return }
            model.unreadReplies.subtract(model.outgoing.filter { $0.contactID == contactID }.map(\.id))
            updateBadge()
        }
        actions.markThreadRead = { [weak self] contactID, threadID in
            guard let self else { return }
            model.unreadReplies.subtract(
                model.outgoing.filter { $0.contactID == contactID && $0.threadID == threadID }.map(\.id)
            )
            updateBadge()
        }
        actions.replyManually = { [weak self] id, text in
            self?.perform("无法回复请求。") { app in
                _ = try await app.requireNode().core.answer(requestID: id, body: text, sources: [], author: .owner)
            }
        }
        actions.approveSend = { [weak self] id, hash in
            self?.perform("无法发送待审回复。") { app in
                _ = try await app.requireNode().core.approveSend(requestID: id, sha256: hash, channel: .gui)
            }
        }
        actions.rejectDraft = { [weak self] id in
            self?.perform("无法拒绝待审回复。") { app in
                _ = try await app.requireNode().core.rejectDraft(requestID: id, channel: .gui)
            }
        }
        actions.revokeGrant = { [weak self] id in
            self?.perform("无法撤销授权。") { app in
                let node = try app.requireNode()
                let revokedIDs = try await node.core.revokeGrant(id)
                await node.cancelAutoReplies(for: revokedIDs)
            }
        }
        actions.cancelOutgoing = { [weak self] id in
            self?.perform("无法取消提问。") { app in
                _ = try await app.requireNode().cancelOutgoing(id)
            }
        }
        actions.askInThread = { [weak self] id, threadID, project, question in
            self?.perform("无法发送提问。") { app in
                do {
                    let resolvedThreadID = threadID ?? UUID().uuidString.lowercased()
                    let req = try await app.requireNode().ask(
                        contactID: id, sessionID: "gui-" + id, project: project, question: question,
                        threadID: resolvedThreadID
                    )
                    if threadID == nil, let tid = req.threadID {
                        app.model.pendingSelection = .thread(contactID: id, threadID: tid)
                    }
                } catch CollabError.outOfScope {
                    app.model.lastError = "对方没有共享这个项目。"
                }
            }
        }
        actions.ask = { [weak self] id, project, question in
            let tid = self?.model.preferredThread(for: id)?.id
            self?.model.actions.askInThread(id, tid, project, question)
        }
        actions.setAutoReply = { [weak self] preset in
            self?.perform("无法设置自动回复。") { app in
                var updated = app.model.replyDefaults
                updated.toolID = preset
                app.saveReplyDefaults(updated)
                try await app.requireNode().setReplyDefaults(updated)
            }
        }
        actions.setReplyDefaults = { [weak self] defaults in
            self?.perform("无法保存默认设置。") { app in
                app.saveReplyDefaults(defaults)
                try await app.requireNode().setReplyDefaults(defaults)
            }
        }
        actions.refreshAITools = { [weak self] in
            self?.perform("无法检测本地 AI 工具。") { app in
                _ = try await app.requireNode().refreshDetectedTools()
            }
        }
        actions.pickFolder = { [weak self] onPicked in
            guard let self else { return }
            if let path = self.chooseFolder(prompt: "选择文件夹") {
                onPicked(path)
            }
        }
        actions.installMCP = { [weak self] clientID in
            self?.perform("无法配置 MCP。") { app in
                let binary = app.preferredCollabBinary
                app.model.collabBinaryPath = binary
                app.model.mcpClients = try MCPInstaller.install(
                    clientID: clientID, binaryPath: binary, availableTools: app.model.availableAITools
                )
            }
        }
        actions.installAllMCP = { [weak self] in
            self?.perform("无法自动接入 MCP。") { app in
                let binary = app.preferredCollabBinary
                app.model.collabBinaryPath = binary
                app.model.mcpClients = MCPInstaller.installAllDetected(
                    binaryPath: binary, availableTools: app.model.availableAITools
                )
            }
        }
        actions.uninstallMCP = { [weak self] clientID in
            self?.perform("无法移除 MCP 配置。") { app in
                app.model.mcpClients = try MCPInstaller.uninstall(
                    clientID: clientID, availableTools: app.model.availableAITools
                )
            }
        }
        actions.refreshMCPStatus = { [weak self] in
            guard let self else { return }
            self.model.collabBinaryPath = self.preferredCollabBinary
            self.model.mcpClients = MCPInstaller.status(availableTools: self.model.availableAITools)
        }
        actions.mcpSetupPrompt = { [weak self] in
            guard let self else { return "" }
            let dataDir = self.isDefaultDataDir ? nil : self.node?.config.dataDir.path
            return Prompt.mcpSetupPrompt(binaryPath: self.preferredCollabBinary, dataDir: dataDir)
        }
        actions.openMainWindow = { [weak self] in
            self?.showMainWindow()
        }
        actions.retryAutoReply = { [weak self] id in
            self?.perform("无法重试自动回复。") { app in try await app.requireNode().retryAutoReply(id) }
        }
        actions.retryWithOptions = { [weak self] id, folderPath, aiToolID in
            self?.perform("无法切换并重试自动回复。") { app in
                try await app.requireNode().retryAutoReply(id, folderPath: folderPath, aiTool: aiToolID)
            }
        }
        actions.stopAutoReply = { [weak self] id in
            self?.perform("无法停止自动回复。") { app in
                try await app.requireNode().stopAutoReply(id)
            }
        }
        actions.acceptFriend = { [weak self] id in
            self?.perform("无法接受好友请求。") { app in
                try await app.requireNode().acceptFriend(id)
            }
        }
        actions.rejectFriend = { [weak self] id in
            self?.perform("无法移除好友请求。") { app in
                try await app.requireNode().rejectFriend(id)
            }
        }
        actions.deleteFriend = { [weak self] id in
            self?.perform("无法删除好友。") { app in
                try await app.requireNode().deleteFriend(id)
                let ids = app.model.outgoing.filter { $0.contactID == id }.map(\.id)
                app.model.unreadReplies.subtract(ids)
            }
        }
        actions.blockFriend = { [weak self] id in
            self?.perform("无法屏蔽好友。") { app in
                try await app.requireNode().blockFriend(id)
                let ids = app.model.outgoing.filter { $0.contactID == id }.map(\.id)
                app.model.unreadReplies.subtract(ids)
            }
        }
        actions.unblockFriend = { [weak self] id in
            self?.perform("无法解除屏蔽。") { app in
                try await app.requireNode().unblockFriend(id)
            }
        }
        actions.setContactAlias = { [weak self] contactID, alias in
            self?.perform("无法保存好友备注。") { app in
                _ = try await app.requireNode().core.setContactAlias(contactID, alias: alias)
            }
        }
        actions.addNearby = { [weak self] peer in
            self?.perform("无法添加附近的好友。") { app in
                let link = FriendLink(name: peer.name, address: peer.address, fingerprint: peer.fingerprint)
                _ = try await app.requireNode().addFriend(link)
            }
        }
        actions.addFriendLink = { [weak self] url in
            self?.perform("无法添加好友。") { app in
                guard let link = FriendLink(url: url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw AppError.invalidFriendLink
                }
                _ = try await app.requireNode().addFriend(link)
            }
        }
        actions.myFriendLink = { [weak self] in self?.cachedFriendLink ?? "" }
        actions.addProject = { [weak self] in
            self?.perform("无法添加项目。") { app in try await app.addProject() }
        }
        actions.updateProject = { [weak self] project in
            self?.perform("无法保存共享目录。") { app in
                let core = try app.requireNode().core
                var clean = project
                clean.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
                clean.description = project.description.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.name.isEmpty, !clean.path.isEmpty else {
                    throw AppError.projectNotFound
                }
                do {
                    try await core.upsertProject(clean)
                } catch {
                    if String(describing: error).contains("UNIQUE") {
                        throw AppError.duplicateProjectName
                    }
                    throw error
                }
            }
        }
        actions.deleteProject = { [weak self] id in
            self?.perform("无法移除共享目录。") { app in
                try await app.requireNode().core.deleteProject(id)
            }
        }
        actions.setProjectExposed = { [weak self] id, exposed in
            self?.perform("无法更新项目共享状态。") { app in
                let core = try app.requireNode().core
                guard var project = try await core.projects().first(where: { $0.id == id }) else {
                    throw AppError.projectNotFound
                }
                project.exposed = exposed
                try await core.upsertProject(project)
            }
        }
        actions.saveNetworkSettings = { [weak self] settings in
            self?.perform("无法保存网络设置。") { app in
                try await app.applyNetworkSettings(settings)
            }
        }
        actions.setServiceRunning = { [weak self] running in self?.setServiceRunning(running) }
        actions.setLaunchAtLogin = { [weak self] enabled in
            self?.perform("无法更改登录时启动设置。") { app in try app.setLaunchAtLogin(enabled) }
        }
        actions.checkForUpdates = { [weak self] in
            Task { await self?.checkForUpdates() }
        }
        actions.installUpdate = { [weak self] in
            Task { await self?.installUpdate() }
        }
        actions.quit = { [weak self] in self?.quit() }
        model.actions = actions
    }

    private func checkForUpdates() async {
        guard !isQuitting, model.updateState != .checking, model.updateState != .installing else { return }
        model.updateState = .checking
        do {
            let release = try await Updater.latestRelease()
            guard !isQuitting else { return }
            if Updater.isNewer(release.version, than: model.appVersion) {
                availableRelease = release
                model.availableUpdate = AppUpdate(version: release.version, notes: release.notes, pageURL: release.pageURL)
                model.updateState = .idle
            } else {
                markUpToDate()
            }
        } catch UpdateError.http(404) {
            if !isQuitting { markUpToDate() }
        } catch {
            if !isQuitting { model.updateState = .failed("无法检查更新，请稍后重试。") }
            logger.error("Update check failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func markUpToDate() {
        availableRelease = nil
        model.availableUpdate = nil
        model.updateState = .upToDate
    }

    private func installUpdate() async {
        guard !isQuitting, model.updateState != .checking, model.updateState != .installing,
              let release = availableRelease else { return }
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else {
            NSWorkspace.shared.open(release.pageURL)
            return
        }
        model.updateState = .installing
        do {
            try await Updater.install(release, replacing: app)
            quit()
        } catch {
            guard !isQuitting else { return }
            model.updateState = .failed("自动更新失败，请手动下载。")
            logger.error("Update installation failed: \(String(describing: error), privacy: .private)")
            NSWorkspace.shared.open(release.pageURL)
        }
    }

    private func chooseFolder(prompt: String) -> String? {
        guard !isChoosingProject else { return nil }
        isChoosingProject = true
        defer { isChoosingProject = false }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        NSApp.activate()
        guard panel.runModal() == .OK, let folder = panel.url, !isQuitting else { return nil }
        return folder.path
    }

    private func addProject() async throws {
        let core = try requireNode().core
        guard let folderPath = chooseFolder(prompt: "添加项目") else { return }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)

        let base = folder.lastPathComponent
        let names = Set(try await core.projects().map(\.name))
        var name = base
        var suffix = 2
        while names.contains(name) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        try await core.upsertProject(Project(id: UUID().uuidString, name: name, description: "", path: folder.path))
    }

    private func setLaunchAtLogin(_ enabled: Bool) throws {
        let login = SMAppService.mainApp
        let status = login.status
        let isRegistered = status == .enabled || status == .requiresApproval
        if enabled && !isRegistered {
            try login.register()
        } else if !enabled && isRegistered {
            try login.unregister()
        }
        if enabled && login.status == .requiresApproval {
            throw AppError.loginNeedsApproval
        }
    }

    private func applyNetworkSettings(_ raw: NetworkSettings) async throws {
        guard (1...65535).contains(raw.peerPort) else {
            throw AppError.invalidNetworkSettings("端口必须在 1 到 65535 之间。")
        }
        let cleanedRanges = raw.extraAllowedRanges
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let bad = cleanedRanges.first(where: { !LAN.isValidCIDR($0) }) {
            throw AppError.invalidNetworkSettings("允许网段格式无效：\(bad)")
        }
        let cleanHost = raw.advertisedHost?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedHost = (cleanHost?.isEmpty == false) ? cleanHost : nil
        if let normalizedHost {
            let invalid = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/:?"))
            if normalizedHost.rangeOfCharacter(from: invalid) != nil {
                throw AppError.invalidNetworkSettings("对外地址只需填写主机名或 IP。")
            }
        }
        let cleanName = raw.nodeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedName = (cleanName?.isEmpty == false) ? cleanName : nil

        let normalized = NetworkSettings(
            nodeName: normalizedName,
            peerPort: raw.peerPort,
            extraAllowedRanges: cleanedRanges,
            advertisedHost: normalizedHost
        )

        if launchOptions == nil {
            launchOptions = try Self.parseLaunchOptions(Array(CommandLine.arguments.dropFirst()))
        }
        guard var options = launchOptions else { throw AppError.invalidArguments }
        options.nameOverride = nil
        options.portOverride = nil
        options.hostOverride = nil
        options.allowedOverrides = nil
        launchOptions = options

        saveNetworkSettings(normalized, for: options.dataDir)
        model.networkSettings = normalized
        model.myName = normalizedName ?? Self.defaultSystemName

        let wasRunning = if let node { await node.isRunning } else { false }
        await node?.stop()
        node = nil
        if wasRunning {
            try await startNode()
        }
    }

    private func confirmOpenedLinks() {
        guard launchFinished, !isConfirmingLinks, !isQuitting, !openedURLs.isEmpty else { return }
        isConfirmingLinks = true
        let url = openedURLs.removeFirst()
        perform("无法添加好友。") { app in
            defer {
                app.isConfirmingLinks = false
                app.confirmOpenedLinks()
            }
            guard let link = FriendLink(url: url.absoluteString) else { throw AppError.invalidFriendLink }
            let alert = NSAlert()
            alert.messageText = "添加 \(link.name) 为好友？"
            alert.informativeText = "\(link.address)\n指纹 \(link.fingerprint.prefix(12))"
            alert.addButton(withTitle: "添加")
            alert.addButton(withTitle: "取消")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn, !app.isQuitting else { return }
            _ = try await app.requireNode().addFriend(link)
        }
    }

    private func quit() {
        guard !isQuitting else { return }
        isQuitting = true
        refreshTimer?.invalidate()
        automaticUpdateTask?.cancel()
        Task {
            await serviceTask?.value
            await node?.stop()
            NSApp.terminate(nil)
        }
    }
}
