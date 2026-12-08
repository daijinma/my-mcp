import AppKit
import CollabCore
import SwiftUI

// MARK: - Projects Panel

struct ProjectsPanelView: View {
    @Bindable var model: InboxModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Sub-header
            ZStack {
                Text("管理项目")
                    .font(.headline)

                HStack(spacing: 8) {
                    Button {
                        onClose()
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        model.actions.addProject()
                    } label: {
                        Label("添加项目", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            PopoverScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("已开启的项目目录名称与简介会对已配对同事可见；未开启的项目不会被查询。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if model.projects.isEmpty {
                        ContentUnavailableView {
                            Label("暂无项目", systemImage: "folder.badge.plus")
                        } description: {
                            Text("点击右上角「添加项目」选择要对外提供问答的本地目录。")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                    } else {
                        ForEach(model.projects) { project in
                            ProjectRow(
                                project: project,
                                onToggleExposed: { newValue in
                                    if let idx = model.projects.firstIndex(where: { $0.id == project.id }) {
                                        model.projects[idx].exposed = newValue
                                    }
                                    model.actions.setProjectExposed(project.id, newValue)
                                }
                            )
                        }
                    }
                }
                .padding(12)
            }
        }
    }
}

private struct ProjectRow: View {
    let project: Project
    let onToggleExposed: (Bool) -> Void

    @Environment(\.isSnapshotRender) private var isSnapshotRender

    var body: some View {
        CardContainer {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: project.exposed ? "folder.fill" : "folder")
                            .font(.caption)
                            .foregroundStyle(project.exposed ? Color.accentColor : .secondary)
                        Text(project.name)
                            .font(.subheadline.weight(.semibold))
                        if !project.exposed {
                            Text("未公开")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                    }

                    if !project.description.isEmpty {
                        Text(project.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Text(project.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if isSnapshotRender {
                    SnapshotTogglePill(isOn: project.exposed)
                } else {
                    Toggle(
                        "对外公开",
                        isOn: Binding(
                            get: { project.exposed },
                            set: { onToggleExposed($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - Invite Panel

struct InvitePanelView: View {
    let inviteString: String
    let onRegenerate: () -> Void
    let onClose: () -> Void

    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("邀请同事")
                    .font(.headline)

                HStack(spacing: 8) {
                    Button {
                        onClose()
                    } label: {
                        Label("返回", systemImage: "chevron.left")
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button("重新生成") {
                        copied = false
                        onRegenerate()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            PopoverScrollView {
                VStack(spacing: 14) {
                    if inviteString.isEmpty {
                        ContentUnavailableView {
                            Label("无法生成邀请链接", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("请确认本地服务已启动后重试。")
                        }
                        .padding(.vertical, 40)
                    } else {
                        // QR code in crisp white card for reliable scanning in Light & Dark modes
                        VStack(spacing: 8) {
                            QRCodeView(text: inviteString, size: 152)
                                .padding(12)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                                )

                            Text("让同事在协作信箱中粘贴下方邀请链接或扫码配对")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        // Invite string box
                        VStack(alignment: .leading, spacing: 6) {
                            Text("邀请链接")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)

                            Text(inviteString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                )
                        }

                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(inviteString, forType: .string)
                            copied = true
                        } label: {
                            Label(copied ? "已复制到剪贴板" : "复制邀请链接", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        // Calm security note
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "lock.shield")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 1)
                            Text("单次有效，24 小时内过期。对方连接后仍需你在「待处理」中核对指纹并手动接受。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(14)
            }
        }
    }
}

// MARK: - Snapshot Switch Fallback

/// Pure-SwiftUI visual twin of a macOS small switch, used only when `ImageRenderer` snapshots
/// are captured (since AppKit `NSSwitch` renders blank in `ImageRenderer`).
struct SnapshotTogglePill: View {
    let isOn: Bool

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? Color.accentColor : Color.secondary.opacity(0.3))
                .frame(width: 28, height: 16)
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                .frame(width: 12, height: 12)
                .padding(2)
        }
    }
}

#Preview("管理项目") {
    ProjectsPanelView(model: .preview, onClose: {})
        .frame(width: 380, height: 480)
}

#Preview("邀请同事") {
    InvitePanelView(
        inviteString: InboxModel.preview.actions.createInvite(),
        onRegenerate: {},
        onClose: {}
    )
    .frame(width: 380, height: 480)
}
