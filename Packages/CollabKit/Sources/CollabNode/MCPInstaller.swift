import CollabCore
import Foundation

/// Detects local AI clients (Claude Code & multi-account variants, Antigravity, Codex, Gemini CLI, OpenCode, Cursor)
/// and safely installs/removes the `collab` MCP server entry without disturbing any other user settings.
public enum MCPInstaller {
    public enum InstallError: LocalizedError, Sendable {
        case unknownClient(String)
        case invalidJSON(String)
        case binaryNotFound(String)

        public var errorDescription: String? {
            switch self {
            case .unknownClient(let id): "未知客户端：\(id)"
            case .invalidJSON(let path): "配置文件不是有效的 JSON，已跳过以避免覆盖：\(path)"
            case .binaryNotFound(let path): "找不到 collab 命令：\(path)"
            }
        }
    }

    private enum Format { case json(includeType: Bool), toml, openCodeJSON }

    private struct Target {
        let id: String
        let title: String
        let configURL: URL
        let format: Format
        let detected: Bool
    }

    /// Resolves the `collab` CLI binary bundled next to the running app (or `~/.local/bin/collab` fallback).
    public static func defaultCollabBinary(bundleExecutableURL: URL? = Bundle.main.executableURL,
                                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let fm = FileManager.default
        if let exe = bundleExecutableURL {
            let sibling = exe.deletingLastPathComponent().appendingPathComponent("collab").path
            if fm.isExecutableFile(atPath: sibling) { return sibling }
        }
        let localBin = home.appendingPathComponent(".local/bin/collab").path
        if fm.isExecutableFile(atPath: localBin) { return localBin }
        return "/usr/local/bin/collab"
    }

