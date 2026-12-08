import CollabCore
import SwiftUI

/// Navigation destination inside the menu bar popover.
public enum PopoverRoute: Equatable, Sendable {
    case friends
    case friendDetail(String)
    case projects
    case settings
}

/// Root of the menu bar popover (`MenuBarExtra(...) { MenuBarRoot(model:) }.menuBarExtraStyle(.window)`).
public struct MenuBarRoot: View {
    @Bindable var model: InboxModel
    @State private var route: PopoverRoute
    private let snapshotRender: Bool

    public init(
        model: InboxModel,
        initialRoute: PopoverRoute = .friends,
        snapshotRender: Bool = false
    ) {
        self.model = model
        _route = State(initialValue: initialRoute)
        self.snapshotRender = snapshotRender
    }

    public var body: some View {
        Group {
            switch route {
            case .friends:
                FriendsListView(
                    model: model,
                    onSelectFriend: { route = .friendDetail($0) },
                    onOpenProjects: { route = .projects },
                    onOpenSettings: { route = .settings }
                )
            case .friendDetail(let contactID):
                FriendDetailView(
                    model: model,
                    contactID: contactID,
                    onBack: { route = .friends }
                )
            case .projects:
                ProjectsView(
                    model: model,
                    onBack: { route = .friends }
                )
            case .settings:
                SettingsView(
                    model: model,
                    onBack: { route = .friends }
                )
            }
        }
        .frame(width: 380)
        .frame(maxHeight: 540, alignment: .top)
        .background(snapshotRender ? Color(nsColor: .windowBackgroundColor) : Color.clear)
        .environment(\.isSnapshotRender, snapshotRender)
    }
}

// MARK: - Main Screen: Friends List

