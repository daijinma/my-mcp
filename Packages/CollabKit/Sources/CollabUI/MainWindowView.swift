import CollabCore
import SwiftUI

/// Spacious, minimalist two-column macOS window for MyMCP.
public struct MainWindowView: View {
    @Bindable var model: InboxModel
    @State private var selection: WorkspaceSelection?
    private let snapshotRender: Bool

    public init(
        model: InboxModel,
        initialSelection: WorkspaceSelection? = nil,
        snapshotRender: Bool = false
    ) {
        self.model = model
        _selection = State(initialValue: initialSelection)
        self.snapshotRender = snapshotRender
    }

    public var body: some View {
        let snapshotHeight: CGFloat = selection == .settings ? 760 : 580

        HStack(spacing: 0) {
            WorkspaceSidebar(model: model, selection: $selection)
                .frame(width: 232)

            Divider()

            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(
            minWidth: snapshotRender ? 800 : 700,
            idealWidth: 800,
            maxWidth: snapshotRender ? 800 : .infinity,
            minHeight: snapshotRender ? snapshotHeight : 480,
            idealHeight: 580,
            maxHeight: snapshotRender ? snapshotHeight : .infinity
        )
        .background {
            if snapshotRender {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .environment(\.isSnapshotRender, snapshotRender)
        .onAppear {
            consumePendingSelection()
            ensureSelection()
        }
        .onChange(of: model.pendingSelection) { _, _ in consumePendingSelection() }
        .onChange(of: model.activeContacts.map(\.id)) { _, _ in ensureSelection() }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selection {
        case .friend(let contactID) where model.contacts.contains(where: { $0.id == contactID }):
            FriendConversationPane(model: model, contactID: contactID)
                .id(contactID)
        case .settings:
            WorkspaceSettingsPane(model: model)
        case .projects:
            WorkspaceProjectsPane(model: model)
        default:
            if let first = model.activeContacts.first {
                FriendConversationPane(model: model, contactID: first.id)
                    .id(first.id)
            } else {
                WorkspaceEmptyPane(
                    model: model,
                    onOpenSettings: { selection = .settings }
                )
            }
        }
    }

    private func consumePendingSelection() {
        guard let pending = model.pendingSelection else { return }
        selection = pending
        model.pendingSelection = nil
    }

    private func ensureSelection() {
        if selection == nil, let first = model.activeContacts.first {
            selection = .friend(first.id)
        } else if case .friend(let id) = selection,
                  !model.activeContacts.contains(where: { $0.id == id }) {
            selection = model.activeContacts.first.map { .friend($0.id) }
        }
    }
}

// MARK: - Left Sidebar

private struct WorkspaceSidebar: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    @Binding var selection: WorkspaceSelection?

    @State private var showAddLink = false
    @State private var linkInput = ""
    @State private var copiedLink = false

    private var effectivePermission: PermissionMode {
        if model.replyDefaults.permission == .allowToday, !model.replyDefaults.allowsAutoProcess() {
            return .askEvery
        }
        return model.replyDefaults.permission
    }

    var body: some View {
        VStack(spacing: 0) {
            identityHeader
            Divider()

            if showAddLink {
                addLinkBar
                Divider()
            }

            if !model.serviceOnline {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.slash")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("服务已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("启动") { model.actions.setServiceRunning(true) }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.blue)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.secondary.opacity(0.08))
                Divider()
            }

            if isSnapshotRender {
                sidebarListContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipped()
            } else {
                ScrollView {
                    sidebarListContent
                }
            }

            if let update = model.availableUpdate {
                UpdateBanner(title: "新版本 v\(update.version)", model: model)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            Divider()
            footerNav
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private var sidebarListContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.pendingContacts.isEmpty {
                pendingSection
            }

            friendsSection

            if !model.nearby.isEmpty {
                nearbySection
            }
        }
        .padding(10)
    }

    private var identityHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.myName.isEmpty ? "MyMCP" : model.myName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    OnlineDot(online: model.serviceOnline)
                    Text(model.serviceOnline ? "在线" : "已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)

            Button {
                let link = model.actions.myFriendLink()
                if !link.isEmpty {
                    Pasteboard.copy(link)
                    copiedLink = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedLink = false
                    }
                }
            } label: {
                Image(systemName: copiedLink ? "checkmark" : "link")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(copiedLink ? .green : .secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(copiedLink ? "已复制我的链接" : "复制我的好友链接")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showAddLink.toggle()
                }
            } label: {
                Image(systemName: showAddLink ? "xmark" : "person.badge.plus")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showAddLink ? Color.accentColor : .secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("通过链接添加好友")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    private var addLinkBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("粘贴 collabinbox:// 链接", text: $linkInput)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit(submitLink)
            HStack {
                Spacer()
                Button("添加", action: submitLink)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
    }

    private func submitLink() {
        let trimmed = linkInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.actions.addFriendLink(trimmed)
        linkInput = ""
        showAddLink = false
    }

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("好友申请")
                .padding(.horizontal, 4)
            ForEach(model.pendingContacts) { contact in
                VStack(alignment: .leading, spacing: 6) {
                    Text(contact.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(UIFormat.shortFingerprint(contact.nodeID))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .help("对方证书指纹，可与对方核对")
                    HStack(spacing: 6) {
                        Button("拒绝") { model.actions.rejectFriend(contact.id) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("接受") { model.actions.acceptFriend(contact.id) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var friendsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("好友")
                .padding(.horizontal, 4)

            if model.activeContacts.isEmpty && model.requestedContacts.isEmpty {
                Text("暂无好友")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
            } else {
                ForEach(model.activeContacts) { contact in
                    let isSelected = selection == .friend(contact.id)
                    let waiting = model.waitingCount(contact.id)
                    let unread = model.unreadCount(contact.id)
                    let lastMsg = model.timeline(for: contact.id).last

                    Button {
                        selection = .friend(contact.id)
                    } label: {
                        HStack(spacing: 8) {
                            OnlineDot(online: UIFormat.isOnline(contact.lastSeenAt), size: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(contact.name)
                                    .font(.callout.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(lastMsg?.question ?? UIFormat.onlineLabel(contact.lastSeenAt))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if waiting + unread > 0 {
                                // Red: something waits for my decision. Blue: only new replies to read.
                                Text("\(waiting + unread)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(waiting > 0 ? Color.red : Color.blue, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                ForEach(model.requestedContacts) { contact in
                    HStack(spacing: 6) {
                        OnlineDot(online: false)
                        Text(contact.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("待确认")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Button("取消") { model.actions.rejectFriend(contact.id) }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                }
            }
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("附近")
                .padding(.horizontal, 4)
            ForEach(model.nearby) { peer in
                HStack(spacing: 6) {
                    Text(peer.name)
                        .font(.caption)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("添加") { model.actions.addNearby(peer) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
        }
    }

    private var footerNav: some View {
        let allMCPReady = model.mcpDetectedCount > 0 && model.mcpInstalledCount == model.mcpDetectedCount
        return VStack(spacing: 2) {
            sidebarNavRow(
                title: "设置与 MCP",
                icon: "slider.horizontal.3",
                badge: model.mcpDetectedCount > 0
                    ? "MCP \(model.mcpInstalledCount)/\(model.mcpDetectedCount)"
                    : effectivePermission.zhTitle,
                badgeTint: allMCPReady ? .green : (model.mcpDetectedCount > 0 ? .orange : .secondary),
                selected: selection == .settings
            ) {
                selection = .settings
            }

            sidebarNavRow(
                title: "共享目录",
                icon: "folder",
                badge: "\(model.projects.count)",
                badgeTint: .secondary,
                selected: selection == .projects
            ) {
                selection = .projects
            }
        }
        .padding(8)
    }

    private func sidebarNavRow(
        title: String, icon: String, badge: String, badgeTint: Color,
        selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.callout.weight(selected ? .medium : .regular))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text(badge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(badgeTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeTint.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                selected ? Color.accentColor.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Right Pane: Unified Friend Conversation

private struct FriendConversationPane: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    let contactID: String

    @Environment(\.controlActiveState) private var activeState
    @State private var askProject = ""
    @State private var askText = ""
    @State private var toastText: String?

    private var contact: Contact? {
        model.contacts.first { $0.id == contactID }
    }

    private var activeGrants: [Grant] {
        model.activeSessionGrants(for: contactID)
    }

    private var timeline: [Request] {
        model.timeline(for: contactID)
    }

    /// First message of the current topic; the divider goes above it (or at the end if nothing came yet).
    private var topicStart: (date: Date, firstID: String?)? {
        model.topicStarts[contactID].map { start in (start, timeline.first { $0.createdAt >= start }?.id) }
    }

    private func topicDivider(_ date: Date) -> some View {
        HStack(spacing: 8) {
            VStack { Divider() }
            Text("新话题 · \(UIFormat.relativeAgo(from: date))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
            VStack { Divider() }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func timelineRows(_ items: [Request]) -> some View {
        ForEach(items) { req in
            if let start = topicStart, start.firstID == req.id { topicDivider(start.date) }
            timelineItem(req)
                .id(req.id)
        }
        if let start = topicStart, start.firstID == nil, !items.isEmpty { topicDivider(start.date) }
    }

    /// Replies count as read once this conversation is on screen in the key window.
    private func markReadIfVisible() {
        guard !isSnapshotRender, activeState == .key, model.unreadCount(contactID) > 0 else { return }
        model.actions.markRead(contactID)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

            if let error = model.lastError, !error.isEmpty {
                inlineBanner(message: error, tint: .red, icon: "exclamationmark.circle.fill") {
                    model.lastError = nil
                }
                Divider()
            } else if let toast = toastText {
                inlineBanner(message: toast, tint: .green, icon: "checkmark.circle.fill") {
                    toastText = nil
                }
                Divider()
            }

            if !activeGrants.isEmpty {
                grantsStrip
                Divider()
            }

            if isSnapshotRender {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 12) {
                            timelineRows(Array(timeline.suffix(3)))
                        }
                        .padding(16)
                    }
                    .clipped()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if timeline.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.title2)
                                        .foregroundStyle(.tertiary)
                                    Text("还没有对话记录")
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Text("直接在下方输入问题发给 \(contact?.name ?? "对方")，无需对方提前共享目录。")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 64)
                            } else {
                                timelineRows(timeline)
                            }
                        }
                        .padding(16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onAppear { scrollToLatest(proxy) }
                    .onChange(of: timeline.last?.id) { _, _ in scrollToLatest(proxy) }
                }
            }

            Divider()
            composerBar
        }
        .onAppear(perform: markReadIfVisible)
        .onChange(of: model.unreadCount(contactID)) { _, _ in markReadIfVisible() }
        .onChange(of: activeState) { _, _ in markReadIfVisible() }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        if let lastID = timeline.last?.id {
            proxy.scrollTo(lastID, anchor: .bottom)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(contact?.name ?? model.contactName(contactID))
                .font(.title3.weight(.semibold))
                .lineLimit(1)

            if let contact {
                HStack(spacing: 5) {
                    OnlineDot(online: UIFormat.isOnline(contact.lastSeenAt))
                    Text(UIFormat.onlineLabel(contact.lastSeenAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let contact, !contact.directory.isEmpty {
                Text("共享项目：\(contact.directory.map(\.name).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Button {
                model.actions.startNewTopic(contactID)
                toastText = "已开始新话题，之前的对话不再带入 AI 上下文"
            } label: {
                Label("新话题", systemImage: "plus.bubble")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(timeline.isEmpty)
            .help("之后双方 AI 回答时不再带入之前的问答。你下次提问时，对方那边也会一起开始新话题。")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var grantsStrip: some View {
        VStack(spacing: 4) {
            ForEach(activeGrants) { grant in
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundStyle(.blue)
                    Text(grantSummary(grant))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Button("撤销授权") {
                        model.actions.revokeGrant(grant.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Color.blue.opacity(0.06))
    }

    private func grantSummary(_ grant: Grant) -> String {
        let scope: String
        if let folder = grant.folderPath, !folder.isEmpty {
            scope = model.folderDisplayName(folder)
        } else if !grant.project.isEmpty {
            scope = grant.project
        } else {
            scope = "全部消息"
        }
        let kind: String = switch grant.kind {
        case .always: "全AI自动"
        case .today: "今天允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        case .temporary: "临时允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        default: "本会话允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        }
        if let tool = grant.aiTool, !tool.isEmpty {
            return "\(scope) · \(kind) · \(model.aiToolTitle(tool))"
        }
        return "\(scope) · \(kind)"
    }

    @ViewBuilder
    private func timelineItem(_ req: Request) -> some View {
        if req.direction == .incoming {
            WorkspaceIncomingCard(
                model: model,
                request: req,
                senderName: contact?.name ?? model.contactName(contactID),
                onToast: showToast
            )
        } else {
            WorkspaceOutgoingCard(
                model: model,
                request: req,
                recipientName: contact?.name ?? model.contactName(contactID),
                onToast: showToast
            )
        }
    }

    private var composerBar: some View {
        let projects = contact?.directory ?? []
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .bottom, spacing: 8) {
            if !projects.isEmpty {
                if isSnapshotRender {
                    Text(askProject.isEmpty ? "自由提问" : askProject)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Picker("项目", selection: $askProject) {
                        Text("自由提问").tag("")
                        ForEach(projects, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .controlSize(.regular)
                    .fixedSize()
                }
            }

            if isSnapshotRender {
                Text("给 \(contact?.name ?? "对方") 发消息，回车发送…")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            } else {
                TextField("给 \(contact?.name ?? "对方") 发消息，回车发送…", text: $askText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
            }

            Button("发送", action: send)
                .buttonStyle(.borderedProminent)
                .disabled(question.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        .onAppear {
            if !askProject.isEmpty && !projects.contains(where: { $0.name == askProject }) {
                askProject = ""
            }
        }
    }

    private func send() {
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let projects = contact?.directory ?? []
        let project = projects.contains(where: { $0.name == askProject }) ? askProject : ""
        model.actions.ask(contactID, project, question)
        askText = ""
    }

    private func showToast(_ message: String) {
        toastText = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if toastText == message { toastText = nil }
        }
    }

    private func inlineBanner(message: String, tint: Color, icon: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
            Text(message)
                .font(.caption)
                .foregroundStyle(tint)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(tint.opacity(0.08))
    }
}

// MARK: - Workspace Outgoing Card (My Question + Received Reply + Copy to AI)

private struct WorkspaceOutgoingCard: View {
    @Bindable var model: InboxModel
    let request: Request
    let recipientName: String
    let onToast: (String) -> Void

    @State private var copied = false

    private var reply: Reply? { model.replies[request.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("我问 \(recipientName)", systemImage: "paperplane.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                if !request.project.isEmpty {
                    Text(request.project)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
                StatusChip(status: request.status)
                Text(UIFormat.relativeAgo(from: request.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(request.question)
                .font(.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let reply {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(reply.body)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if !reply.sources.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(reply.sources.map(\.formatted).joined(separator: "  ·  "))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    HStack(spacing: 8) {
                        if model.mcpInstalledCount > 0 {
                            Text("已接入 MCP，你的 AI 也可直接读取")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Button {
                            let handoff = Prompt.handoffToAI(
                                from: recipientName,
                                project: request.project,
                                question: request.question,
                                answer: reply.body,
                                sources: reply.sources
                            )
                            Pasteboard.copy(handoff)
                            copied = true
                            onToast("已复制问答，可直接粘贴给你的 AI 继续工作")
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已复制给 AI" : "复制给我的 AI",
                                  systemImage: copied ? "checkmark" : "sparkles")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else if !request.status.isTerminal {
                HStack(spacing: 6) {
                    SmallProgressIndicator(size: .mini)
                    Text(request.status == .processing ? "对方 AI 正在回答…" : "等待对方批准…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 1)
        )
    }
}

// MARK: - Workspace Incoming Card (Spacious Permission Controls)

private struct WorkspaceIncomingCard: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    let request: Request
    let senderName: String
    let onToast: (String) -> Void

    @State private var selectedToolID: String
    @State private var selectedFolderPath: String
    @State private var showApprovalOptions: Bool
    @State private var manualReplyExpanded = false
    @State private var manualReplyText = ""
    @State private var sentExpanded = false

    init(model: InboxModel, request: Request, senderName: String, onToast: @escaping (String) -> Void) {
        self.model = model
        self.request = request
        self.senderName = senderName
        self.onToast = onToast

        var toolID = ""
        if let requestTool = request.aiTool, !requestTool.isEmpty {
            toolID = requestTool == "manual" ? "" : requestTool
        } else if let defaultTool = model.replyDefaults.toolID,
                  model.availableAITools.contains(where: { $0.id == defaultTool }) {
            toolID = defaultTool
        }

        let folderPath: String
        if let folder = request.folderPath, !folder.isEmpty {
            folderPath = folder
        } else if !request.project.isEmpty,
                  let matched = model.projects.first(where: { $0.name == request.project }) {
            folderPath = matched.path
        } else if let folder = model.replyDefaults.folderPath, !folder.isEmpty {
            folderPath = folder
        } else {
            folderPath = model.projects.first?.path ?? ""
        }

        _selectedToolID = State(initialValue: toolID)
        _selectedFolderPath = State(initialValue: folderPath)
        _showApprovalOptions = State(initialValue: folderPath.isEmpty)
    }

    private var heldDraft: Draft? { model.heldDrafts[request.id] }

    private var scopeLabel: String {
        if !request.project.isEmpty { return request.project }
        if let folder = request.folderPath, !folder.isEmpty { return model.folderDisplayName(folder) }
        return "自由提问"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("\(senderName) 提问")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(scopeLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                Spacer()
                if request.status.isTerminal || request.status == .draftReady {
                    StatusChip(status: request.status)
                }
                Text(UIFormat.relativeAgo(from: request.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(request.question)
                .font(.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            switch request.status {
            case .awaitingApproval, .received:
                approvalPanel
            case .processing:
                processingPanel
            case .held:
                heldPanel
            case .sent:
                sentPanel
            default:
                EmptyView()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            request.status == .held ? Color.red.opacity(0.04) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(request.status == .held ? Color.red.opacity(0.28) : Color.primary.opacity(0.09), lineWidth: 1)
        )
        .onChange(of: model.availableAITools.map(\.id)) { _, _ in
            if selectedToolID.isEmpty,
               let defTool = model.replyDefaults.toolID,
               model.availableAITools.contains(where: { $0.id == defTool }) {
                selectedToolID = defTool
            }
        }
    }

    private var approvalPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if selectedFolderPath.isEmpty {
                    Text("请先选择文件夹")
                        .foregroundStyle(.secondary)
                } else {
                    Text("由 \(model.aiToolTitle(selectedToolID)) 在 \(model.folderDisplayName(selectedFolderPath)) 中回答")
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button("更改") { showApprovalOptions.toggle() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .font(.callout)

            if showApprovalOptions {
                approvalOptions
            }

            HStack(spacing: 8) {
                Spacer(minLength: 4)

                Button("拒绝") {
                    model.actions.decideWithOptions(request.id, .deny, nil, nil)
                }
                .buttonStyle(.bordered)

                approvalAction
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedFolderPath.isEmpty)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var approvalOptions: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text("AI")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if isSnapshotRender {
                    Text(model.aiToolTitle(selectedToolID))
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Picker("AI 工具", selection: $selectedToolID) {
                        Text("手动（仅复制）").tag("")
                        ForEach(model.availableAITools) { tool in
                            Text(tool.title).tag(tool.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
            }

            HStack(spacing: 6) {
                Text("文件夹")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if isSnapshotRender {
                    Text(selectedFolderPath.isEmpty ? "选择文件夹…" : model.folderDisplayName(selectedFolderPath))
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Menu {
                        if !model.projects.isEmpty {
                            ForEach(model.projects) { project in
                                Button {
                                    selectedFolderPath = project.path
                                } label: {
                                    if selectedFolderPath == project.path {
                                        Label(project.name, systemImage: "checkmark")
                                    } else {
                                        Text(project.name)
                                    }
                                }
                            }
                            Divider()
                        }
                        Button("选择其他文件夹…") {
                            model.actions.pickFolder { path in
                                selectedFolderPath = path
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.caption2)
                            Text(selectedFolderPath.isEmpty ? "选择文件夹…" : model.folderDisplayName(selectedFolderPath))
                                .lineLimit(1)
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                }
            }

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var approvalAction: some View {
        let title = selectedToolID.isEmpty ? "允许并复制提示词" : "允许并回复"
        if isSnapshotRender {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(selectedFolderPath.isEmpty ? Color.secondary : Color.white)
            .background(
                selectedFolderPath.isEmpty ? Color.secondary.opacity(0.12) : Color.accentColor,
                in: RoundedRectangle(cornerRadius: 5)
            )
        } else {
            Menu {
                Button("今天内都自动回复") { approve(PermissionMode.allowToday.decision) }
                Button("以后都自动回复") { approve(PermissionMode.autoAI.decision) }
            } label: {
                Text(title)
            } primaryAction: {
                approve(.allowOnce)
            }
        }
    }

    private func approve(_ decision: Decision) {
        guard !selectedFolderPath.isEmpty else { return }
        let toolArg = selectedToolID.isEmpty ? "manual" : selectedToolID
        model.actions.decideWithOptions(request.id, decision, selectedFolderPath, toolArg)
        if selectedToolID.isEmpty {
            // The app copies the prompt once the decision is stored (it must name the approved folder).
            onToast("提示词已复制，粘贴到 AI 工具中即可回复")
        }
    }

    private var processingPanel: some View {
        let isRunning = model.autoReplyRunning.contains(request.id)
        let currentTool = (request.aiTool == "manual" ? "" : (request.aiTool ?? ""))
        let currentFolder = request.folderPath
            ?? model.projects.first(where: { $0.name == request.project })?.path
            ?? ""
        let selectionChanged = selectedToolID != currentTool || (!selectedFolderPath.isEmpty && selectedFolderPath != currentFolder)

        return VStack(alignment: .leading, spacing: 8) {
            // Inline tool & folder switcher so the owner can recover immediately if a CLI isn't logged in or hangs.
            if !isSnapshotRender {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Picker("AI 工具", selection: $selectedToolID) {
                            Text("手动（仅复制）").tag("")
                            ForEach(model.availableAITools) { tool in
                                Text(tool.title).tag(tool.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                    }

                    Menu {
                        if !model.projects.isEmpty {
                            ForEach(model.projects) { project in
                                Button {
                                    selectedFolderPath = project.path
                                } label: {
                                    if selectedFolderPath == project.path {
                                        Label(project.name, systemImage: "checkmark")
                                    } else {
                                        Text(project.name)
                                    }
                                }
                            }
                            Divider()
                        }
                        Button("选择其他文件夹…") {
                            model.actions.pickFolder { path in
                                selectedFolderPath = path
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.caption2)
                            Text(selectedFolderPath.isEmpty ? "选择文件夹…" : model.folderDisplayName(selectedFolderPath))
                                .lineLimit(1)
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()

                    Spacer(minLength: 4)

                    if selectionChanged || model.autoReplyErrors[request.id] != nil || !isRunning {
                        Button(selectedToolID.isEmpty ? "改为手动" : (selectionChanged ? "用此 AI 重试" : "重试")) {
                            let toolArg = selectedToolID.isEmpty ? "manual" : selectedToolID
                            let folderArg = selectedFolderPath.isEmpty ? nil : selectedFolderPath
                            model.actions.retryWithOptions(request.id, folderArg, toolArg)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(selectedFolderPath.isEmpty && !selectedToolID.isEmpty)
                    }
                }
            }

            HStack(spacing: 8) {
                if isRunning {
                    SmallProgressIndicator(size: .mini)
                    Text("AI 正在阅读目录并回复…").font(.caption).foregroundStyle(.blue)
                    Button("停止") {
                        model.actions.stopAutoReply(request.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if let error = model.autoReplyErrors[request.id] {
                    Label("自动回复失败：\(error)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("等待 AI 回复", systemImage: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                Spacer()
                Button("复制提示词") { copyPrompt() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button(manualReplyExpanded ? "收起手动" : "手动回复") {
                    manualReplyExpanded.toggle()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if manualReplyExpanded {
                HStack(spacing: 6) {
                    TextField("输入回复内容…", text: $manualReplyText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit(sendManual)
                    Button("发送", action: sendManual)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(manualReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func sendManual() {
        let text = manualReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.actions.replyManually(request.id, text)
        manualReplyText = ""
        manualReplyExpanded = false
    }

    private var heldPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                let summary = (heldDraft?.flags ?? []).map(\.summaryText).joined(separator: "；")
                Text(summary.isEmpty ? "回复已被安全检查拦截，请确认后再发送" : "已拦截：\(summary)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
            }
            if let draft = heldDraft {
                let draftText = Text(draft.body)
                    .font(.caption)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Group {
                    if isSnapshotRender {
                        draftText
                    } else {
                        ScrollView { draftText }
                            .frame(maxHeight: 110)
                    }
                }
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

                HStack {
                    Button("拒绝") { model.actions.rejectDraft(request.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                    Button("仍然发送") { model.actions.approveSend(request.id, draft.sha256) }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var sentPanel: some View {
        if let reply = model.replies[request.id] {
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text(reply.body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(sentExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                if reply.body.count > 120 {
                    Button(sentExpanded ? "收起" : "展开完整回复") {
                        sentExpanded.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.blue)
                }
            }
        }
    }

    private func copyPrompt() {
        model.actions.copyPrompt(request.id)
        onToast("提示词已复制，粘贴到 AI 工具中即可回复")
    }
}

// MARK: - Right Pane: Settings & MCP

private struct WorkspaceSettingsPane: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    @State private var copiedPrompt = false

    private var defaults: ReplyDefaults { model.replyDefaults }

    private var effectivePermission: PermissionMode {
        if defaults.permission == .allowToday, !defaults.allowsAutoProcess() {
            return .askEvery
        }
        return defaults.permission
    }

    private var selectedToolBinding: Binding<String> {
        Binding(
            get: { defaults.toolID ?? "" },
            set: { newValue in
                var updated = defaults
                updated.toolID = newValue.isEmpty ? nil : newValue
                model.actions.setReplyDefaults(updated)
            }
        )
    }

    private var hasUninstalledDetectedMCP: Bool {
        model.mcpClients.contains { $0.detected && !$0.installed }
    }

    var body: some View {
        Group {
            if isSnapshotRender {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        settingsContent
                    }
                    .clipped()
            } else {
                ScrollView {
                    settingsContent
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设置与 MCP")
                    .font(.title3.weight(.semibold))
                Text("配置收到好友消息时的默认行为，以及本机 AI 客户端的 MCP 接入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Section 1: MCP Integration
            mcpCard

            // Section 2: Default Reply Behavior
            defaultsCard

            // Section 3: General
            generalCard
        }
        .padding(20)
        .frame(maxWidth: 560, alignment: .leading)
    }

    private var mcpCard: some View {
        CardBox {
            HStack(spacing: 8) {
                Label("本机 AI MCP 接入", systemImage: "bolt.horizontal.circle")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button {
                    let prompt = model.actions.mcpSetupPrompt()
                    if !prompt.isEmpty {
                        Pasteboard.copy(prompt)
                        copiedPrompt = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedPrompt = false
                        }
                    }
                } label: {
                    Label(copiedPrompt ? "已复制提示词" : "复制配置提示词",
                          systemImage: copiedPrompt ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if hasUninstalledDetectedMCP {
                    Button("一键接入全部") {
                        model.actions.installAllMCP()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Text("接入后，你的 Claude Code / Codex / Antigravity / Gemini 可直接调用 ask 提问，或用 list_outgoing 读取同事刚发来的回复继续工作。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(Array(model.mcpClients.enumerated()), id: \.element.id) { index, client in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(client.title)
                                    .font(.callout.weight(.medium))
                                statusPill(for: client)
                            }
                            Text(client.configPath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if client.installed {
                            Button("移除") {
                                model.actions.uninstallMCP(client.id)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Button("接入") {
                                model.actions.installMCP(client.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 7)

                    if index < model.mcpClients.count - 1 {
                        Divider()
                    }
                }
            }

            if !model.collabBinaryPath.isEmpty {
                HStack(spacing: 6) {
                    Text("CLI:")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(model.collabBinaryPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("重新检测") {
                        model.actions.refreshMCPStatus()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(.blue)
                }
            }
        }
    }

    private func statusPill(for client: MCPClientStatus) -> some View {
        let (text, color): (String, Color) = if client.installed {
            ("已接入", .green)
        } else if client.detected {
            ("未接入", .orange)
        } else {
            ("未检测到", .secondary)
        }
        return Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.13), in: Capsule())
    }

    private var defaultsCard: some View {
        CardBox {
            HStack {
                Label("收到消息默认配置", systemImage: "sparkles")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button("重新检测本机 AI") {
                    model.actions.refreshAITools()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.blue)
            }

            // AI tool row
            HStack(spacing: 12) {
                Text("默认 AI 工具")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 82, alignment: .leading)
                if isSnapshotRender {
                    Text(model.aiToolTitle(defaults.toolID))
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Picker("默认 AI 工具", selection: selectedToolBinding) {
                        Text("手动（仅复制提示词）").tag("")
                        ForEach(model.availableAITools) { tool in
                            Text(tool.title).tag(tool.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 240, alignment: .leading)
                }
                Spacer()
            }

            // Folder row
            HStack(spacing: 12) {
                Text("默认文件夹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 82, alignment: .leading)

                if let path = defaults.folderPath, !path.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.folderDisplayName(path))
                            .font(.caption.weight(.medium))
                        Text(path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Text("未设置")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if !model.projects.isEmpty && !isSnapshotRender {
                    Menu("从项目选") {
                        ForEach(model.projects) { project in
                            Button(project.name) { updateFolder(project.path) }
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                }

                Button("选择…") {
                    model.actions.pickFolder { updateFolder($0) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let path = defaults.folderPath, !path.isEmpty {
                    Button("清除") { updateFolder(nil) }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Permission mode selector
            HStack(spacing: 8) {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    let selected = effectivePermission == mode
                    Button {
                        selectPermission(mode)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.caption)
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                Text(mode.zhTitle)
                                    .font(.callout.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                            }
                            Text(mode.zhDescription)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var generalCard: some View {
        CardBox {
            HStack(spacing: 8) {
                Text("版本 \(model.appVersion.isEmpty ? "开发版" : model.appVersion)")
                    .font(.callout)
                Spacer(minLength: 4)
                switch model.updateState {
                case .checking:
                    Text("检查中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .upToDate:
                    Text("已是最新")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.trailing)
                default:
                    EmptyView()
                }
                Button("检查更新", action: model.actions.checkForUpdates)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发送前安全拦截")
                        .font(.callout)
                    Text("开启后，回复命中疑似密钥或 .git / .env 路径时会先拦截由你确认")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NativeSwitchToggle(
                    isOn: Binding(
                        get: { defaults.safetyHoldEnabled },
                        set: { enabled in
                            var updated = defaults
                            updated.safetyHoldEnabled = enabled
                            model.actions.setReplyDefaults(updated)
                        }
                    )
                )
            }
            Divider()
            HStack {
                Text("开机自动启动")
                    .font(.callout)
                Spacer()
                NativeSwitchToggle(
                    isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.actions.setLaunchAtLogin($0) }
                    )
                )
            }
            Divider()
            HStack {
                Button(model.serviceOnline ? "停止协作服务" : "启动协作服务") {
                    model.actions.setServiceRunning(!model.serviceOnline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("退出应用") {
                    model.actions.quit()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.red)
            }
        }
    }

    private func updateFolder(_ path: String?) {
        var updated = defaults
        updated.folderPath = path
        model.actions.setReplyDefaults(updated)
    }

    private func selectPermission(_ mode: PermissionMode) {
        var updated = defaults
        updated.permission = mode
        if mode == .allowToday {
            let start = Calendar.current.startOfDay(for: Date())
            updated.allowTodayUntil = Calendar.current.date(byAdding: .day, value: 1, to: start)
                ?? Date().addingTimeInterval(86_400)
        } else {
            updated.allowTodayUntil = nil
        }
        model.actions.setReplyDefaults(updated)
    }
}

// MARK: - Right Pane: Projects

private struct WorkspaceProjectsPane: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel

    var body: some View {
        Group {
            if isSnapshotRender {
                projectsContent
            } else {
                ScrollView { projectsContent }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var projectsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("共享目录")
                        .font(.title3.weight(.semibold))
                    Text("即使不共享任何目录，好友也可以自由提问，由你在回复时临时指定文件夹；开启共享后好友可直接按项目提问。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.actions.addProject()
                } label: {
                    Label("添加目录", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if model.projects.isEmpty {
                CardBox {
                    Text("尚未添加目录，点击右上角「添加目录」选择本地项目文件夹。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                }
            } else {
                CardBox {
                    VStack(spacing: 0) {
                        ForEach(Array(model.projects.enumerated()), id: \.element.id) { index, project in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name)
                                        .font(.callout.weight(.medium))
                                    Text(project.path)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                NativeSwitchToggle(
                                    isOn: Binding(
                                        get: { project.exposed },
                                        set: { model.actions.setProjectExposed(project.id, $0) }
                                    )
                                )
                            }
                            .padding(.vertical, 8)
                            if index < model.projects.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: 560, alignment: .leading)
    }
}

// MARK: - Right Pane: Empty State

private struct WorkspaceEmptyPane: View {
    @Bindable var model: InboxModel
    let onOpenSettings: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.2.wave.2")
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text("把你的链接发给同事，即可开始 AI 协作")
                .font(.headline)
            Text("支持直接向好友提问，对方本机 AI 自动查目录回复，或一键接入本机 MCP。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)

            HStack(spacing: 10) {
                Button(copied ? "已复制我的链接" : "复制我的链接") {
                    let link = model.actions.myFriendLink()
                    if !link.isEmpty {
                        Pasteboard.copy(link)
                        copied = true
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("设置与 MCP", action: onOpenSettings)
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("主窗口 - 对话") {
    MainWindowView(model: .preview, initialSelection: .friend("c-linxi"))
}

#Preview("主窗口 - 设置与 MCP") {
    MainWindowView(model: .preview, initialSelection: .settings)
}