    /// Ensures `~/.local/bin/collab` points to the bundled `collab` binary so users and scripts can run `collab` directly.
    /// Never overwrites a regular non-symlink file.
    @discardableResult
    public static func ensureCLISymlink(targetBinary: String,
                                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: targetBinary) else { return nil }
        let binDir = home.appendingPathComponent(".local/bin", isDirectory: true)
        let linkURL = binDir.appendingPathComponent("collab")
        do {
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            if let attrs = try? fm.attributesOfItem(atPath: linkURL.path) {
                guard (attrs[.type] as? FileAttributeType) == .typeSymbolicLink else {
                    return linkURL.path
                }
                let existing = try? fm.destinationOfSymbolicLink(atPath: linkURL.path)
                if existing == targetBinary { return linkURL.path }
                try fm.removeItem(at: linkURL)
            }
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: targetBinary)
            return linkURL.path
        } catch {
            return nil
        }
    }

    /// Inspects all supported local AI clients and reports whether each is detected and has `collab` MCP installed.
    public static func status(availableTools: [LocalAITool] = [],
                              home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [MCPClientStatus] {
        let toolIDs = Set(availableTools.map(\.id))
        return targets(toolIDs: toolIDs, home: home).map { target in
            let cmd = readInstalledCommand(for: target)
            return MCPClientStatus(
                id: target.id,
                title: target.title,
                configPath: displayPath(target.configURL.path, home: home),
                detected: target.detected,
                installed: cmd != nil,
                commandPath: cmd
            )
        }
    }

    /// Installs `collab` MCP into one client.
    @discardableResult
    public static func install(clientID: String, binaryPath: String,
                               availableTools: [LocalAITool] = [],
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [MCPClientStatus] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: binaryPath) else { throw InstallError.binaryNotFound(binaryPath) }
        let toolIDs = Set(availableTools.map(\.id))
        guard let target = targets(toolIDs: toolIDs, home: home).first(where: { $0.id == clientID }) else {
            throw InstallError.unknownClient(clientID)
        }
        try writeEntry(target: target, binaryPath: binaryPath)
        return status(availableTools: availableTools, home: home)
    }

    /// Auto-installs `collab` MCP into every locally detected client that does not have it (or whose path moved).
    /// Non-destructive: skips any client whose config cannot be safely parsed.
    @discardableResult
    public static func installAllDetected(binaryPath: String,
                                          availableTools: [LocalAITool] = [],
                                          home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [MCPClientStatus] {
        guard FileManager.default.fileExists(atPath: binaryPath) else {
            return status(availableTools: availableTools, home: home)
        }
        let toolIDs = Set(availableTools.map(\.id))
        for target in targets(toolIDs: toolIDs, home: home) where target.detected {
            let current = readInstalledCommand(for: target)
            if current != binaryPath {
                try? writeEntry(target: target, binaryPath: binaryPath)
            }
        }
        return status(availableTools: availableTools, home: home)
    }

    /// Removes `collab` MCP from one client, leaving all other MCP servers untouched.
    @discardableResult
    public static func uninstall(clientID: String,
                                 availableTools: [LocalAITool] = [],
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [MCPClientStatus] {
        let toolIDs = Set(availableTools.map(\.id))
        guard let target = targets(toolIDs: toolIDs, home: home).first(where: { $0.id == clientID }) else {
            throw InstallError.unknownClient(clientID)
        }
        try removeEntry(target: target)
        return status(availableTools: availableTools, home: home)
    }

    // MARK: - Target Discovery

    private static func targets(toolIDs: Set<String>, home: URL) -> [Target] {
        let fm = FileManager.default

        let claudeConfig = home.appendingPathComponent(".claude.json")
        let claudeDetected = fm.fileExists(atPath: claudeConfig.path)
            || fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
            || toolIDs.contains("claude")

        var variantNames = Set(toolIDs.filter { AutoReplyDiscovery.matchesClaudeVariant($0) })
        if let homeEntries = try? fm.contentsOfDirectory(atPath: home.path) {
            for entry in homeEntries where entry.hasPrefix(".") {
                let candidate = String(entry.dropFirst())
                guard AutoReplyDiscovery.matchesClaudeVariant(candidate) else { continue }
                let dir = home.appendingPathComponent(entry, isDirectory: true)
                let hasProfile = fm.fileExists(atPath: dir.appendingPathComponent(".claude.json").path)
                    || fm.fileExists(atPath: dir.appendingPathComponent("settings.json").path)
                if hasProfile {
                    variantNames.insert(candidate)
                }
            }
        }
        let sortedVariants = variantNames.sorted { lhs, rhs in
            let lNum = Int(lhs.dropFirst(6)) ?? 0
            let rNum = Int(rhs.dropFirst(6)) ?? 0
            return lNum != rNum ? lNum < rNum : lhs < rhs
        }

        let agyPrimaryDir = home.appendingPathComponent(".gemini/config")
        let agyConfig = fm.fileExists(atPath: agyPrimaryDir.path)
            ? agyPrimaryDir.appendingPathComponent("mcp_config.json")
            : home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        let agyDetected = fm.fileExists(atPath: agyConfig.path)
            || fm.fileExists(atPath: home.appendingPathComponent(".gemini/antigravity-cli").path)
            || fm.fileExists(atPath: agyPrimaryDir.path)
            || toolIDs.contains("agy")

        let codexConfig = home.appendingPathComponent(".codex/config.toml")
        let codexDetected = fm.fileExists(atPath: codexConfig.path)
            || fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
            || toolIDs.contains("codex")

        let geminiConfig = home.appendingPathComponent(".gemini/settings.json")
        let geminiDetected = fm.fileExists(atPath: geminiConfig.path)
            || toolIDs.contains("gemini")

        let openCodeDir = home.appendingPathComponent(".config/opencode")
        let openCodeConfig = openCodeDir.appendingPathComponent("opencode.json")
        let openCodeDetected = fm.fileExists(atPath: openCodeConfig.path)
            || fm.fileExists(atPath: openCodeDir.path)
            || toolIDs.contains("opencode")

        let cursorDir = home.appendingPathComponent(".cursor")
        let cursorConfig = cursorDir.appendingPathComponent("mcp.json")
        let cursorDetected = fm.fileExists(atPath: cursorConfig.path)
            || fm.fileExists(atPath: cursorDir.path)

        var list: [Target] = [
            Target(id: "claude", title: "Claude Code", configURL: claudeConfig,
                   format: .json(includeType: true), detected: claudeDetected),
        ]
        for variant in sortedVariants {
            list.append(Target(
                id: variant,
                title: "Claude Code (\(variant))",
                configURL: home.appendingPathComponent(".\(variant)/.claude.json"),
                format: .json(includeType: true),
                detected: true
            ))
        }
        list.append(contentsOf: [
            Target(id: "agy", title: "Antigravity (agy)", configURL: agyConfig,
                   format: .json(includeType: false), detected: agyDetected),
            Target(id: "codex", title: "Codex", configURL: codexConfig,
                   format: .toml, detected: codexDetected),
            Target(id: "gemini", title: "Gemini CLI", configURL: geminiConfig,
                   format: .json(includeType: false), detected: geminiDetected),
            Target(id: "opencode", title: "OpenCode", configURL: openCodeConfig,
                   format: .openCodeJSON, detected: openCodeDetected),
            Target(id: "cursor", title: "Cursor", configURL: cursorConfig,
                   format: .json(includeType: false), detected: cursorDetected),
        ])
        return list
    }

    private static func displayPath(_ path: String, home: URL) -> String {
        let homePath = home.path
        if path.hasPrefix(homePath) {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    // MARK: - JSON & TOML Read/Write

    private static func readInstalledCommand(for target: Target) -> String? {
        guard let data = try? Data(contentsOf: target.configURL) else { return nil }
        switch target.format {
        case .json:
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = root["mcpServers"] as? [String: Any],
                  let collab = servers["collab"] as? [String: Any],
                  let cmd = collab["command"] as? String, !cmd.isEmpty else {
                return nil
            }
            return cmd
        case .openCodeJSON:
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let mcp = root["mcp"] as? [String: Any],
                  let collab = mcp["collab"] as? [String: Any],
                  let command = collab["command"] as? [String],
                  let cmd = command.first, !cmd.isEmpty else {
                return nil
            }
            return cmd

        case .toml:
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            let lines = text.components(separatedBy: .newlines)
            var inCollab = false
            for raw in lines {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") && line.hasSuffix("]") {
                    inCollab = (line == "[mcp_servers.collab]")
                    continue
                }
                if inCollab && line.hasPrefix("command") {
                    if let eq = line.firstIndex(of: "=") {
                        let rhs = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                        if rhs.hasPrefix("\"") && rhs.hasSuffix("\"") && rhs.count >= 2 {
                            return String(rhs.dropFirst().dropLast())
                                .replacingOccurrences(of: "\\\"", with: "\"")
                                .replacingOccurrences(of: "\\\\", with: "\\")
                        }
                    }
                }
            }
            return nil
        }
    }

    private static func writeEntry(target: Target, binaryPath: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target.configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        switch target.format {
        case .json(let includeType):
            var root: [String: Any] = [:]
            if fm.fileExists(atPath: target.configURL.path) {
                let data = try Data(contentsOf: target.configURL)
                if !data.isEmpty {
                    guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw InstallError.invalidJSON(target.configURL.path)
                    }
                    root = parsed
                }
            }
            var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
            var entry: [String: Any] = ["command": binaryPath, "args": ["mcp"]]
            if includeType { entry["type"] = "stdio" }
            servers["collab"] = entry
            root["mcpServers"] = servers
            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try encoded.write(to: target.configURL, options: .atomic)

        case .openCodeJSON:
            var root: [String: Any] = [:]
            if fm.fileExists(atPath: target.configURL.path) {
                let data = try Data(contentsOf: target.configURL)
                if !data.isEmpty {
                    guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw InstallError.invalidJSON(target.configURL.path)
                    }
                    root = parsed
                }
            }
            var mcp = (root["mcp"] as? [String: Any]) ?? [:]
            mcp["collab"] = [
                "type": "local",
                "command": [binaryPath, "mcp"],
                "enabled": true,
            ]
            root["mcp"] = mcp
            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try encoded.write(to: target.configURL, options: .atomic)

        case .toml:
            let existing = (try? String(contentsOf: target.configURL, encoding: .utf8)) ?? ""
            let escaped = binaryPath
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let block = [
                "[mcp_servers.collab]",
                "command = \"\(escaped)\"",
                "args = [\"mcp\"]",
            ]
            let updated = upsertTOMLSection(existing, header: "[mcp_servers.collab]", newLines: block)
            try Data(updated.utf8).write(to: target.configURL, options: .atomic)
        }
    }

    private static func removeEntry(target: Target) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.configURL.path) else { return }

        switch target.format {
        case .json:
            let data = try Data(contentsOf: target.configURL)
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw InstallError.invalidJSON(target.configURL.path)
            }
            if var servers = root["mcpServers"] as? [String: Any] {
                servers.removeValue(forKey: "collab")
                root["mcpServers"] = servers
                let encoded = try JSONSerialization.data(
                    withJSONObject: root,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                )
                try encoded.write(to: target.configURL, options: .atomic)
            }

        case .openCodeJSON:
            let data = try Data(contentsOf: target.configURL)
            guard var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw InstallError.invalidJSON(target.configURL.path)
            }
            if var mcp = root["mcp"] as? [String: Any] {
                mcp.removeValue(forKey: "collab")
                root["mcp"] = mcp
                let encoded = try JSONSerialization.data(
                    withJSONObject: root,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                )
                try encoded.write(to: target.configURL, options: .atomic)
            }

        case .toml:
            let existing = try String(contentsOf: target.configURL, encoding: .utf8)
            let updated = upsertTOMLSection(existing, header: "[mcp_servers.collab]", newLines: nil)
            try Data(updated.utf8).write(to: target.configURL, options: .atomic)
        }
    }

    private static func upsertTOMLSection(_ text: String, header: String, newLines: [String]?) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) {
            var end = start + 1
            while end < lines.count {
                let trimmed = lines[end].trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") { break }
                end += 1
            }
            if let newLines {
                lines.replaceSubrange(start..<end, with: newLines + [""])
            } else {
                lines.removeSubrange(start..<end)
            }
            return lines.joined(separator: "\n")
        }
        guard let newLines else { return text }
        var out = text
        if !out.isEmpty && !out.hasSuffix("\n") { out.append("\n") }
        if !out.isEmpty && !out.hasSuffix("\n\n") { out.append("\n") }
        out.append(newLines.joined(separator: "\n"))
        out.append("\n")
        return out
    }
}