private struct FriendsListView: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    let onSelectFriend: (String) -> Void
    let onOpenProjects: () -> Void
    let onOpenSettings: () -> Void

    @State private var showAddLink = false
    @State private var linkInput = ""
    @State private var copiedLinkNotice = false
    @State private var quickTargetID = ""
    @State private var quickProject = ""
    @State private var quickText = ""
    @State private var lastSentTo: (id: String, name: String)?
    @FocusState private var quickInputFocused: Bool

    private var hasFriends: Bool {
        !model.activeContacts.isEmpty || !model.requestedContacts.isEmpty
    }

    private var quickTarget: Contact? {
        model.activeContacts.first(where: { $0.id == quickTargetID }) ?? model.activeContacts.first
    }

    private var effectiveDefaultPermission: PermissionMode {
        if model.replyDefaults.permission == .allowToday, !model.replyDefaults.allowsAutoProcess() {
            return .askEvery
        }
        return model.replyDefaults.permission
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if !model.serviceOnline {
                offlineBanner
                Divider()
            }

            if showAddLink {
                addLinkBar
                Divider()
            }

            if let error = model.lastError, !error.isEmpty {
                errorBanner(error)
                Divider()
            }

            if copiedLinkNotice {
                copiedBanner
                Divider()
            }

            PopoverScrollBody(maxHeight: scrollBodyHeight) {
                VStack(alignment: .leading, spacing: 14) {
                    if !model.pendingContacts.isEmpty {
                        pendingSection
                    }

                    if hasFriends {
                        friendsSection
                    } else {
                        emptyFriendsView
                    }

                    if !model.nearby.isEmpty {
                        nearbySection
                    }
                }
                .padding(12)
            }

            if !model.activeContacts.isEmpty {
                Spacer(minLength: 0)
                if let sent = lastSentTo {
                    Divider()
                    sentBanner(sent)
                }
                Divider()
                quickSendComposer
            }
        }
        .onAppear { syncQuickTarget() }
        .onChange(of: model.activeContacts.map(\.id)) { _, _ in syncQuickTarget() }
    }

    private var scrollBodyHeight: CGFloat {
        let base: CGFloat = model.activeContacts.isEmpty ? 468 : 374
        return model.serviceOnline ? base : base - 30
    }

    // MARK: Header & Gear Menu

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.myName.isEmpty ? "MyMCP" : model.myName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    OnlineDot(online: model.serviceOnline)
                    // Friends find me by fingerprint; the IP is only the current route, so it is not shown here.
                    Text(model.serviceOnline ? "在线" : "已停止")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button(action: onOpenSettings) {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption2)
                    Text(effectiveDefaultPermission.zhTitle)
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("默认设置（本地 AI 工具、文件夹、权限）")

            if isSnapshotRender {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            } else {
                Menu {
                    Button("打开大窗口") {
                        model.actions.openMainWindow()
                    }
                    Divider()
                    Button("默认设置…") {
                        onOpenSettings()
                    }
                    Button("项目…") {
                        onOpenProjects()
                    }
                    Divider()
                    Button("复制我的链接") {
                        copyMyLink()
                    }
                    Button("添加好友…") {
                        showAddLink = true
                    }
                    Divider()
                    Toggle(
                        "开机启动",
                        isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { model.actions.setLaunchAtLogin($0) }
                        )
                    )
                    Button(model.serviceOnline ? "停止服务" : "启动服务") {
                        model.actions.setServiceRunning(!model.serviceOnline)
                    }
                    Divider()
                    Button("退出") {
                        model.actions.quit()
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: Quick Send Composer

    private var quickSendComposer: some View {
        let active = model.activeContacts
        let target = quickTarget
        let projects = target?.directory ?? []
        let trimmed = quickText.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("发给")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("好友", selection: $quickTargetID) {
                    ForEach(active) { contact in
                        Text(contact.name).tag(contact.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .onChange(of: quickTargetID) { _, _ in
                    syncQuickProject()
                }

                if !projects.isEmpty {
                    Picker("项目", selection: $quickProject) {
                        Text("自由提问").tag("")
                        ForEach(projects, id: \.name) { entry in
                            Text(entry.name).tag(entry.name)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                }

                Spacer(minLength: 0)
            }

            HStack(alignment: .bottom, spacing: 6) {
                TextField("给 \(target?.name ?? "好友") 发消息…", text: $quickText, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($quickInputFocused)
                    .onSubmit(sendQuick)

                Button("发送", action: sendQuick)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(trimmed.isEmpty || target == nil)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func sentBanner(_ sent: (id: String, name: String)) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "paperplane.fill")
                .font(.caption2)
                .foregroundStyle(.green)
            Text("已发送给 \(sent.name)")
                .font(.caption)
                .foregroundStyle(.green)
            Spacer()
            Button("查看") {
                onSelectFriend(sent.id)
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.medium))
            Button {
                lastSentTo = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.green.opacity(0.07))
    }

    private func syncQuickTarget() {
        guard let first = model.activeContacts.first else {
            quickTargetID = ""
            quickProject = ""
            return
        }
        if !model.activeContacts.contains(where: { $0.id == quickTargetID }) {
            quickTargetID = first.id
        }
        syncQuickProject()
    }

    private func syncQuickProject() {
        let projects = quickTarget?.directory ?? []
        if !quickProject.isEmpty && !projects.contains(where: { $0.name == quickProject }) {
            quickProject = projects.first?.name ?? ""
        }
    }

    private func sendQuick() {
        let question = quickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, let target = quickTarget else { return }
        let project = target.directory.contains(where: { $0.name == quickProject }) ? quickProject : ""
        model.actions.ask(target.id, project, question)
        quickText = ""
        lastSentTo = (target.id, target.name)
    }

    private var offlineBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("服务已停止，同事无法联系你")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.08))
    }

    private var addLinkBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("粘贴 collabinbox:// 好友链接", text: $linkInput)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            HStack(spacing: 6) {
                Spacer()
                Button("取消") {
                    linkInput = ""
                    showAddLink = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("添加") {
                    let trimmed = linkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    model.actions.addFriendLink(trimmed)
                    linkInput = ""
                    showAddLink = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(2)
            Spacer()
            Button {
                model.lastError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.07))
    }

    private var copiedBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
            Text("已复制我的链接")
                .font(.caption)
                .foregroundStyle(.green)
            Spacer()
            Button {
                copiedLinkNotice = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.green.opacity(0.07))
    }

    // MARK: Sections

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("好友申请")
            VStack(spacing: 6) {
                ForEach(model.pendingContacts) { contact in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(contact.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(UIFormat.shortFingerprint(contact.nodeID))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button("拒绝") {
                            model.actions.rejectFriend(contact.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("接受") {
                            model.actions.acceptFriend(contact.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }

    private var friendsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("好友")
            VStack(spacing: 0) {
                let active = model.activeContacts
                let requested = model.requestedContacts

                ForEach(Array(active.enumerated()), id: \.element.id) { index, contact in
                    FriendRowButton(
                        contact: contact,
                        waitingCount: model.waitingCount(contact.id),
                        isQuickTarget: quickTarget?.id == contact.id,
                        onTap: { onSelectFriend(contact.id) },
                        onQuickSend: {
                            quickTargetID = contact.id
                            syncQuickProject()
                            quickInputFocused = true
                        }
                    )
                    if index < active.count - 1 || !requested.isEmpty {
                        Divider()
                            .padding(.leading, 24)
                    }
                }

                ForEach(Array(requested.enumerated()), id: \.element.id) { index, contact in
                    requestedRow(contact)
                    if index < requested.count - 1 {
                        Divider()
                            .padding(.leading, 24)
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func requestedRow(_ contact: Contact) -> some View {
        HStack(spacing: 8) {
            OnlineDot(online: false)
            Text(contact.name)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("等待对方确认")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("取消") {
                model.actions.rejectFriend(contact.id)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("附近")
            VStack(spacing: 0) {
                ForEach(Array(model.nearby.enumerated()), id: \.element.id) { index, peer in
                    HStack(spacing: 8) {
                        Text(peer.name)
                            .font(.callout)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("添加") {
                            model.actions.addNearby(peer)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)

                    if index < model.nearby.count - 1 {
                        Divider()
                            .padding(.leading, 10)
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var emptyFriendsView: some View {
        VStack(spacing: 10) {
            Text("还没有好友，把你的链接发给同事即可开始协作。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("复制我的链接") {
                copyMyLink()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }

    private func copyMyLink() {
        let link = model.actions.myFriendLink()
        if !link.isEmpty {
            Pasteboard.copy(link)
        }
        copiedLinkNotice = true
    }
}

private struct FriendRowButton: View {
    let contact: Contact
    let waitingCount: Int
    let isQuickTarget: Bool
    let onTap: () -> Void
    let onQuickSend: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                HStack(spacing: 8) {
                    OnlineDot(online: UIFormat.isOnline(contact.lastSeenAt))
                    Text(contact.name)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if waitingCount > 0 {
                        Text("\(waitingCount)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.red, in: Capsule())
                            .fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onQuickSend) {
                Image(systemName: isQuickTarget ? "paperplane.fill" : "paperplane")
                    .font(.caption)
                    .foregroundStyle(isQuickTarget ? Color.accentColor : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("快捷给 \(contact.name) 发消息")

            Button(action: onTap) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isHovered ? Color.primary.opacity(0.05) : Color.clear)
        .onHover { isHovered = $0 }
    }
}

// MARK: - Previews

#Preview("好友列表") {
    MenuBarRoot(model: .preview)
}

#Preview("空状态") {
    MenuBarRoot(model: .previewEmpty)
}

#Preview("离线状态") {
    MenuBarRoot(model: .previewOffline)
}
