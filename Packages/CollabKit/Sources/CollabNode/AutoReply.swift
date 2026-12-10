import CollabCore
import Darwin
import Foundation
import OSLog

private let autoReplyLogger = Logger(subsystem: "MyMCP", category: "AutoReply")

/// Owner-chosen local AI CLI that answers allowed requests by itself (design §0 "auto reply").
/// The question reaches the command through a `0600` temp file (`COLLAB_PROMPT_FILE`), never through the shell command line.
public enum AutoReplyPreset: String, CaseIterable, Sendable {
    case claude, codex

    public var title: String { self == .claude ? "Claude Code" : "Codex" }
    /// Read-only modes: no shell edits, no file writes, no web.
    public var command: String {
        switch self {
        case .claude: Self.claudeCommand("claude")
        case .codex: #"codex exec --sandbox read-only --skip-git-repo-check --json -c 'approval_policy="never"' -"#
        }
    }

    static func claudeCommand(_ binary: String) -> String {
        AutoReplySessionCLI.scopedCommand(binaryPath: binary, args: AutoReplySessionCLI.claudeArgs(sessionFlag: nil))
    }
}

/// Output wire format used by a local AI CLI invocation so AutoReply can extract both the answer text
/// and the native CLI session ID (e.g. Claude JSON `session_id`, Codex JSONL `thread_id`, agy JSON `conversation_id`, OpenCode `sessionID`).
public enum AutoReplyOutputMode: Sendable, Equatable {
    case plainText
    case claudeJSON
    case codexJSONL
    case agyJSON
    case openCodeJSONL
}

/// One concrete shell invocation plan for a fresh or resumed native local AI CLI session.
public struct AutoReplyInvocation: Sendable, Equatable {
    public var command: String
    public var outputMode: AutoReplyOutputMode
    public var preassignedSessionID: String?
    public var isResume: Bool
}

/// Builds fresh and resumed native CLI commands for all supported local AI tools
/// (`claude`/`claude<N>`, `codex`, `gemini`, `agy`, `opencode`) and parses their output.
public enum AutoReplySessionCLI {
    public enum Family: Sendable, Equatable {
        case claude, codex, gemini, agy, opencode
    }

    public static func family(forToolID toolID: String?, binaryPath: String?) -> Family? {
        guard let toolID, !toolID.isEmpty else { return nil }
        let base = binaryPath.map { ($0 as NSString).lastPathComponent }
        // Do not rewrite custom test wrappers (e.g. binaryPath == "/bin/sh").
        if let base, base == "sh" || base == "zsh" || base == "bash" { return nil }
        if toolID == "claude" || AutoReplyDiscovery.matchesClaudeVariant(toolID) { return .claude }
        if toolID == "codex" { return .codex }
        if toolID == "gemini" { return .gemini }
        if toolID == "agy" { return .agy }
        if toolID == "opencode" { return .opencode }
        return nil
    }

    static func claudeArgs(sessionFlag: String?) -> String {
        let sessionPart = sessionFlag.map { " \($0)" } ?? ""
        return #"-p\#(sessionPart) --output-format json --permission-mode dontAsk --allowedTools "Read,Grep,Glob,Bash(git log:*),Bash(git show:*),Bash(git diff:*),Bash(git status:*),Bash(ls:*),Bash(rg:*)" --disallowedTools "Edit,Write,NotebookEdit,WebFetch,WebSearch,Task""#
    }

    public static func invocation(
        toolID: String?,
        binaryPath: String?,
        fallbackCommand: String,
        resumeSessionID: String?,
        freshSessionUUID: String = UUID().uuidString.lowercased()
    ) -> AutoReplyInvocation {
        guard let family = family(forToolID: toolID, binaryPath: binaryPath) else {
            return AutoReplyInvocation(
                command: fallbackCommand, outputMode: .plainText,
                preassignedSessionID: resumeSessionID, isResume: false
            )
        }
        let binary = binaryPath ?? toolID ?? ""
        let resuming = resumeSessionID.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }

