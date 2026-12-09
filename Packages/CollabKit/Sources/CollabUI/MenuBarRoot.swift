import SwiftUI

/// Menu bar icon: tray / tray.full / tray.slash (stopped), plus the number of things waiting for the owner.
public struct MenuBarLabel: View {
    let model: InboxModel
    public init(model: InboxModel) { self.model = model }

    public var body: some View {
        let count = model.attentionCount
        HStack(spacing: 2) {
            Image(systemName: !model.serviceOnline ? "tray.slash" : count > 0 ? "tray.full" : "tray")
            if count > 0 { Text("\(count)") }
        }
    }
}

/// Compact launcher for the MyMCP menu bar extra.
public struct MenuBarRoot: View {
    @Bindable var model: InboxModel
    private let snapshotRender: Bool

    public init(model: InboxModel, snapshotRender: Bool = false) {
        self.model = model
        self.snapshotRender = snapshotRender
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !model.serviceOnline {
                HStack {
                    Label("服务已停止", systemImage: "wifi.slash")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("启动") { model.actions.setServiceRunning(true) }
                        .controlSize(.small)
                }
                .font(.caption)
                .padding(8)
                .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
            }

            if let error = model.lastError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if let update = model.availableUpdate {
                UpdateBanner(title: "新版本 v\(update.version) 可用", model: model)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Divider()
            SectionTitle("待处理")
            PopoverScrollBody(maxHeight: 240) {
                pendingItems
            }
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 300)
        .background {
            if snapshotRender {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .environment(\.isSnapshotRender, snapshotRender)
    }

    private var header: some View {
        HStack {
            Text(model.myName.isEmpty ? "MyMCP" : model.myName)
                .font(.headline)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                OnlineDot(online: model.serviceOnline)
                Text(model.serviceOnline ? "在线" : "已停止")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .fixedSize()
        }
    }

    private var pendingItems: some View {
        let requests = model.pendingContacts
        let waitingFriends = model.activeContacts.filter { model.waitingCount($0.id) + model.unreadCount($0.id) > 0 }

        return VStack(alignment: .leading, spacing: 6) {
            if requests.isEmpty && waitingFriends.isEmpty {
                Text("没有待处理事项")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }

            ForEach(requests) { contact in
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(contact.name)
                            .font(.callout)
                            .lineLimit(1)
                        Text(UIFormat.shortFingerprint(contact.nodeID))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("拒绝") { model.actions.rejectFriend(contact.id) }
                        .buttonStyle(.bordered)
                    Button("接受") { model.actions.acceptFriend(contact.id) }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.small)
                .padding(6)
            }

            ForEach(waitingFriends) { contact in
                Button {
                    if let urgent = model.preferredThread(for: contact.id) {
                        model.pendingSelection = .thread(contactID: contact.id, threadID: urgent.id)
                    } else {
                        model.pendingSelection = .friend(contact.id)
                    }
                    model.actions.openMainWindow()
                } label: {
                    HStack {
                        Text("\(contact.displayName) · \(summary(contact.id))")
                            .font(.callout)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func summary(_ contactID: String) -> String {
        let waiting = model.waitingCount(contactID), unread = model.unreadCount(contactID)
        return [waiting > 0 ? "\(waiting) 条待处理" : nil, unread > 0 ? "\(unread) 条新回复" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("打开主窗口", action: model.actions.openMainWindow)
                .buttonStyle(.borderedProminent)
            Spacer(minLength: 0)
            Button(model.serviceOnline ? "停止服务" : "启动服务") {
                model.actions.setServiceRunning(!model.serviceOnline)
            }
            Button("退出", action: model.actions.quit)
        }
        .controlSize(.small)
    }
}

#Preview("Menu Bar") {
    MenuBarRoot(model: .preview)
}

#Preview("Empty") {
    MenuBarRoot(model: .previewEmpty)
}

#Preview("Offline") {
    MenuBarRoot(model: .previewOffline)
}
