import CollabCore
import SwiftUI

struct OutboxTabView: View {
    let model: InboxModel
    @Binding var expandedIDs: Set<String>

    var body: some View {
        if model.outbox.isEmpty {
            ContentUnavailableView {
                Label("暂无发出请求", systemImage: "paperplane")
            } description: {
                Text("通过本地 AI 或命令行向同事发起的提问会记录在这里。")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 64)
            .padding(.horizontal, 20)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.outbox) { request in
                    OutboxRow(
                        request: request,
                        contactName: model.contactName(request.contactID),
                        reply: model.outboxReplies[request.id],
                        isExpanded: expandedIDs.contains(request.id),
                        onToggle: {
                            if expandedIDs.contains(request.id) {
                                expandedIDs.remove(request.id)
                            } else {
                                expandedIDs.insert(request.id)
                            }
                        }
                    )
                }
            }
            .padding(12)
        }
    }
}

private struct OutboxRow: View {
    let request: Request
    let contactName: String
    let reply: Reply?
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        CardContainer {
            Button(action: onToggle) {
                VStack(alignment: .leading, spacing: 6) {
                    // Top line: contact · project + status chip + chevron
                    HStack(alignment: .center, spacing: 6) {
                        Text(contactName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Label(request.project, systemImage: "folder")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        StatusChip(status: request.status)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }

                    // Question (1-line when collapsed, full when expanded)
                    Text(request.question)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)

                    // Meta line
                    HStack(spacing: 8) {
                        Text(UIFormat.relativeAgo(from: request.createdAt))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text("会话 \(UIFormat.shortID(request.sessionID))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        if reply != nil && !isExpanded {
                            Label("点击查看回复", systemImage: "text.bubble")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Divider()
                if let reply {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("对方回复", systemImage: "arrow.turn.down.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(reply.mode == .sessionAuto ? "会话自动回复" : "经人工审核")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                        }

                        Text(reply.body)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)

                        if !reply.sources.isEmpty {
                            SourceRefListView(sources: reply.sources)
                        }
                    }
                } else {
                    Text(statusExplanation(for: request.status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func statusExplanation(for status: RequestStatus) -> String {
        switch status {
        case .received, .awaitingApproval:
            "等待对方在协作信箱中批准此请求。"
        case .processing:
            "对方节点正在整理回答，请稍候。"
        case .draftReady, .held:
            "对方已生成草稿，等待审核后发送。"
        case .sent:
            "已发送，暂无可显示的回复正文。"
        case .rejected:
            "对方拒绝了此请求。"
        case .expired:
            "请求超过有效期，已自动过期。"
        case .cancelled:
            "此请求已被取消。"
        case .revoked:
            "对应会话授权已被对方撤销。"
        case .failed:
            "对方执行器处理失败。"
        }
    }
}

#Preview("发件箱") {
    ScrollView {
        OutboxTabView(model: .preview, expandedIDs: .constant(["01JEX9C1O0OUTBOX0000000001"]))
    }
    .frame(width: 380, height: 540)
}
