import AppKit
import CollabCore
import SwiftUI

// MARK: - Snapshot Environment

private struct SnapshotRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isSnapshotRender: Bool {
        get { self[SnapshotRenderKey.self] }
        set { self[SnapshotRenderKey.self] = newValue }
    }
}

// MARK: - Pasteboard

enum Pasteboard {
    @MainActor
    static func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

// MARK: - RequestStatus Presentation

public extension RequestStatus {
    var zhLabel: String {
        switch self {
        case .received: "已收到"
        case .awaitingApproval: "待批准"
        case .processing: "等待回复"
        case .draftReady: "待审核"
        case .held: "已拦截"
        case .sent: "已发送"
        case .rejected: "已拒绝"
        case .expired: "已过期"
        case .cancelled: "已取消"
        case .revoked: "已撤销"
        case .failed: "失败"
        case .queued: "排队中"
        }
    }

    var systemColor: Color {
        switch self {
        case .received: .secondary
        case .awaitingApproval: .orange
        case .processing: .blue
        case .draftReady: .indigo
        case .held: .red
        case .sent: .green
        case .rejected: .red
        case .expired: .secondary
        case .cancelled: .secondary
        case .revoked: .orange
        case .failed: .red
        case .queued: .secondary
        }
    }
}

struct StatusChip: View {
    let status: RequestStatus

    var body: some View {
        Text(status.zhLabel)
            .font(.caption2.weight(.medium))
            .foregroundStyle(status.systemColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(status.systemColor.opacity(0.13), in: Capsule())
            .fixedSize()
    }
}

// MARK: - DraftFlag Presentation

extension DraftFlag {
    var summaryText: String {
        switch self {
        case .secret(let pattern):
            "疑似敏感信息（\(pattern)）"
        case .outOfScope(let path):
            "引用超出项目范围（\(path)）"
        case .executorError(let message):
            "执行异常（\(message)）"
        }
    }
}

// MARK: - Formatting Helpers

enum UIFormat {
    /// Online threshold per v2 spec: last seen < 2 min = online.
    static func isOnline(_ lastSeenAt: Date?, now: Date = Date()) -> Bool {
        guard let lastSeenAt else { return false }
        return now.timeIntervalSince(lastSeenAt) < 120
    }

    static func onlineLabel(_ lastSeenAt: Date?, now: Date = Date()) -> String {
        guard let lastSeenAt else { return "离线" }
        let seconds = max(0, Int(now.timeIntervalSince(lastSeenAt)))
        if seconds < 120 { return "在线" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前在线" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前在线" }
        return "离线"
    }

    static func shortFingerprint(_ nodeID: String) -> String {
        let cleaned = nodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > 12 else { return cleaned }
        let prefix = cleaned.prefix(12)
        var parts: [String] = []
        var idx = prefix.startIndex
        while idx < prefix.endIndex {
            let next = prefix.index(idx, offsetBy: 4, limitedBy: prefix.endIndex) ?? prefix.endIndex
            parts.append(String(prefix[idx..<next]))
            idx = next
        }
        return parts.joined(separator: " ") + "…"
    }

    static func remainingSessionText(until deadline: Date, now: Date = Date()) -> String {
        let seconds = Int(deadline.timeIntervalSince(now))
        if seconds <= 0 { return "即将过期" }
        let minutes = seconds / 60
        if minutes < 1 { return "剩余不足 1 分钟" }
        if minutes < 60 { return "剩余 \(minutes) 分钟" }
        let hours = max(1, Int((Double(minutes) / 60.0).rounded()))
        return "剩余 \(hours) 小时"
    }

    static func relativeAgo(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        let days = hours / 24
        return "\(days) 天前"
    }
}

// MARK: - Layout Primitives

/// Popover body container that shrinks to fit short screens and scrolls inside when taller than `maxHeight`.
/// In snapshot mode (`ImageRenderer`), avoids `ScrollView` (which draws blank in `ImageRenderer`)
/// and clips top-aligned content cleanly at `maxHeight`.
struct PopoverScrollBody<Content: View>: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    var maxHeight: CGFloat = 428
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isSnapshotRender {
            ViewThatFits(in: .vertical) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: maxHeight)
                    .overlay(alignment: .top) {
                        content()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .clipped()
            }
            .frame(maxHeight: maxHeight, alignment: .top)
        } else {
            ViewThatFits(in: .vertical) {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Fixed height: a ScrollView has no ideal height and collapses in popovers/windows otherwise.
                ScrollView {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: maxHeight)
            }
        }
    }
}

struct OnlineDot: View {
    let online: Bool
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: size, height: size)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CardBox<Content: View>: View {
    var tint: Color = Color(nsColor: .controlBackgroundColor)
    var border: Color = Color.primary.opacity(0.08)
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        )
    }
}

/// Native macOS switch interactively; pure-SwiftUI switch visual during `ImageRenderer` snapshot capture
/// (macOS `NSSwitch` renders as a placeholder icon in `ImageRenderer`).
struct NativeSwitchToggle: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @Binding var isOn: Bool

    var body: some View {
        if isSnapshotRender {
            Capsule()
                .fill(isOn ? Color.accentColor : Color.secondary.opacity(0.28))
                .frame(width: 28, height: 16)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                        .frame(width: 12, height: 12)
                        .padding(2)
                }
        } else {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}