        switch family {
        case .claude:
            let sid = resuming ?? freshSessionUUID
            let sessionFlag = resuming != nil ? "--resume \(shellQuote(sid))" : "--session-id \(shellQuote(sid))"
            return AutoReplyInvocation(
                command: scopedCommand(binaryPath: binary, args: claudeArgs(sessionFlag: sessionFlag)),
                outputMode: .claudeJSON, preassignedSessionID: sid, isResume: resuming != nil
            )
        case .codex:
            if let sid = resuming {
                let args = #"exec resume --skip-git-repo-check --json -c 'sandbox_mode="read-only"' -c 'approval_policy="never"' \#(shellQuote(sid)) -"#
                return AutoReplyInvocation(
                    command: scopedCommand(binaryPath: binary, args: args),
                    outputMode: .codexJSONL, preassignedSessionID: sid, isResume: true
                )
            } else {
                let args = #"exec --sandbox read-only --skip-git-repo-check --json -c 'approval_policy="never"' -"#
                return AutoReplyInvocation(
                    command: scopedCommand(binaryPath: binary, args: args),
                    outputMode: .codexJSONL, preassignedSessionID: nil, isResume: false
                )
            }
        case .gemini:
            let sid = resuming ?? freshSessionUUID
            let sessionFlag = resuming != nil ? "--resume \(shellQuote(sid))" : "--session-id \(shellQuote(sid))"
            let args = #"--approval-mode plan --skip-trust \#(sessionFlag) -p """#
            return AutoReplyInvocation(
                command: scopedCommand(binaryPath: binary, args: args),
                outputMode: .plainText, preassignedSessionID: sid, isResume: resuming != nil
            )
        case .agy:
            if let sid = resuming {
                let args = #"--mode plan --dangerously-skip-permissions --resume \#(shellQuote(sid)) --output-format json -p="$__collab_prompt""#
                return AutoReplyInvocation(
                    command: stdinVarCommand(binaryPath: binary, args: args),
                    outputMode: .agyJSON, preassignedSessionID: sid, isResume: true
                )
            } else {
                let args = #"--mode plan --dangerously-skip-permissions --output-format json -p="$__collab_prompt""#
                return AutoReplyInvocation(
                    command: stdinVarCommand(binaryPath: binary, args: args),
                    outputMode: .agyJSON, preassignedSessionID: nil, isResume: false
                )
            }
        case .opencode:
            if let sid = resuming {
                let args = #"run --pure -s \#(shellQuote(sid)) --format json "$__collab_prompt""#
                return AutoReplyInvocation(
                    command: stdinVarCommand(binaryPath: binary, args: args),
                    outputMode: .openCodeJSONL, preassignedSessionID: sid, isResume: true
                )
            } else {
                let args = #"run --pure --format json "$__collab_prompt""#
                return AutoReplyInvocation(
                    command: stdinVarCommand(binaryPath: binary, args: args),
                    outputMode: .openCodeJSONL, preassignedSessionID: nil, isResume: false
                )
            }
        }
    }

    /// Parses raw stdout according to `outputMode`, extracting the model's answer text (which may contain `<answer>`/`<sources>`)
    /// and the resolved native CLI session ID (if reported). Throws when structured CLI output signals an error or missing answer.
    public static func parseOutput(
        _ stdout: String, mode: AutoReplyOutputMode, fallbackSessionID: String?
    ) throws -> (text: String, sessionID: String?) {
        switch mode {
        case .plainText:
            return (stdout, fallbackSessionID)
        case .claudeJSON:
            var sessionID = fallbackSessionID
            var foundJSON = false
            var parsedResult: String?
            var errorDetail: String?
            let candidates = [stdout.trimmingCharacters(in: .whitespacesAndNewlines)]
                + stdout.split(whereSeparator: \.isNewline).reversed().map { $0.trimmingCharacters(in: .whitespaces) }
            for candidate in candidates where candidate.hasPrefix("{") {
                guard let obj = decodeObject(candidate) else { continue }
                foundJSON = true
                if let sid = firstString(in: obj, keys: ["session_id", "sessionId"]) {
                    sessionID = sid
                }
                let isErr = (obj["is_error"] as? Bool) == true
                let subtype = (obj["subtype"] as? String)?.lowercased() ?? ""
                if isErr || subtype.contains("error") {
                    errorDetail = firstString(in: obj, keys: ["result", "message"])
                        ?? extractErrorMessage(from: obj["error"])
                        ?? "Claude 执行出错"
                    break
                }
                if let res = firstString(in: obj, keys: ["result", "response", "text", "output", "content"]) {
                    parsedResult = res
                    break
                }
            }
            if let errorDetail {
                throw AutoReplyRunner.Failure(errorDetail)
            }
            if foundJSON {
                guard let parsedResult, !parsedResult.isEmpty else {
                    throw AutoReplyRunner.Failure("Claude 未返回有效回答")
                }
                return (parsedResult, sessionID)
            }
            return (stdout, sessionID)
        case .codexJSONL:
            var sessionID = fallbackSessionID
            var lastText: String?
            var errorMessage: String?
            for line in stdout.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("{"), let obj = decodeObject(trimmed) else { continue }
                if let tid = firstString(in: obj, keys: ["thread_id", "session_id"]) {
                    sessionID = tid
                }
                let eventType = (obj["type"] as? String)?.lowercased()
                if eventType == "error" || eventType == "turn.failed" {
                    errorMessage = firstString(in: obj, keys: ["message"])
                        ?? extractErrorMessage(from: obj["error"])
                        ?? errorMessage
                }
                if let item = obj["item"] as? [String: Any], (item["type"] as? String) == "agent_message" {
                    if let text = item["text"] as? String, !text.isEmpty {
                        lastText = text
                    } else if let content = item["content"] as? [[String: Any]] {
                        let joined = content.compactMap { $0["text"] as? String }.joined()
                        if !joined.isEmpty { lastText = joined }
                    }
                }
            }
            if let lastText {
                return (lastText, sessionID)
            }
            throw AutoReplyRunner.Failure(errorMessage ?? "Codex 未返回有效回答")
        case .agyJSON:
            var sessionID = fallbackSessionID
            var extractedText: String?
            var errorDetail: String?
            let candidates = [stdout.trimmingCharacters(in: .whitespacesAndNewlines)]
                + stdout.split(whereSeparator: \.isNewline).reversed().map { $0.trimmingCharacters(in: .whitespaces) }
            for candidate in candidates where candidate.hasPrefix("{") {
                guard let obj = decodeObject(candidate) else { continue }
                if let sid = firstString(in: obj, keys: ["conversation_id", "conversationId", "session_id", "sessionId"]) {
                    sessionID = sid
                }
                let isErr = (obj["is_error"] as? Bool) == true
                let subtype = (obj["subtype"] as? String)?.lowercased() ?? ""
                let status = (obj["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hasBadStatus = !status.isEmpty && status.uppercased() != "SUCCESS"
                if isErr || subtype.hasPrefix("error") || obj["error"] != nil || hasBadStatus {
                    errorDetail = extractErrorMessage(from: obj["error"])
                        ?? firstString(in: obj, keys: ["message", "result", "response", "text"])
                        ?? (hasBadStatus ? "Antigravity 状态异常：\(status)" : "Antigravity 执行出错")
                    break
                }
                if let text = firstString(in: obj, keys: ["result", "response", "text", "output", "content"]) {
                    extractedText = text
                    break
                }
            }
            if let errorDetail {
                throw AutoReplyRunner.Failure(errorDetail)
            }
            if let extractedText {
                return (extractedText, sessionID)
            }
            throw AutoReplyRunner.Failure("Antigravity 未返回有效回答")
        case .openCodeJSONL:
            var sessionID = fallbackSessionID
            var textChunks: [String] = []
            var fallbackMessage: String?
            var errorMessage: String?
            for line in stdout.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("{"), let obj = decodeObject(trimmed) else { continue }
                if let sid = firstString(in: obj, keys: ["sessionID", "session_id", "sessionId"]) {
                    sessionID = sid
                }
                if (obj["type"] as? String)?.lowercased() == "error" {
                    errorMessage = extractErrorMessage(from: obj["error"])
                        ?? firstString(in: obj, keys: ["message", "text"])
                        ?? "OpenCode 执行出错"
                }
                if let part = obj["part"] as? [String: Any] {
                    if let sid = firstString(in: part, keys: ["sessionID", "session_id", "sessionId"]) {
                        sessionID = sid
                    }
                    if let text = part["text"] as? String, !text.isEmpty,
                       (obj["type"] as? String) == "text" || (part["type"] as? String) == "text" {
                        textChunks.append(text)
                    }
                }
                if let text = firstString(in: obj, keys: ["text", "result", "response", "content"]) {
                    if (obj["type"] as? String) == "text" {
                        textChunks.append(text)
                    } else {
                        fallbackMessage = text
                    }
                }
            }
            if !textChunks.isEmpty {
                return (textChunks.joined(), sessionID)
            }
            if let errorMessage {
                throw AutoReplyRunner.Failure(errorMessage)
            }
            if let fallbackMessage {
                return (fallbackMessage, sessionID)
            }
            throw AutoReplyRunner.Failure("OpenCode 未返回有效回答")
        }
    }

    static func isJSONObject(_ s: String) -> Bool {
        decodeObject(s) != nil
    }

    private static func extractErrorMessage(from value: Any?) -> String? {
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let dict = value as? [String: Any] {
            if let msg = firstString(in: dict, keys: ["message", "detail", "error"]) {
                return msg
            }
            if let data = dict["data"] as? [String: Any],
               let msg = firstString(in: data, keys: ["message", "detail", "error"]) {
                return msg
            }
            if let name = firstString(in: dict, keys: ["name"]) {
                return name
            }
        }
        return nil
    }

    private static func decodeObject(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    private static func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func scopedCommand(binaryPath: String, args: String) -> String {
        if binaryPath.contains("/") {
            let binDir = (binaryPath as NSString).deletingLastPathComponent
            return "PATH=\(shellQuote(binDir)):\"$PATH\" \(shellQuote(binaryPath)) \(args)"
        }
        return "\(shellQuote(binaryPath)) \(args)"
    }

    static func stdinVarCommand(binaryPath: String, args: String) -> String {
        if binaryPath.contains("/") {
            let binDir = (binaryPath as NSString).deletingLastPathComponent
            return #"__collab_prompt="$(cat)"; PATH="# + shellQuote(binDir) + #":"$PATH" "# + shellQuote(binaryPath) + " " + args + " </dev/null"
        }
        return #"__collab_prompt="$(cat)"; "# + shellQuote(binaryPath) + " " + args + " </dev/null"
    }
}

