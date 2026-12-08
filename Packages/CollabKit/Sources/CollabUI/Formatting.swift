import CollabCore
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - Snapshot Environment Key

private struct SnapshotRenderKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isSnapshotRender: Bool {
        get { self[SnapshotRenderKey.self] }
        set { self[SnapshotRenderKey.self] = newValue }
    }
}

// MARK: - RequestStatus Presentation

public extension RequestStatus {
    var zhLabel: String {
        switch self {
        case .received: "已收到"
        case .awaitingApproval: "待批准"
        case .processing: "处理中"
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
            .background(status.systemColor.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

// MARK: - DraftFlag Presentation

extension DraftFlag {
    var warningTitle: String {
        switch self {
        case .secret: "疑似敏感信息"
        case .outOfScope: "引用超出范围"
        case .executorError: "执行器异常"
        }
    }

    var warningDetail: String {
        switch self {
        case .secret(let pattern): "命中规则：\(pattern)"
        case .outOfScope(let path): "路径：\(path)"
        case .executorError(let message): message
        }
    }

    var symbolName: String {
        switch self {
        case .secret: "key.fill"
        case .outOfScope: "folder.badge.questionmark"
        case .executorError: "exclamationmark.triangle.fill"
        }
    }
}

// MARK: - Formatting Helpers

enum UIFormat {
    static func shortID(_ id: String) -> String {
        guard id.count > 8 else { return id }
        return String(id.prefix(8))
    }

    static func shortFingerprint(_ nodeID: String) -> String {
        let cleaned = nodeID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > 12 else { return cleaned }
        let prefix = cleaned.prefix(12)
        // Group in 4-char chunks for easy visual verification: a1b2 c3d4 e5f6…
        var parts: [String] = []
        var idx = prefix.startIndex
        while idx < prefix.endIndex {
            let next = prefix.index(idx, offsetBy: 4, limitedBy: prefix.endIndex) ?? prefix.endIndex
            parts.append(String(prefix[idx..<next]))
            idx = next
        }
        return parts.joined(separator: " ") + "…"
    }

    static func remainingTime(until deadline: Date, now: Date = Date()) -> String {
        let seconds = Int(deadline.timeIntervalSince(now))
        if seconds <= 0 {
            return "已过期"
        }
        let minutes = seconds / 60
        if minutes < 1 {
            return "不足 1 分钟"
        }
        if minutes < 60 {
            return "剩余 \(minutes) 分钟"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        if remMinutes == 0 {
            return "剩余 \(hours) 小时"
        }
        return "剩余 \(hours) 小时 \(remMinutes) 分"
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

    static func lastSeen(_ date: Date?, now: Date = Date()) -> (text: String, online: Bool) {
        guard let date else { return ("离线", false) }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 {
            return ("刚刚在线", true)
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return ("\(minutes) 分钟前在线", minutes <= 15)
        }
        let hours = minutes / 60
        if hours < 6 {
            return ("\(hours) 小时前在线", false)
        }
        return ("离线", false)
    }
}

extension SourceRef {
    var displayText: String {
        if startLine == endLine {
            return "\(path):\(startLine)"
        }
        return "\(path):\(startLine)-\(endLine)"
    }
}

// MARK: - Snapshot-Friendly Scroll Container

/// Wraps content in a native `ScrollView` interactively, and renders a top-aligned clipped
/// container when captured via `ImageRenderer` (macOS `NSScrollView` draws blank in `ImageRenderer`).
struct PopoverScrollView<Content: View>: View {
    @Environment(\.isSnapshotRender) private var isSnapshotRender
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isSnapshotRender {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipped()
        } else {
            ScrollView {
                content()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Shared Subviews

struct SourceRefListView: View {
    let sources: [SourceRef]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("参考来源")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(sources, id: \.self) { src in
                HStack(spacing: 4) {
                    Image(systemName: "doc.text")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(src.displayText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }
}

struct SectionHeaderLabel: View {
    let title: String
    let count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let count {
                Text("\(count)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
            Spacer()
        }
    }
}

struct CardContainer<Content: View>: View {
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

struct QRCodeView: View {
    let text: String
    var size: CGFloat = 148

    var body: some View {
        if let cgImage = generateQR(from: text) {
            Image(decorative: cgImage, scale: 1.0)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }

    private func generateQR(from string: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        return context.createCGImage(output, from: output.extent)
    }
}
