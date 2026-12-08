import CollabCore
import SwiftUI

extension PermissionMode {
    var zhTitle: String {
        switch self {
        case .autoAI: "全AI自动"
        case .allowToday: "今天允许"
        case .askEvery: "每次询问"
        }
    }

    var zhDescription: String {
        switch self {
        case .autoAI: "收到消息直接用默认 AI 和文件夹自动回复"
        case .allowToday: "今天内自动回复，次日恢复每次询问"
        case .askEvery: "收到消息时先询问，可临时调整工具和目录"
        }
    }
}

struct SettingsView: View {
    @Bindable var model: InboxModel
    let onBack: () -> Void

    private var defaults: ReplyDefaults { model.replyDefaults }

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

    private var effectivePermission: PermissionMode {
        if defaults.permission == .allowToday, !defaults.allowsAutoProcess() {
            return .askEvery
        }
        return defaults.permission
    }

    private var missingAutoConfig: Bool {
        effectivePermission != .askEvery && (defaults.toolID == nil || (defaults.folderPath ?? "").isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            PopoverScrollBody(maxHeight: 468) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("收到好友消息时的默认配置，也可在每条消息上单独调整。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    aiToolSection
                    folderSection
                    permissionSection
                    safetySection
                }
                .padding(12)
            }
        }
    }

    private var safetySection: some View {
        CardBox {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发送前安全拦截")
                        .font(.callout.weight(.medium))
                    Text("开启后命中疑似密钥或 .git/.env 路径会先拦截确认")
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
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("返回好友列表")

            Text("默认设置")
                .font(.headline)

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private var aiToolSection: some View {
        CardBox {
            HStack {
                Label("本地 AI 工具", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新检测") {
                    model.actions.refreshAITools()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.blue)
            }

            Picker("本地 AI 工具", selection: selectedToolBinding) {
                Text("手动（仅复制提示词）").tag("")
                ForEach(model.availableAITools) { tool in
                    Text(tool.title).tag(tool.id)
                }
            }
            .labelsHidden()
            .controlSize(.small)

            if model.availableAITools.isEmpty {
                Text("未检测到本地 AI CLI（支持 Claude Code / Codex / Gemini / agy / OpenCode）")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let toolID = defaults.toolID,
                      let tool = model.availableAITools.first(where: { $0.id == toolID }) {
                Text(tool.binaryPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("当前检测到 \(model.availableAITools.count) 个本地 AI 工具")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var folderSection: some View {
        CardBox {
            Label("默认文件夹位置", systemImage: "folder")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if let path = defaults.folderPath, !path.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.folderDisplayName(path))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("未设置（收到消息时再选择）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                if !model.projects.isEmpty {
                    Menu("从项目选择") {
                        ForEach(model.projects) { project in
                            Button(project.name) {
                                updateFolder(project.path)
                            }
                        }
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)
                    .fixedSize()
                }

                Button("选择文件夹…") {
                    model.actions.pickFolder { path in
                        updateFolder(path)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 4)

                if let path = defaults.folderPath, !path.isEmpty {
                    Button("清除") {
                        updateFolder(nil)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var permissionSection: some View {
        CardBox {
            Label("默认权限", systemImage: "lock.shield")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    permissionRow(mode)
                }
            }

            if missingAutoConfig {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    Text("自动回复需要同时配置本地 AI 工具和默认文件夹，未配置时会先询问你。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func permissionRow(_ mode: PermissionMode) -> some View {
        let selected = effectivePermission == mode
        return Button {
            selectPermission(mode)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.callout)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.zhTitle)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                    Text(mode.zhDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                selected ? Color.accentColor.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

#Preview("默认设置") {
    MenuBarRoot(model: .preview, initialRoute: .settings)
}