public enum AutoReplyDiscovery {
    private static let claudeVariantPattern = try! NSRegularExpression(pattern: #"^claude\d+$"#)

    /// Detects locally installed AI CLI tools from the user's login shell PATH and common binary locations.
    public static func detectLocalTools(shell: [String] = ["/bin/zsh", "-lc"]) -> [LocalAITool] {
        let dirs = searchDirectories(shell: shell)
        var seen: [String: String] = [:] // tool name -> full path
        let fm = FileManager.default

        func recordIfExecutable(_ name: String, in dir: String) {
            guard seen[name] == nil else { return }
            let path = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: path) {
                seen[name] = path
            }
        }

        let fixedNames = ["claude", "codex", "gemini", "agy", "opencode"]
        for dir in dirs {
            for name in fixedNames {
                recordIfExecutable(name, in: dir)
            }
            if let entries = try? fm.contentsOfDirectory(atPath: dir) {
                for entry in entries where matchesClaudeVariant(entry) {
                    recordIfExecutable(entry, in: dir)
                }
            }
        }

        func builtCommand(id: String, path: String) -> String {
            AutoReplySessionCLI.invocation(
                toolID: id, binaryPath: path, fallbackCommand: path, resumeSessionID: nil
            ).command
        }

        var tools: [LocalAITool] = []
        if let path = seen["claude"] {
            tools.append(LocalAITool(id: "claude", title: "Claude Code", binaryPath: path,
                                     command: builtCommand(id: "claude", path: path)))
        }
        let claudeVariants = seen.keys.filter(matchesClaudeVariant).sorted { lhs, rhs in
            let lNum = Int(lhs.dropFirst(6)) ?? 0
            let rNum = Int(rhs.dropFirst(6)) ?? 0
            return lNum != rNum ? lNum < rNum : lhs < rhs
        }
        for variant in claudeVariants {
            if let path = seen[variant] {
                tools.append(LocalAITool(id: variant, title: "Claude Code (\(variant))", binaryPath: path,
                                         command: builtCommand(id: variant, path: path)))
            }
        }
        if let path = seen["codex"] {
            tools.append(LocalAITool(id: "codex", title: "Codex", binaryPath: path,
                                     command: builtCommand(id: "codex", path: path)))
        }
        if let path = seen["gemini"] {
            tools.append(LocalAITool(id: "gemini", title: "Gemini CLI", binaryPath: path,
                                     command: builtCommand(id: "gemini", path: path)))
        }
        if let path = seen["agy"] {
            tools.append(LocalAITool(id: "agy", title: "Antigravity (agy)", binaryPath: path,
                                     command: builtCommand(id: "agy", path: path)))
        }
        if let path = seen["opencode"] {
            tools.append(LocalAITool(id: "opencode", title: "OpenCode", binaryPath: path,
                                     command: builtCommand(id: "opencode", path: path)))
        }
        return tools
    }

