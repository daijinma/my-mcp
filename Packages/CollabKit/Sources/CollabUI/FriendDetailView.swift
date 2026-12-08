import CollabCore
import SwiftUI

struct FriendDetailView: View {
    @Bindable var model: InboxModel
    let contactID: String
    let onBack: () -> Void

    @State private var copiedRequestID: String?
    @State private var outgoingExpanded = false
    @State private var expandedOutgoingIDs: Set<String> = []
    @State private var askProject = ""
    @State private var askText = ""

    private var contact: Contact? {
        model.contacts.first { $0.id == contactID }
    }

    private var activeGrants: [Grant] {
        model.activeSessionGrants(for: contactID)
    }

    private var incoming: [Request] {
        model.incomingRequests(for: contactID)
    }

    private var outgoing: [Request] {
        model.outgoingRequests(for: contactID)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if !activeGrants.isEmpty {
                ForEach(activeGrants) { grant in
                    sessionBanner(grant)
                    Divider()
                }
            }

            PopoverScrollBody(maxHeight: activeGrants.isEmpty ? 380 : 346) {
                VStack(alignment: .leading, spacing: 10) {
                    if incoming.isEmpty {
                        Text("暂无收到的提问")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(incoming) { req in
                            IncomingRequestCard(
                                model: model,
                                request: req,
                                isPromptCopied: copiedRequestID == req.id,
                                onCopiedPrompt: { copiedRequestID = req.id }
                            )
                        }
                    }

                    if !outgoing.isEmpty {
                        outgoingSection
                    }
                }
                .padding(12)
            }

            Spacer(minLength: 0)   // keeps the composer at the bottom when the list is short
            Divider()
            composer
        }
    }

    /// Ask this friend about one of the projects they share. Answers show up under 我问 TA 的.
    private var composer: some View {
        let projects = contact?.directory ?? []
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        return Group {
            if projects.isEmpty {
                Text("TA 还没有共享项目，暂时无法提问")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .bottom, spacing: 6) {
                    Picker("项目", selection: $askProject) {
                        ForEach(projects, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    TextField("问 TA 一个问题…", text: $askText, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit(send)
                    Button("发送", action: send)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(question.isEmpty)
                }
                .onAppear {
                    if !projects.contains(where: { $0.name == askProject }) { askProject = projects[0].name }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func send() {
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !askProject.isEmpty else { return }
        model.actions.ask(contactID, askProject, question)
        askText = ""
        outgoingExpanded = true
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

            Text(contact?.name ?? model.contactName(contactID))
                .font(.headline)
                .lineLimit(1)

            Spacer()

            if let contact {
                HStack(spacing: 5) {
                    OnlineDot(online: UIFormat.isOnline(contact.lastSeenAt))
                    Text(UIFormat.onlineLabel(contact.lastSeenAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private func grantLabel(_ grant: Grant) -> String {
        switch grant.kind {
        case .always: "\(grant.project) · 永久允许"
        case .temporary: "\(grant.project) · 临时允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        default: "\(grant.project) · 本会话已允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        }
    }

    private func sessionBanner(_ grant: Grant) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield.fill")
                .font(.caption)
                .foregroundStyle(.blue)
            Text(grantLabel(grant))
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("撤销") {
                model.actions.revokeGrant(grant.id)
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.medium))
            .foregroundStyle(.red)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.blue.opacity(0.07))
    }

    private var outgoingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
                .padding(.top, 2)

            Button {
                outgoingExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: outgoingExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 10)
                    Text("我问 TA 的")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("\(outgoing.count)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)

            if outgoingExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(outgoing) { req in
                        outgoingRow(req)
                    }
                }
            }
        }
    }

    private func outgoingRow(_ req: Request) -> some View {
        let isExpanded = expandedOutgoingIDs.contains(req.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedOutgoingIDs.remove(req.id)
                } else {
                    expandedOutgoingIDs.insert(req.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Text(req.question)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 1)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    StatusChip(status: req.status)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                if let reply = model.replies[req.id] {
                    Text(reply.body)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Text("等待对方回复")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Incoming Request Card

private struct IncomingRequestCard: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Bindable var model: InboxModel
    let request: Request
    let isPromptCopied: Bool
    let onCopiedPrompt: () -> Void

    @State private var questionExpanded = false
    @State private var manualReplyExpanded = false
    @State private var manualReplyText = ""
    @State private var sentReplyExpanded = false

    private var heldDraft: Draft? {
        model.heldDrafts[request.id]
    }

    var body: some View {
        CardBox(
            tint: request.status == .held ? Color.red.opacity(0.04) : Color(nsColor: .controlBackgroundColor),
            border: request.status == .held ? Color.red.opacity(0.28) : Color.primary.opacity(0.08)
        ) {
            // Top metadata row: project + status chip (terminal) + time
            HStack(spacing: 6) {
                Text(request.project)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if request.status.isTerminal || request.status == .draftReady {
                    StatusChip(status: request.status)
                }
                Text(UIFormat.relativeAgo(from: request.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            // Question text (3-line clamp, tap to expand)
            Text(request.question)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(questionExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    questionExpanded.toggle()
                }

            // Status-specific section
            switch request.status {
            case .awaitingApproval, .received:
                awaitingApprovalControls
            case .processing:
                processingControls
            case .held:
                heldControls
            case .sent:
                sentReplyDisclosure
            default:
                EmptyView()
            }

            if isPromptCopied {
                Label("提示词已复制，粘贴到 AI 工具中回复", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var awaitingApprovalControls: some View {
        HStack(spacing: 6) {
            Button("拒绝") {
                model.actions.decide(request.id, .deny)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer(minLength: 4)

            // With auto reply on, the local AI answers by itself; nothing to copy.
            Button(model.autoReplyPreset == nil ? "允许一次并复制" : "允许一次") { allow(.allowOnce) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("只处理这一条提问")

            Menu("长期授权") {
                Button("临时允许（8 小时）") { allow(.allowTemporary) }
                Button("永久允许（直到撤销）") { allow(.allowAlways) }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help("TA 之后关于这个项目的提问不再询问你")
        }
        .padding(.top, 2)
    }

    private var processingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if model.autoReplyRunning.contains(request.id) {
                    ProgressView().controlSize(.mini)
                    Text("AI 正在回复…").font(.caption).foregroundStyle(.blue)
                } else if let error = model.autoReplyErrors[request.id] {
                    Label("自动回复失败：\(error)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Button("重试") { model.actions.retryAutoReply(request.id) }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                } else {
                    Label("等待 AI 回复", systemImage: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                Spacer()
                Button("复制提示词") {
                    copyPrompt()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                manualReplyExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: manualReplyExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                    Text("手动回复")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if manualReplyExpanded {
                HStack(spacing: 6) {
                    TextField("输入回复内容…", text: $manualReplyText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Button("发送") {
                        let text = manualReplyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return }
                        model.actions.replyManually(request.id, text)
                        manualReplyText = ""
                        manualReplyExpanded = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(manualReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var heldControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.top, 1)
                Text(heldFlagsSummary)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let draft = heldDraft {
                Group {
                    if isSnapshotRender {
                        Text(draft.body)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView {
                            Text(draft.body)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 102)
                    }
                }
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

                HStack(spacing: 8) {
                    Button("拒绝") {
                        model.actions.rejectDraft(request.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button("仍然发送") {
                        model.actions.approveSend(request.id, draft.sha256)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            } else {
                HStack {
                    Button("拒绝") {
                        model.actions.rejectDraft(request.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder
    private var sentReplyDisclosure: some View {
        if let reply = model.replies[request.id] {
            Button {
                sentReplyExpanded.toggle()
            } label: {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: sentReplyExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                    Text(reply.body)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(sentReplyExpanded ? nil : 1)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: sentReplyExpanded)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var heldFlagsSummary: String {
        guard let flags = heldDraft?.flags, !flags.isEmpty else {
            return "回复已被安全检查拦截，请确认后再发送"
        }
        return "已拦截：" + flags.map(\.summaryText).joined(separator: "；")
    }

    private func allow(_ decision: Decision) {
        if model.autoReplyPreset == nil { allowAndCopy(decision) } else { model.actions.decide(request.id, decision) }
    }

    private func allowAndCopy(_ decision: Decision) {
        model.actions.decide(request.id, decision)
        copyPrompt()
    }

    private func copyPrompt() {
        let prompt = model.actions.prompt(request.id)
        if !prompt.isEmpty {
            Pasteboard.copy(prompt)
        }
        onCopiedPrompt()
    }
}

#Preview("好友详情 - 林溪") {
    MenuBarRoot(model: .preview, initialRoute: .friendDetail("c-linxi"))
}

#Preview("好友详情 - 拦截审核") {
    MenuBarRoot(model: .preview, initialRoute: .friendDetail("c-chenmo"))
}
