import CollabCore
import SwiftUI

struct InboxTabView: View {
    let model: InboxModel
    var focusReviewsFirst: Bool = false

    private var hasAnyItem: Bool {
        !model.pendingPairings.isEmpty || !model.pending.isEmpty || !model.reviews.isEmpty
    }

    var body: some View {
        if !hasAnyItem {
            emptyState
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if focusReviewsFirst {
                    reviewsSection
                    pairingSection
                    approvalsSection
                } else {
                    pairingSection
                    approvalsSection
                    reviewsSection
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var pairingSection: some View {
        if !model.pendingPairings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeaderLabel("配对请求", count: model.pendingPairings.count)
                ForEach(model.pendingPairings) { contact in
                    PairingRequestCard(contact: contact, actions: model.actions)
                }
            }
        }
    }

    @ViewBuilder
    private var approvalsSection: some View {
        if !model.pending.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeaderLabel("待批准请求", count: model.pending.count)
                ForEach(model.pending) { request in
                    ApprovalCard(
                        request: request,
                        contactName: model.contactName(request.contactID),
                        actions: model.actions
                    )
                }
            }
        }
    }

    private var sortedReviews: [ReviewItem] {
        model.reviews.sorted { lhs, rhs in
            (lhs.request.status == .held) && (rhs.request.status != .held)
        }
    }

    @ViewBuilder
    private var reviewsSection: some View {
        if !model.reviews.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeaderLabel("待审核草稿", count: model.reviews.count)
                ForEach(sortedReviews) { item in
                    ReviewCard(
                        item: item,
                        contactName: model.contactName(item.request.contactID),
                        actions: model.actions
                    )
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("暂无待处理事项", systemImage: "tray")
        } description: {
            Text("同事的提问审批、草稿审核和配对请求会显示在这里。")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
        .padding(.horizontal, 20)
    }
}

// MARK: - Pairing Request Card

private struct PairingRequestCard: View {
    let contact: Contact
    let actions: InboxActions

    var body: some View {
        CardContainer(
            tint: Color.accentColor.opacity(0.05),
            border: Color.accentColor.opacity(0.22)
        ) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.badge.key")
                    .font(.body)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(contact.name)
                            .font(.subheadline.weight(.semibold))
                        Text("请求与你配对")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 8) {
                        Label(UIFormat.shortFingerprint(contact.nodeID), systemImage: "touchid")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        if !contact.address.isEmpty {
                            Text(contact.address)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Spacer()
                Button("拒绝", role: .destructive) {
                    actions.rejectPairing(contact.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("接受") {
                    actions.acceptPairing(contact.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Approval Card

private struct ApprovalCard: View {
    let request: Request
    let contactName: String
    let actions: InboxActions

    @State private var expanded = false

    private var isLongQuestion: Bool {
        request.question.count > 64 || request.question.contains("\n")
    }

    var body: some View {
        CardContainer {
            // Header: who + project + expiry
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(contactName)
                    .font(.subheadline.weight(.semibold))
                Text("·")
                    .foregroundStyle(.tertiary)
                Label(request.project, systemImage: "folder")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Label(UIFormat.remainingTime(until: request.expiresAt), systemImage: "clock")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize()
            }

            // Question (3-line clamp, expandable)
            VStack(alignment: .leading, spacing: 4) {
                Text(request.question)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(expanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture {
                        if isLongQuestion {
                            expanded.toggle()
                        }
                    }

                if isLongQuestion {
                    Button(expanded ? "收起" : "展开全文") {
                        expanded.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
            }

            // Metadata: short session id
            HStack(spacing: 6) {
                Text("会话 \(UIFormat.shortID(request.sessionID))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Divider()

            // Decision buttons
            HStack(spacing: 6) {
                Button("拒绝", role: .destructive) {
                    actions.decide(request.id, .deny)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 4)

                Button("允许一次") {
                    actions.decide(request.id, .allowOnce)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("本会话允许") {
                    actions.decide(request.id, .allowSession)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Review Card

private struct ReviewCard: View {
    let item: ReviewItem
    let contactName: String
    let actions: InboxActions

    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @State private var draftBody: String
    @State private var justSaved = false

    init(item: ReviewItem, contactName: String, actions: InboxActions) {
        self.item = item
        self.contactName = contactName
        self.actions = actions
        _draftBody = State(initialValue: item.draft.body)
    }

    private var isHeld: Bool {
        item.request.status == .held
    }

    private var hasUnsavedChanges: Bool {
        draftBody != item.draft.body
    }

    var body: some View {
        CardContainer(
            border: isHeld ? Color.red.opacity(0.45) : Color.primary.opacity(0.08)
        ) {
            // Header
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(contactName)
                    .font(.subheadline.weight(.semibold))
                Text("·")
                    .foregroundStyle(.tertiary)
                Label(item.request.project, systemImage: "folder")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                StatusChip(status: item.request.status)
            }

            // Question summary
            Text(item.request.question)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // Red warning flags when held (or flagged)
            if isHeld || !item.draft.flags.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(item.draft.flags.enumerated()), id: \.offset) { _, flag in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: flag.symbolName)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(flag.warningTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.red)
                                Text(flag.warningDetail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.red.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(7)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
                        )
                    }
                }
            }

            // Editable draft body
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("草稿正文 (v\(item.draft.version))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasUnsavedChanges {
                        Text("未保存")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if justSaved {
                        Text("已保存")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }

                Group {
                    if isSnapshotRender {
                        Text(draftBody)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(6)
                    } else {
                        TextEditor(text: $draftBody)
                            .font(.callout)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .frame(minHeight: 74, maxHeight: 112)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
            }

            // Sources
            if !item.draft.sources.isEmpty {
                SourceRefListView(sources: item.draft.sources)
            }

            // Expiry + Actions
            HStack(spacing: 6) {
                Button("拒绝", role: .destructive) {
                    actions.rejectDraft(item.request.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer(minLength: 4)

                Button("保存") {
                    actions.saveDraft(item.request.id, draftBody)
                    justSaved = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("批准发送") {
                    actions.approveSend(item.request.id, item.draft.sha256)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .onChange(of: item.draft.body) { _, newValue in
            draftBody = newValue
        }
    }
}

#Preview("待处理") {
    ScrollView {
        InboxTabView(model: .preview)
    }
    .frame(width: 380, height: 540)
}

#Preview("待处理（空）") {
    ScrollView {
        InboxTabView(model: .previewEmptyInbox)
    }
    .frame(width: 380, height: 420)
}