    static func matchesClaudeVariant(_ name: String) -> Bool {
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return claudeVariantPattern.firstMatch(in: name, range: range) != nil
    }

    private static func searchDirectories(shell: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func add(_ dir: String) {
            let expanded = (dir as NSString).expandingTildeInPath
            guard !expanded.isEmpty, seen.insert(expanded).inserted else { return }
            result.append(expanded)
        }

        if let shellPath = readShellPATH(shell: shell) {
            for part in shellPath.split(separator: ":") {
                add(String(part))
            }
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for part in envPath.split(separator: ":") {
                add(String(part))
            }
        }
        for fallback in [
            "~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/.opencode/bin",
            "~/.volta/bin", "~/.bun/bin", "~/.asdf/shims", "~/.local/share/mise/shims",
            "~/.npm-global/bin", "/usr/bin"
        ] {
            add(fallback)
        }
        // Check NVM node bin directories in case GUI launch didn't inherit nvm PATH.
        let nvmBase = ("~/.nvm/versions/node" as NSString).expandingTildeInPath
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmBase) {
            for version in versions.sorted().reversed() {
                add((nvmBase as NSString).appendingPathComponent("\(version)/bin"))
            }
        }
        return result
    }

    private static func readShellPATH(shell: [String]) -> String? {
        guard let exe = shell.first, !exe.isEmpty else { return nil }
        let outURL = try? AutoReplyRunner.createPrivateTempFile(prefix: "mymcp-path", suffix: ".out")
        defer { if let outURL { try? FileManager.default.removeItem(at: outURL) } }

        let command: String
        let args: [String]
        if (exe as NSString).lastPathComponent == "zsh" {
            command = #"[ -f ~/.zshrc ] && source ~/.zshrc >/dev/null 2>&1 </dev/null || true; printf '__COLLAB_PATH__=%s\n' "$PATH""#
            args = ["-lc", command]
        } else {
            command = #"printf '__COLLAB_PATH__=%s\n' "$PATH""#
            args = Array(shell.dropFirst()) + [command]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if let outURL, let outHandle = try? FileHandle(forWritingTo: outURL) {
            process.standardOutput = outHandle
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.1)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        guard let outURL, let data = try? Data(contentsOf: outURL) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            if line.hasPrefix("__COLLAB_PATH__=") {
                return String(line.dropFirst("__COLLAB_PATH__=".count))
            }
        }
        return nil
    }
}

public struct AutoReplyState: Sendable, Equatable {
    public var command: String?
    public var running: Set<String>
    public var errors: [String: String]
}

extension NodeHost {
    /// Scans the host machine for installed AI CLIs and caches them off-actor.
    @discardableResult
    public func refreshDetectedTools() async -> [LocalAITool] {
        let shell = config.autoReplyShell
        let tools = await Task.detached(priority: .utility) {
            AutoReplyDiscovery.detectLocalTools(shell: shell)
        }.value
        detectedTools = tools
        changed()
        return tools
    }

    /// Test hook / manual override for available local AI tools.
    public func setDetectedTools(_ tools: [LocalAITool]) {
        detectedTools = tools
        changed()
    }

    public var availableTools: [LocalAITool] { detectedTools }

    public var currentReplyDefaults: ReplyDefaults { replyDefaults }

    public func setReplyDefaults(_ defaults: ReplyDefaults) async {
        replyDefaults = defaults
        await core.setSafetyHoldEnabled(defaults.safetyHoldEnabled)
        if let toolID = defaults.toolID, !toolID.isEmpty, toolID != "manual" {
            autoReplyCommand = command(forToolID: toolID)
        } else {
            autoReplyCommand = nil
        }
        autoReplyErrors.removeAll()
        scheduleAutoReplies()
        changed()
    }

