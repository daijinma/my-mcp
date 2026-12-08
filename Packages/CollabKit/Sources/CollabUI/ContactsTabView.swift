import CollabCore
import SwiftUI

struct ContactsTabView: View {
    let model: InboxModel
    let onInvite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top action row
            HStack {
                Text("已配对联系人 (\(model.knownContacts.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onInvite()
                } label: {
                    Label("邀请同事", systemImage: "person.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if model.knownContacts.isEmpty {
                ContentUnavailableView {
                    Label("暂无联系人", systemImage: "person.2")
                } description: {
                    Text("点击「邀请同事」生成一次性配对链接或二维码。")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                ForEach(model.knownContacts) { contact in
                    ContactCard(
                        contact: contact,
                        sessions: model.activeSessions(for: contact.id),
                        onRevoke: model.actions.revokeGrant
                    )
                }
            }
        }
        .padding(12)
    }
}

private struct ContactCard: View {
    let contact: Contact
    let sessions: [Grant]
    let onRevoke: (_ grantID: String) -> Void

    var body: some View {
        let status = UIFormat.lastSeen(contact.lastSeenAt)

        VStack(alignment: .leading, spacing: 6) {
            // Contact identity + presence
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(status.online ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(contact.name)
                            .font(.subheadline.weight(.semibold))
                        if contact.status == .blocked {
                            Text("已屏蔽")
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.red.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(contact.address)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 4)

                Text(status.text)
                    .font(.caption2)
                    .foregroundStyle(status.online ? .green : .secondary)
                    .fixedSize()
            }

            // Exposed directory projects
            if !contact.directory.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("对方可查询项目")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    ForEach(contact.directory, id: \.name) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "folder")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(entry.name)
                                .font(.caption.weight(.medium))
                                .fixedSize()
                            if !entry.description.isEmpty {
                                Text(entry.description)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                Text("暂无对外公开的项目")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            // Active sessions for this contact
            if !sessions.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("活跃会话授权")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)

                    ForEach(sessions) { grant in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(grant.project)
                                        .font(.caption.weight(.medium))
                                    Text("·")
                                        .foregroundStyle(.tertiary)
                                    Text("会话 \(UIFormat.shortID(grant.sessionID))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Text(UIFormat.remainingTime(until: grant.expiresAt))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer(minLength: 4)

                            Button("撤销", role: .destructive) {
                                onRevoke(grant.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

#Preview("联系人") {
    ScrollView {
        ContactsTabView(model: .preview, onInvite: {})
    }
    .frame(width: 380, height: 540)
}
