import CryptoKit
import Foundation

extension Draft {
    /// SHA-256 hex of the canonical JSON (sorted keys) of `{body, sources}`. Binds send approval.
    public static func hash(body: String, sources: [SourceRef]) -> String {
        struct Content: Encodable {
            let body: String
            let sources: [SourceRef]
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Content contains only strings, integers and arrays, which JSONEncoder always supports.
        let encoded = try! encoder.encode(Content(body: body, sources: sources))
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }
}

func ulid(at date: Date) -> String {
    let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    let maxTimestamp: UInt64 = (1 << 48) - 1
    let milliseconds = date.timeIntervalSince1970 * 1_000
    let timestamp = UInt64(max(0, min(Double(maxTimestamp), milliseconds)))
    var random = SystemRandomNumberGenerator()
    var result = ""
    for shift in stride(from: 45, through: 0, by: -5) {
        result.append(alphabet[Int((timestamp >> shift) & 31)])
    }
    for _ in 0..<16 {
        result.append(alphabet[Int.random(in: 0..<32, using: &random)])
    }
    return result
}
