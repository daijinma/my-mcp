import Foundation

public enum SecretScan {
    private static let patterns = [
        ("private-key", #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----"#),
        ("aws", #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#),
        ("google", #"\bAIza[A-Za-z0-9_-]{35}"#),
        ("github", #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#),
        ("slack", #"\bxox[baprs]-[A-Za-z0-9-]{12,}"#),
        ("openai", #"\bsk-[A-Za-z0-9_-]{16,}"#),
        ("assignment", #"(?i)\b(?:password|token|secret)\s*=\s*(?:["'][^"'\s]{6,}["']|[A-Za-z0-9_+/=-]{6,}(?![.\w(]))"#),
    ]
    private static let candidate = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/=_-]{40,}"#)

    public static func scan(_ text: String) -> [DraftFlag] {
        var flags = patterns.compactMap { name, pattern -> DraftFlag? in
            text.range(of: pattern, options: .regularExpression) == nil ? nil : .secret(pattern: name)
        }
        let range = NSRange(text.startIndex..., in: text)
        let found = candidate.matches(in: text, range: range).contains { match in
            guard let range = Range(match.range, in: text) else { return false }
            let bytes = text[range].utf8
            var counts: [UInt8: Int] = [:]
            for byte in bytes { counts[byte, default: 0] += 1 }
            let entropy = counts.values.reduce(0.0) { sum, count in
                let p = Double(count) / Double(bytes.count)
                return sum - p * log2(p)
            }
            return entropy >= 4.5
        }
        if found { flags.append(.secret(pattern: "high-entropy")) }
        return flags
    }
}
