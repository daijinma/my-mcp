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

            PopoverScrollBody(maxHeight: activeGrants.isEmpty ? 426 : 390) {
                VStack(alignment: .leading, spacing: 10) {
                    if incoming.isEmpty && outgoing.isEmpty {
                        Text("暂无消息，可以在下方直接提问")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    } else if incoming.isEmpty {
                        Text("暂无收到的提问")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 8)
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
        .onAppear {
            if incoming.isEmpty && !outgoing.isEmpty {
                outgoingExpanded = true
            }
        }
    }

    /// Ask this friend directly (with an optional shared project, or as a general question).
    private var composer: some View {
        let projects = contact?.directory ?? []
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 6) {
            if !projects.isEmpty {
                HStack(spacing: 6) {
                    Text("项目")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("项目", selection: $askProject) {
                        Text("自由提问").tag("")
                        ForEach(projects, id: \.name) { Text($0.name).tag($0.name) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    Spacer(minLength: 0)
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                TextField("给 \(contact?.name ?? "TA") 发消息…", text: $askText, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit(send)
                Button("发送", action: send)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(question.isEmpty)
            }
        }
        .onAppear {
            if !askProject.isEmpty && !projects.contains(where: { $0.name == askProject }) {
                askProject = projects.first?.name ?? ""
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func send() {
        let question = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let projects = contact?.directory ?? []
        let project = projects.contains(where: { $0.name == askProject }) ? askProject : ""
        model.actions.ask(contactID, project, question)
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
        let scope: String
        if let folder = grant.folderPath, !folder.isEmpty {
            scope = model.folderDisplayName(folder)
        } else if !grant.project.isEmpty {
            scope = grant.project
        } else {
            scope = "全部消息"
        }
        let kindText: String = switch grant.kind {
        case .always: "全AI自动"
        case .today: "今天允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        case .temporary: "临时允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        default: "本会话已允许 · \(UIFormat.remainingSessionText(until: grant.expiresAt))"
        }
        if let tool = grant.aiTool, !tool.isEmpty {
            return "\(scope) · \(kindText) · \(model.aiToolTitle(tool))"
        }
        return "\(scope) · \(kindText)"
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
            if !incoming.isEmpty {
                Divider()
                    .padding(.top, 2)
            }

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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(reply.body)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        HStack {
                            Spacer()
                            Button {
                                let text = Prompt.handoffToAI(
                                    from: contact?.name ?? model.contactName(contactID),
                                    project: req.project,
                                    question: req.question,
                                    answer: reply.body,
                                    sources: reply.sources
                                )
                                Pasteboard.copy(text)
                                copiedRequestID = req.id
                            } label: {
                                Label(copiedRequestID == req.id ? "已复制给 AI" : "复制给 AI",
                                      systemImage: copiedRequestID == req.id ? "checkmark" : "doc.on.doc")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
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

    @State private var selectedToolID: String = ""
    @State private var selectedFolderPath: String = ""
    @State private var selectedPermission: PermissionMode = .askEvery
    @State private var initializedChoices = false

    private var heldDraft: Draft? {
        model.heldDrafts[request.id]
    }

    private var headerTitle: String {
        if !request.project.isEmpty { return request.project }
        if let folder = request.folderPath, !folder.isEmpty { return model.folderDisplayName(folder) }
        return "自由提问"
    }

    var body: some View {
        CardBox(
            tint: request.status == .held ? Color.red.opacity(0.04) : Color(nsColor: .controlBackgroundColor),
            border: request.status == .held ? Color.red.opacity(0.28) : Color.primary.opacity(0.08)
        ) {
            // Top metadata row: project/folder + status chip (terminal) + time
            HStack(spacing: 6) {
                Text(headerTitle)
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
        .onAppear { seedApprovalChoicesIfNeeded() }
        .onChange(of: model.availableAITools.map(\.id)) { _, _ in
            if selectedToolID.isEmpty,
               let defTool = model.replyDefaults.toolID,
               model.availableAITools.contains(where: { $0.id == defTool }) {
                selectedToolID = defTool
            }
        }
    }

    private func seedApprovalChoicesIfNeeded() {
        guard !initializedChoices else { return }
        initializedChoices = true

        // 1. Default AI tool from request (if already assigned) or Settings
        if let reqTool = request.aiTool, !reqTool.isEmpty {
            selectedToolID = reqTool == "manual" ? "" : reqTool
        } else if let defaultTool = model.replyDefaults.toolID, !defaultTool.isEmpty,
                  model.availableAITools.contains(where: { $0.id == defaultTool }) {
            selectedToolID = defaultTool
        } else {
            selectedToolID = ""
        }

        // 2. Default folder: match requested project first, then Settings default folder, then first local project.
        if let folder = request.folderPath, !folder.isEmpty {
            selectedFolderPath = folder
        } else if !request.project.isEmpty,
                  let matched = model.projects.first(where: { $0.name == request.project }) {
            selectedFolderPath = matched.path
        } else if let defFolder = model.replyDefaults.folderPath, !defFolder.isEmpty {
            selectedFolderPath = defFolder
        } else if let firstProj = model.projects.first {
            selectedFolderPath = firstProj.path
        } else {
            selectedFolderPath = ""
        }

        // 3. Default permission from Settings
        if model.replyDefaults.permission == .allowToday && !model.replyDefaults.allowsAutoProcess() {
            selectedPermission = .askEvery
        } else {
            selectedPermission = model.replyDefaults.permission
        }
    }

    private var awaitingApprovalControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                // Row 1: Local AI tool
                HStack(spacing: 6) {
                    Text("AI 工具")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)

                    if isSnapshotRender {
                        Text(model.aiToolTitle(selectedToolID.isEmpty ? nil : selectedToolID))
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        Spacer(minLength: 0)
                    } else {
                        Picker("AI 工具", selection: $selectedToolID) {
                            Text("手动（仅复制）").tag("")
                            ForEach(model.availableAITools) { tool in
                                Text(tool.title).tag(tool.id)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Row 2: Folder location
                HStack(spacing: 6) {
                    Text("文件夹")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)

                    if isSnapshotRender {
                        Text(selectedFolderPath.isEmpty ? "请选择文件夹…" : model.folderDisplayName(selectedFolderPath))
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        Spacer(minLength: 0)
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
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                    }
                }

                if !selectedFolderPath.isEmpty {
                    Text(selectedFolderPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 50)
                }

                // Row 3: Permission mode (全AI自动 / 今天允许 / 每次询问)
                HStack(spacing: 6) {
                    Text("权限")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .leading)

                    Picker("权限", selection: $selectedPermission) {
                        ForEach(PermissionMode.allCases, id: \.self) { mode in
                            Text(mode.zhTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                }
            }
            .padding(8)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if selectedFolderPath.isEmpty {
                Text("请先选择文件夹位置后再允许")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 6) {
                Button("拒绝") {
                    model.actions.decideWithOptions(request.id, .deny, nil, nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 4)

                Button(selectedToolID.isEmpty ? "允许并复制" : "允许并回复") {
                    approveWithSelection()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selectedFolderPath.isEmpty)
            }
        }
        .padding(.top, 2)
    }

    private func approveWithSelection() {
        let toolArg = selectedToolID.isEmpty ? "manual" : selectedToolID
        let folderArg = selectedFolderPath.isEmpty ? nil : selectedFolderPath
        model.actions.decideWithOptions(request.id, selectedPermission.decision, folderArg, toolArg)
        if selectedToolID.isEmpty {
            copyPrompt()
        }
    }

    private var processingControls: some View {
        let isRunning = model.autoReplyRunning.contains(request.id)
        return VStack(alignment: .leading, spacing: 6) {
            if !isSnapshotRender {
                HStack(spacing: 6) {
                    Picker("AI 工具", selection: $selectedToolID) {
                        Text("手动").tag("")
                        ForEach(model.availableAITools) { tool in
                            Text(tool.title).tag(tool.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)

                    Button("切换重试") {
                        let toolArg = selectedToolID.isEmpty ? "manual" : selectedToolID
                        let folderArg = selectedFolderPath.isEmpty ? nil : selectedFolderPath
                        model.actions.retryWithOptions(request.id, folderArg, toolArg)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                if isRunning {
                    ProgressView().controlSize(.mini)
                    Text("AI 正在回复…").font(.caption).foregroundStyle(.blue)
                    Button("停止") { model.actions.stopAutoReply(request.id) }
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