    /// nil turns auto reply off. Takes effect for the next allowed request.
    public func setAutoReply(command: String?) {
        autoReplyCommand = command?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        autoReplyErrors.removeAll()
        scheduleAutoReplies()
        changed()
    }

    public var autoReply: AutoReplyState {
        AutoReplyState(command: autoReplyCommand, running: autoReplyRunning, errors: autoReplyErrors)
    }

    public func retryAutoReply(_ requestID: String) {
        autoReplyStopped.remove(requestID)
        autoReplyErrors[requestID] = nil
        if autoReplyRunning.contains(requestID) {
            autoReplyRestart.insert(requestID)
            autoReplyCancel[requestID]?()
        } else {
            scheduleAutoReplies()
        }
        changed()
    }

    /// Stops a running/hung auto-reply process immediately so the owner can switch AI tool or reply manually.
    public func stopAutoReply(_ requestID: String) {
        autoReplyRestart.remove(requestID)
        autoReplyStopped.insert(requestID)
        autoReplyCancel[requestID]?()
        autoReplyErrors[requestID] = "已停止，可切换 AI 工具后重试"
        changed()
    }

    /// Cancels any active or queued auto-reply runs for revoked/cancelled/deleted requests without recording an error.
    public func cancelAutoReplies(for requestIDs: [String]) {
        guard !requestIDs.isEmpty else { return }
        for id in requestIDs {
            autoReplyRestart.remove(id)
            autoReplyStopped.insert(id)
            autoReplyErrors[id] = nil
            autoReplyCancel[id]?()
        }
        changed()
    }

    /// Terminates all active auto-reply subprocesses and waits for the worker loop during node shutdown.
    func stopAllAutoReplies() async {
        for id in autoReplyRunning {
            autoReplyStopped.insert(id)
        }
        autoReplyRestart.removeAll()
        let cancels = Array(autoReplyCancel.values)
        for cancel in cancels { cancel() }
        let task = autoReplyTask
        task?.cancel()
        await task?.value
        autoReplyTask = nil
        autoReplyRunning.removeAll()
        autoReplyCancel.removeAll()
        autoReplyStopped.removeAll()
    }

    /// Switches the AI tool and/or folder on a processing request (terminating any stuck run) and retries immediately.
    public func retryAutoReply(_ requestID: String, folderPath: String?, aiTool: String?) async throws {
        autoReplyStopped.remove(requestID)
        _ = try await core.reassignProcessing(requestID: requestID, folderPath: folderPath, aiTool: aiTool)
        autoReplyErrors[requestID] = nil
        if autoReplyRunning.contains(requestID) {
            autoReplyRestart.insert(requestID)
            autoReplyCancel[requestID]?()
        } else {
            scheduleAutoReplies()
        }
        changed()
    }

    func command(forToolID toolID: String) -> String? {
        if toolID == "manual" || toolID.isEmpty { return nil }
        if let found = detectedTools.first(where: { $0.id == toolID }) {
            return found.command
        }
        if AutoReplySessionCLI.family(forToolID: toolID, binaryPath: nil) != nil {
            return AutoReplySessionCLI.invocation(
                toolID: toolID, binaryPath: nil, fallbackCommand: toolID, resumeSessionID: nil
            ).command
        }
        return nil
    }

    func resolveAutoReplyTarget(for request: Request) -> (toolID: String?, binaryPath: String?, fallbackCommand: String)? {
        if let aiTool = request.aiTool, !aiTool.isEmpty {
            if aiTool == "manual" { return nil }
            if let found = detectedTools.first(where: { $0.id == aiTool }) {
                return (aiTool, found.binaryPath, found.command)
            }
            if let cmd = command(forToolID: aiTool) {
                return (aiTool, nil, cmd)
            }
            return nil
        }
        guard let fallback = autoReplyCommand else { return nil }
        if let defaultID = replyDefaults.toolID, !defaultID.isEmpty, defaultID != "manual" {
            if let found = detectedTools.first(where: { $0.id == defaultID }), found.command == fallback {
                return (defaultID, found.binaryPath, fallback)
            }
            if command(forToolID: defaultID) == fallback {
                return (defaultID, nil, fallback)
            }
        }
        return (nil, nil, fallback)
    }

    func resolveAutoReplyCommand(for request: Request) -> String? {
        resolveAutoReplyTarget(for: request)?.fallbackCommand
    }

    /// Answers allowed (processing) requests one at a time. Safe to call often; a second call while busy is a no-op.
    /// Reuses each thread's native local AI CLI session when available, automatically falling back to a fresh
    /// session seeded with thread history if resume fails or tool/folder changed; also falls back across other
    /// detected built-in CLI tools if the primary fresh run fails with a non-cancel/non-timeout error.
    public func scheduleAutoReplies() {
        guard autoReplyTask == nil, isRunning else { return }
        autoReplyTask = Task { await drainAutoReplies() }
    }

