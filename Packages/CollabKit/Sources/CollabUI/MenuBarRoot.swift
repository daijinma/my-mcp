import CollabCore
import SwiftUI

public enum MenuBarTab: String, CaseIterable, Identifiable, Sendable {
    case inbox
    case outbox
    case contacts

    public var id: String { rawValue }
}

public enum MenuBarOverlay: Equatable, Sendable {
    case none
    case projects
    case invite(String)
}

/// Root of the menu bar popover (`MenuBarExtra(...) { MenuBarRoot(model:) }.menuBarExtraStyle(.window)`).
public struct MenuBarRoot: View {
    @Bindable var model: InboxModel
    @State private var selectedTab: MenuBarTab
    @State private var overlay: MenuBarOverlay
    @State private var expandedOutboxIDs: Set<String>

    private let focusReviewsFirst: Bool
    private let snapshotRender: Bool

    public init(model: InboxModel) {
        self.model = model
        _selectedTab = State(initialValue: .inbox)
        _overlay = State(initialValue: .none)
        _expandedOutboxIDs = State(initialValue: [])
        self.focusReviewsFirst = false
        self.snapshotRender = false
    }

    public init(
        model: InboxModel,
        tab: MenuBarTab,
        overlay: MenuBarOverlay = .none,
        expandedOutboxIDs: Set<String> = [],
        focusReviewsFirst: Bool = false,
        snapshotRender: Bool = false
    ) {
        self.model = model
        _selectedTab = State(initialValue: tab)
        _overlay = State(initialValue: overlay)
        _expandedOutboxIDs = State(initialValue: expandedOutboxIDs)
        self.focusReviewsFirst = focusReviewsFirst
        self.snapshotRender = snapshotRender
    }

    public var body: some View {
        Group {
            switch overlay {
            case .none:
                mainContent
            case .projects:
                ProjectsPanelView(model: model) {
                    overlay = .none
                }
            case .invite(let code):
                InvitePanelView(
                    inviteString: code,
                    onRegenerate: {
                        overlay = .invite(model.actions.createInvite())
                    },
                    onClose: {
                        overlay = .none
                    }
                )
            }
        }
        .frame(width: 380, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.isSnapshotRender, snapshotRender)
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            headerView

            if !model.serviceOnline {
                offlineBanner
            }

            Divider()

            tabPicker
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            Divider()

            PopoverScrollView {
                switch selectedTab {
                case .inbox:
                    InboxTabView(model: model, focusReviewsFirst: focusReviewsFirst)
                case .outbox:
                    OutboxTabView(model: model, expandedIDs: $expandedOutboxIDs)
                case .contacts:
                    ContactsTabView(model: model) {
                        let code = model.actions.createInvite()
                        overlay = .invite(code)
                    }
                }
            }
        }
    }

    // MARK: - Header

    private var headerView: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("协作信箱")
                        .font(.headline)
                    Circle()
                        .fill(model.serviceOnline ? Color.green : Color.secondary.opacity(0.55))
                        .frame(width: 8, height: 8)
                }

                if model.serviceOnline {
                    Text(model.address.isEmpty ? "在线" : model.address)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    Text("已离线")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            // Service start/stop control
            Button {
                model.actions.setServiceRunning(!model.serviceOnline)
            } label: {
                Label(
                    model.serviceOnline ? "停止" : "启动",
                    systemImage: model.serviceOnline ? "pause.fill" : "play.fill"
                )
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(model.serviceOnline ? "停止本地服务" : "启动本地服务")

            // Gear menu (Invite, Projects, Quit)
            if snapshotRender {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            } else {
                Menu {
                    Button {
                        let code = model.actions.createInvite()
                        overlay = .invite(code)
                    } label: {
                        Label("邀请同事…", systemImage: "person.badge.plus")
                    }

                    Button {
                        overlay = .projects
                    } label: {
                        Label("管理项目…", systemImage: "folder")
                    }

                    Divider()

                    Button(role: .destructive) {
                        model.actions.quit()
                    } label: {
                        Label("退出协作信箱", systemImage: "power")
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.body)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 22)
                .accessibilityLabel("更多操作")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Offline Banner

    private var offlineBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.orange)
            Text("服务已停止，同事无法联系你")
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button("重新启动") {
                model.actions.setServiceRunning(true)
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    // MARK: - Segmented Control

    private func tabTitle(_ tab: MenuBarTab) -> String {
        switch tab {
        case .inbox:
            let count = model.pendingBadgeCount
            return count > 0 ? "待处理 (\(count))" : "待处理"
        case .outbox:
            return "发件箱"
        case .contacts:
            return "联系人"
        }
    }

    @ViewBuilder
    private var tabPicker: some View {
        if snapshotRender {
            HStack(spacing: 2) {
                ForEach(MenuBarTab.allCases) { tab in
                    let active = tab == selectedTab
                    Text(tabTitle(tab))
                        .font(.caption.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            active ? Color(nsColor: .controlBackgroundColor) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 1, y: 0.5)
                }
            }
            .padding(2)
            .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Picker("页面", selection: $selectedTab) {
                ForEach(MenuBarTab.allCases) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

#Preview("待处理") {
    MenuBarRoot(model: .preview)
}

#Preview("发件箱") {
    MenuBarRoot(
        model: .preview,
        tab: .outbox,
        expandedOutboxIDs: ["01JEX9C1O0OUTBOX0000000001"]
    )
}

#Preview("联系人") {
    MenuBarRoot(model: .preview, tab: .contacts)
}

#Preview("离线状态") {
    MenuBarRoot(model: .previewOffline)
}
