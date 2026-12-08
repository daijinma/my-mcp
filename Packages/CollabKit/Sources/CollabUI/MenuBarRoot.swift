import CollabCore
import SwiftUI

/// Navigation destination inside the menu bar popover.
public enum PopoverRoute: Equatable, Sendable {
    case friends
    case friendDetail(String)
    case projects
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
                    onOpenProjects: { route = .projects }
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
            }
        }
        .frame(width: 340)
        .frame(maxHeight: 480, alignment: .top)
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

    @State private var showAddLink = false
    @State private var linkInput = ""
    @State private var copiedLinkNotice = false

    private var hasFriends: Bool {
        !model.activeContacts.isEmpty || !model.requestedContacts.isEmpty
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

            if model.serviceOnline && !model.projects.contains(where: \.exposed) {
                noProjectsBanner
                Divider()
            }

            PopoverScrollBody(maxHeight: model.serviceOnline ? 426 : 396) {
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
        }
    }

    // MARK: Header & Gear Menu

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.myName.isEmpty ? "协作信箱" : model.myName)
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

            if isSnapshotRender {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            } else {
                Menu {
                    Button("复制我的链接") {
                        copyMyLink()
                    }
                    Button("添加好友…") {
                        showAddLink = true
                    }
                    Button("项目…") {
                        onOpenProjects()
                    }
                    Picker("AI 自动回复", selection: Binding(
                        get: { model.autoReplyPreset ?? "" },
                        set: { model.actions.setAutoReply($0.isEmpty ? nil : $0) }
                    )) {
                        Text("关闭").tag("")
                        Text("Claude Code").tag("claude")
                        Text("Codex").tag("codex")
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

    /// Without a shared project nobody can ask me anything; make that obvious and fixable in one click.
    private var noProjectsBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.badge.plus")
                .font(.caption)
                .foregroundStyle(.orange)
            Text("还没有共享项目，好友无法向你提问")
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("添加项目") { model.actions.addProject() }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10))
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
                        onTap: { onSelectFriend(contact.id) }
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
    let onTap: () -> Void

    @State private var isHovered = false

    var body: some View {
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
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isHovered ? Color.primary.opacity(0.05) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