    private func drainAutoReplies() async {
        defer { autoReplyTask = nil }
        while isRunning,
              let allowed = try? await core.allowedIncoming(),
              let next = allowed.first(where: { autoReplyErrors[$0.id] == nil && $0.aiTool != "manual" }) {
            guard let target = resolveAutoReplyTarget(for: next) else {
                let explicitTool = next.aiTool?.trimmingCharacters(in: .whitespacesAndNewlines)
                let defaultTool = replyDefaults.toolID?.trimmingCharacters(in: .whitespacesAndNewlines)
                let missingTool = (explicitTool?.isEmpty == false ? explicitTool : nil)
                    ?? (defaultTool?.isEmpty == false && defaultTool != "manual" ? defaultTool : nil)
                guard let missingTool else { break }
                autoReplyErrors[next.id] = "未找到可用的 AI 工具（\(missingTool)），请切换 AI 工具或手动回复"
                autoReplyLogger.error("Missing AI tool \(missingTool, privacy: .private) for request \(next.id, privacy: .private)")
                changed()
                continue
            }

            autoReplyRunning.insert(next.id)
            changed()
            do {
                let contact = try await contact(next.contactID)
                let thread: ConversationThread? = if let tid = next.threadID { try? await core.thread(tid) } else { nil }
                guard let cwd = try await resolveFolder(for: next, thread: thread) else {
                    throw AutoReplyRunner.Failure("未指定文件夹位置")
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
                    throw AutoReplyRunner.Failure("文件夹不存在：\(cwd)")
                }

                var usedToolID = target.toolID
                let result: (body: String, sources: [SourceRef], sessionID: String?)
                do {
                    result = try await runTargetWithSessionFallback(
                        request: next, contactName: contact.displayName,
                        thread: thread, target: target, cwd: cwd
                    )
                } catch {
                    if autoReplyStopped.contains(next.id) || autoReplyRestart.contains(next.id) {
                        throw error
                    }
                    if let failure = error as? AutoReplyRunner.Failure, failure.isTimeout || failure.isCancelled {
                        throw error
                    }
                    let isBuiltInFamily = AutoReplySessionCLI.family(
                        forToolID: target.toolID, binaryPath: target.binaryPath
                    ) != nil
                    let alternates = isBuiltInFamily ? detectedTools.filter { alt in
                        alt.id != target.toolID &&
                        AutoReplySessionCLI.family(forToolID: alt.id, binaryPath: alt.binaryPath) != nil
                    } : []
                    guard !alternates.isEmpty else { throw error }

                    var fallbackResult: (body: String, sources: [SourceRef], sessionID: String?)?
                    var lastError: Error = error
                    for alt in alternates {
                        if autoReplyStopped.contains(next.id) || autoReplyRestart.contains(next.id) {
                            throw lastError
                        }
                        autoReplyLogger.warning("Primary tool \(target.toolID ?? "unknown", privacy: .private) failed (\(String(describing: lastError), privacy: .private)); falling back to \(alt.id, privacy: .private)")
                        do {
                            let fullHistory = try await core.history(contactID: next.contactID, before: next.id)
                            let freshPrompt = Prompt.autoAnswer(
                                request: next, from: contact.displayName, projectPath: cwd, history: fullHistory
                            )
                            let altInv = AutoReplySessionCLI.invocation(
                                toolID: alt.id, binaryPath: alt.binaryPath,
                                fallbackCommand: alt.command, resumeSessionID: nil
                            )
                            fallbackResult = try await executeAutoReply(
                                requestID: next.id, threadID: next.threadID, invocation: altInv,
                                cwd: cwd, prompt: freshPrompt
                            )
                            usedToolID = alt.id
                            break
                        } catch {
                            lastError = error
                            if autoReplyStopped.contains(next.id) || autoReplyRestart.contains(next.id) {
                                throw error
                            }
                            if let failure = error as? AutoReplyRunner.Failure, failure.isTimeout || failure.isCancelled {
                                throw error
                            }
                        }
                    }
                    guard let succeeded = fallbackResult else { throw lastError }
                    result = succeeded
                }

                if isRunning && !autoReplyStopped.contains(next.id) {
                    _ = try await core.answer(
                        requestID: next.id, body: result.body, sources: result.sources, author: .executor
                    )
                    if let tid = next.threadID {
                        try? await core.updateThreadSession(
                            threadID: tid, folderPath: cwd, aiTool: usedToolID,
                            aiSessionID: result.sessionID, syncedAt: next.createdAt
                        )
                    }
                }
                autoReplyStopped.remove(next.id)
            } catch {
                let currentStatus = try? await core.request(next.id).status
                let isDoneOrMissing = !isRunning || currentStatus == nil || currentStatus?.isTerminal == true
                if isDoneOrMissing {
                    autoReplyRestart.remove(next.id)
                    autoReplyStopped.remove(next.id)
                    autoReplyErrors[next.id] = nil
                } else if autoReplyRestart.remove(next.id) != nil {
                    autoReplyErrors[next.id] = nil
                } else if autoReplyStopped.remove(next.id) != nil {
                    autoReplyErrors[next.id] = "已停止，可切换 AI 工具后重试"
                } else {
                    let msg = (error as? AutoReplyRunner.Failure)?.message ?? error.localizedDescription
                    autoReplyErrors[next.id] = msg
                    autoReplyLogger.error("Auto-reply failed for \(next.id, privacy: .private): \(msg, privacy: .private)")
                }
            }
            autoReplyCancel[next.id] = nil
            autoReplyRunning.remove(next.id)
            changed()
        }
    }

    private func runTargetWithSessionFallback(
        request: Request,
        contactName: String,
        thread: ConversationThread?,
        target: (toolID: String?, binaryPath: String?, fallbackCommand: String),
        cwd: String
    ) async throws -> (body: String, sources: [SourceRef], sessionID: String?) {
        let canResumeNative = AutoReplySessionCLI.family(forToolID: target.toolID, binaryPath: target.binaryPath) != nil
            && thread?.aiSessionID != nil
            && thread?.aiTool == target.toolID
            && thread?.folderPath == cwd

        if canResumeNative, let existingSessionID = thread?.aiSessionID {
            do {
                let delta = try await core.history(
                    contactID: request.contactID, before: request.id, after: thread?.aiSessionSyncedAt
                )
                let followUpPrompt = Prompt.autoFollowUp(
                    request: request, from: contactName, projectPath: cwd, deltaHistory: delta
                )
                let inv = AutoReplySessionCLI.invocation(
                    toolID: target.toolID, binaryPath: target.binaryPath,
                    fallbackCommand: target.fallbackCommand, resumeSessionID: existingSessionID
                )
                return try await executeAutoReply(
                    requestID: request.id, threadID: request.threadID, invocation: inv,
                    cwd: cwd, prompt: followUpPrompt
                )
            } catch {
                // Do not silently retry if the owner explicitly stopped or reassigned this run.
                if autoReplyStopped.contains(request.id) || autoReplyRestart.contains(request.id) {
                    throw error
                }
                // Fallback: reset stale native session and start fresh with full thread history.
                if let tid = request.threadID {
                    try? await core.resetThreadSession(tid)
                }
            }
        }

        let fullHistory = try await core.history(contactID: request.contactID, before: request.id)
        let freshPrompt = Prompt.autoAnswer(
            request: request, from: contactName, projectPath: cwd, history: fullHistory
        )
        let freshInv = AutoReplySessionCLI.invocation(
            toolID: target.toolID, binaryPath: target.binaryPath,
            fallbackCommand: target.fallbackCommand, resumeSessionID: nil
        )
        return try await executeAutoReply(
            requestID: request.id, threadID: request.threadID, invocation: freshInv,
            cwd: cwd, prompt: freshPrompt
        )
    }

    private func executeAutoReply(
        requestID: String, threadID: String?, invocation: AutoReplyInvocation, cwd: String, prompt: String
    ) async throws -> (body: String, sources: [SourceRef], sessionID: String?) {
        var extraEnv: [String: String] = [:]
        if let threadID { extraEnv["COLLAB_THREAD_ID"] = threadID }
        if let sid = invocation.preassignedSessionID { extraEnv["COLLAB_AI_SESSION_ID"] = sid }
        extraEnv["COLLAB_AI_RESUME"] = invocation.isResume ? "1" : "0"
        let rawOutput = try await AutoReplyRunner.run(
            shell: config.autoReplyShell, command: invocation.command, cwd: cwd,
            stdin: prompt, timeout: config.autoReplyTimeout, environment: extraEnv,
            onStart: { [weak self] cancel in
                Task { await self?.registerAutoReplyCancel(requestID, cancel) }
            }
        )
        let parsed = try AutoReplySessionCLI.parseOutput(
            rawOutput, mode: invocation.outputMode, fallbackSessionID: invocation.preassignedSessionID
        )
        let (body, sources) = Prompt.parseAutoAnswer(parsed.text)
        guard !body.isEmpty else { throw AutoReplyRunner.Failure("AI 没有给出回答") }
        if !parsed.text.contains("<answer>") && body.hasPrefix("{") && AutoReplySessionCLI.isJSONObject(body) {
            throw AutoReplyRunner.Failure("AI 输出格式异常：\(String(body.prefix(300)))")
        }
        return (body, sources, parsed.sessionID)
    }

    private func registerAutoReplyCancel(_ requestID: String, _ cancel: @escaping @Sendable () -> Void) {
        if !isRunning || autoReplyStopped.contains(requestID) {
            cancel()
            return
        }
        autoReplyCancel[requestID] = cancel
    }
}

enum AutoReplyRunner {
    struct Failure: Error {
        let message: String
        let isTimeout: Bool
        let isCancelled: Bool

        init(_ m: String, isTimeout: Bool = false, isCancelled: Bool = false) {
            self.message = m
            self.isTimeout = isTimeout
            self.isCancelled = isCancelled
        }
    }

    static func createPrivateTempFile(prefix: String, suffix: String, initialData: Data? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())\(suffix)")
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw Failure("无法创建临时文件：\(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if let initialData, !initialData.isEmpty {
            try handle.write(contentsOf: initialData)
        }
        try handle.close()
        return url
    }

    private final class ProcessGroupController: @unchecked Sendable {
        let pid: pid_t
        private let lock = NSLock()
        private var _cancelled = false
        private var _timedOut = false
        private var _exited = false
        private var _terminating = false

        init(pid: pid_t) { self.pid = pid }

        var isCancelled: Bool { lock.withLock { _cancelled } }
        var isTimedOut: Bool { lock.withLock { _timedOut } }

        func markExited() {
            lock.withLock { _exited = true }
        }

        func cancel() {
            let shouldKill = lock.withLock {
                _cancelled = true
                guard !_terminating else { return false }
                _terminating = true
                return true
            }
            if shouldKill { terminateGroup() }
        }

        func timeout() {
            let shouldKill = lock.withLock {
                guard !_exited, !_terminating else { return false }
                _timedOut = true
                _terminating = true
                return true
            }
            if shouldKill { terminateGroup() }
        }

        func sweepSurvivors() {
            guard kill(-pid, 0) == 0 else { return }
            kill(-pid, SIGTERM)
            for _ in 0..<10 {
                if kill(-pid, 0) != 0 { return }
                Thread.sleep(forTimeInterval: 0.02)
            }
            if kill(-pid, 0) == 0 {
                kill(-pid, SIGKILL)
            }
        }

        private func terminateGroup() {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                kill(-pid, SIGTERM)
                for _ in 0..<40 {
                    if kill(-pid, 0) != 0 { return }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                kill(-pid, SIGKILL)
            }
        }
    }

    static func run(shell: [String], command: String, cwd: String, stdin: String, timeout: TimeInterval,
                    environment: [String: String] = [:],
                    onStart: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil) async throws -> String {
        guard let exe = shell.first, !exe.isEmpty else {
            throw Failure("未配置执行 shell")
        }
        let promptURL = try createPrivateTempFile(prefix: "mymcp-prompt", suffix: ".txt", initialData: Data(stdin.utf8))
        let outURL = try createPrivateTempFile(prefix: "mymcp-out", suffix: ".log")
        let errURL = try createPrivateTempFile(prefix: "mymcp-err", suffix: ".log")
        defer {
            try? FileManager.default.removeItem(at: promptURL)
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        let wrappedCommand: String
        if (exe as NSString).lastPathComponent == "zsh" {
            wrappedCommand = """
            [ -f ~/.zshrc ] && source ~/.zshrc >/dev/null 2>&1 </dev/null || true
            {
            \(command)
            } < "$COLLAB_PROMPT_FILE"
            """
        } else {
            wrappedCommand = """
            {
            \(command)
            } < "$COLLAB_PROMPT_FILE"
            """
        }

        let shellFlags = (exe as NSString).lastPathComponent == "zsh" ? ["-lc"] : Array(shell.dropFirst())
        let argvStrings = [exe] + shellFlags + [wrappedCommand]
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        defer { for ptr in argv { if let ptr { free(ptr) } } }

        var envMap = ProcessInfo.processInfo.environment
        for (k, v) in environment { envMap[k] = v }
        envMap["COLLAB_PROMPT_FILE"] = promptURL.path
        let envStrings = envMap.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer { for ptr in envp { if let ptr { free(ptr) } } }

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, outURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, errURL.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        let chdirErr: Int32
        if #available(macOS 26, *) {
            chdirErr = posix_spawn_file_actions_addchdir(&fileActions, cwd)
        } else {
            chdirErr = posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
        }
        guard chdirErr == 0 else {
            throw Failure("无法切换目录：\(String(cString: strerror(chdirErr)))")
        }

        var spawnAttr: posix_spawnattr_t?
        posix_spawnattr_init(&spawnAttr)
        defer { posix_spawnattr_destroy(&spawnAttr) }
        posix_spawnattr_setflags(&spawnAttr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&spawnAttr, 0)

        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, exe, &fileActions, &spawnAttr, &argv, &envp)
        guard spawnResult == 0, pid > 0 else {
            throw Failure("无法启动命令：\(String(cString: strerror(spawnResult)))")
        }

        let controller = ProcessGroupController(pid: pid)
        onStart?({
            controller.cancel()
        })
        let killer = Task.detached {
            do {
                try await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled else { return }
                controller.timeout()
            } catch {
                return
            }
        }

        let childPID = pid
        let waitStatus: Int32 = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var status: Int32 = 0
                while waitpid(childPID, &status, 0) < 0 {
                    if errno == EINTR { continue }
                    break
                }
                controller.markExited()
                continuation.resume(returning: status)
            }
        }
        killer.cancel()
        controller.sweepSurvivors()

        let stdout = (try? String(decoding: Data(contentsOf: outURL), as: UTF8.self)) ?? ""
        let stderr = (try? String(decoding: Data(contentsOf: errURL), as: UTF8.self)) ?? ""

        let exitedNormally = (waitStatus & 0x7f) == 0
        let exitCode = (waitStatus >> 8) & 0xff
        if exitedNormally && exitCode == 0 {
            return stdout
        }

        let tailLines = (stderr + "\n" + stdout)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(20)
        let fullTail = String(tailLines.joined(separator: "\n").suffix(2048))
        autoReplyLogger.error("Command failed (exit=\(exitCode), timeout=\(controller.isTimedOut), cancelled=\(controller.isCancelled)): \(fullTail, privacy: .private)")

        if controller.isTimedOut {
            throw Failure("自动回复超时（\(Int(timeout)) 秒）", isTimeout: true)
        }
        if controller.isCancelled {
            throw Failure("已停止，可切换 AI 工具后重试", isCancelled: true)
        }

        let errLines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let outLines = stdout.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let primaryTail = (errLines.isEmpty ? outLines : errLines).suffix(5).joined(separator: " | ")
        let excerpt = primaryTail.isEmpty ? "" : "：" + String(primaryTail.prefix(300))

        if exitedNormally {
            throw Failure("命令退出码 \(exitCode)\(excerpt)")
        } else {
            let sig = waitStatus & 0x7f
            throw Failure("命令异常终止（信号 \(sig)）\(excerpt)")
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
