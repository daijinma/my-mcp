import CollabCore
import Foundation

/// Owner-chosen local AI CLI that answers allowed requests by itself (design §0 "auto reply").
/// The question reaches the command only on stdin, never through the shell command line.
public enum AutoReplyPreset: String, CaseIterable, Sendable {
    case claude, codex

    public var title: String { self == .claude ? "Claude Code" : "Codex" }
    /// Read-only modes: no shell, no edits, no web.
    public var command: String {
        switch self {
        case .claude: Self.claudeCommand("claude")
        case .codex: "codex exec --sandbox read-only --skip-git-repo-check -"
        }
    }

    static func claudeCommand(_ binary: String) -> String {
        #"\#(binary) -p --allowedTools "Read,Grep,Glob" --disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch,Task""#
    }
}

/// Output wire format used by a local AI CLI invocation so AutoReply can extract both the answer text
/// and the native CLI session ID (e.g. Codex JSONL `thread_id`, agy JSON `conversation_id`, OpenCode `sessionID`).
public enum AutoReplyOutputMode: Sendable, Equatable {
    case plainText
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
            let args = #"-p \#(sessionFlag) --allowedTools "Read,Grep,Glob" --disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch,Task""#
            return AutoReplyInvocation(
                command: scopedCommand(binaryPath: binary, args: args),
                outputMode: .plainText, preassignedSessionID: sid, isResume: resuming != nil
            )
        case .codex:
            if let sid = resuming {
                let args = #"exec resume --skip-git-repo-check --json -c 'sandbox_mode="read-only"' \#(shellQuote(sid)) -"#
                return AutoReplyInvocation(
                    command: scopedCommand(binaryPath: binary, args: args),
                    outputMode: .codexJSONL, preassignedSessionID: sid, isResume: true
                )
            } else {
                let args = "exec --sandbox read-only --skip-git-repo-check --json -"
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
                let args = #"--mode plan --resume \#(shellQuote(sid)) --output-format json -p="$__collab_prompt""#
                return AutoReplyInvocation(
                    command: stdinVarCommand(binaryPath: binary, args: args),
                    outputMode: .agyJSON, preassignedSessionID: sid, isResume: true
                )
            } else {
                let args = #"--mode plan --output-format json -p="$__collab_prompt""#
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
    /// and the resolved native CLI session ID (if reported).
    public static func parseOutput(
        _ stdout: String, mode: AutoReplyOutputMode, fallbackSessionID: String?
    ) -> (text: String, sessionID: String?) {
        switch mode {
        case .plainText:
            return (stdout, fallbackSessionID)
        case .codexJSONL:
            var sessionID = fallbackSessionID
            var lastText: String?
            for line in stdout.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("{"), let obj = decodeObject(trimmed) else { continue }
                if let tid = firstString(in: obj, keys: ["thread_id", "session_id"]) {
                    sessionID = tid
                }
                if let item = obj["item"] as? [String: Any] {
                    if let text = item["text"] as? String, !text.isEmpty {
                        if (item["type"] as? String) == "agent_message" || lastText == nil {
                            lastText = text
                        }
                    } else if let content = item["content"] as? [[String: Any]] {
                        let joined = content.compactMap { $0["text"] as? String }.joined()
                        if !joined.isEmpty { lastText = joined }
                    }
                }
            }
            return (lastText ?? stdout, sessionID)
        case .agyJSON:
            var sessionID = fallbackSessionID
            var extractedText: String?
            let candidates = [stdout.trimmingCharacters(in: .whitespacesAndNewlines)]
                + stdout.split(whereSeparator: \.isNewline).reversed().map { $0.trimmingCharacters(in: .whitespaces) }
            for candidate in candidates where candidate.hasPrefix("{") {
                guard let obj = decodeObject(candidate) else { continue }
                if let sid = firstString(in: obj, keys: ["conversation_id", "conversationId", "session_id", "sessionId", "id"]) {
                    sessionID = sid
                }
                if let text = firstString(in: obj, keys: ["result", "response", "text", "output", "content", "message"]) {
                    extractedText = text
                    break
                }
            }
            return (extractedText ?? stdout, sessionID)
        case .openCodeJSONL:
            var sessionID = fallbackSessionID
            var textChunks: [String] = []
            var fallbackMessage: String?
            for line in stdout.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("{"), let obj = decodeObject(trimmed) else { continue }
                if let sid = firstString(in: obj, keys: ["sessionID", "session_id", "sessionId"]) {
                    sessionID = sid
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
            let combined = textChunks.isEmpty ? (fallbackMessage ?? stdout) : textChunks.joined()
            return (combined, sessionID)
        }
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
    public static func detectLocalTools(shell: [String] = ["/bin/zsh", "-ilc"]) -> [LocalAITool] {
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

        var tools: [LocalAITool] = []
        if let path = seen["claude"] {
            tools.append(LocalAITool(id: "claude", title: "Claude Code", binaryPath: path,
                                     command: scopedCommand(binaryPath: path, args: claudeReadOnlyArgs)))
        }
        let claudeVariants = seen.keys.filter(matchesClaudeVariant).sorted { lhs, rhs in
            let lNum = Int(lhs.dropFirst(6)) ?? 0
            let rNum = Int(rhs.dropFirst(6)) ?? 0
            return lNum != rNum ? lNum < rNum : lhs < rhs
        }
        for variant in claudeVariants {
            if let path = seen[variant] {
                tools.append(LocalAITool(id: variant, title: "Claude Code (\(variant))", binaryPath: path,
                                         command: scopedCommand(binaryPath: path, args: claudeReadOnlyArgs)))
            }
        }
        if let path = seen["codex"] {
            tools.append(LocalAITool(id: "codex", title: "Codex", binaryPath: path,
                                     command: scopedCommand(binaryPath: path, args: "exec --sandbox read-only --skip-git-repo-check -")))
        }
        if let path = seen["gemini"] {
            tools.append(LocalAITool(id: "gemini", title: "Gemini CLI", binaryPath: path,
                                     command: scopedCommand(binaryPath: path, args: #"--approval-mode plan --skip-trust -p """#)))
        }
        if let path = seen["agy"] {
            tools.append(LocalAITool(id: "agy", title: "Antigravity (agy)", binaryPath: path,
                                     command: stdinVarCommand(binaryPath: path, args: #"--mode plan -p="$__collab_prompt""#)))
        }
        if let path = seen["opencode"] {
            tools.append(LocalAITool(id: "opencode", title: "OpenCode", binaryPath: path,
                                     command: stdinVarCommand(binaryPath: path, args: #"run --pure "$__collab_prompt""#)))
        }
        return tools
    }

    private static let claudeReadOnlyArgs = #"-p --allowedTools "Read,Grep,Glob" --disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch,Task""#

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func scopedCommand(binaryPath: String, args: String) -> String {
        let binDir = (binaryPath as NSString).deletingLastPathComponent
        return "PATH=\(shellQuote(binDir)):\"$PATH\" \(shellQuote(binaryPath)) \(args)"
    }

    /// Reads stdin into `$__collab_prompt` first and closes stdin on the child CLI so flag-based CLIs (agy, opencode)
    /// receive the prompt safely without shell re-evaluation or hanging on open stdin.
    private static func stdinVarCommand(binaryPath: String, args: String) -> String {
        let binDir = (binaryPath as NSString).deletingLastPathComponent
        return #"__collab_prompt="$(cat)"; PATH="# + shellQuote(binDir) + #":"$PATH" "# + shellQuote(binaryPath) + " " + args + " </dev/null"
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
        for fallback in ["~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/.opencode/bin", "/usr/bin"] {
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
        guard !shell.isEmpty else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell[0])
        process.arguments = Array(shell.dropFirst()) + [#"printf '__COLLAB_PATH__=%s\n' "$PATH""#]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        process.standardInput = Pipe()
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }
        let data = (try? out.fileHandleForReading.readToEnd()) ?? Data()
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
    /// Scans the host machine for installed AI CLIs and caches them.
    @discardableResult
    public func refreshDetectedTools() -> [LocalAITool] {
        detectedTools = AutoReplyDiscovery.detectLocalTools(shell: config.autoReplyShell)
        changed()
        return detectedTools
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
        if let preset = AutoReplyPreset(rawValue: toolID) {
            return preset.command
        }
        if AutoReplyDiscovery.matchesClaudeVariant(toolID) {
            return AutoReplyPreset.claudeCommand(toolID)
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
    /// session seeded with thread history if resume fails or tool/folder changed.
    public func scheduleAutoReplies() {
        guard autoReplyTask == nil, isRunning else { return }
        autoReplyTask = Task { await drainAutoReplies() }
    }

    private func drainAutoReplies() async {
        defer { autoReplyTask = nil }
        while isRunning,
              let allowed = try? await core.allowedIncoming(),
              let next = allowed.first(where: { autoReplyErrors[$0.id] == nil && resolveAutoReplyTarget(for: $0) != nil }),
              let target = resolveAutoReplyTarget(for: next) {
            autoReplyRunning.insert(next.id)
            changed()
            do {
                let cwd: String
                if let folder = next.folderPath, !folder.isEmpty {
                    cwd = folder
                } else if let project = try await core.projects().first(where: { $0.name == next.project }) {
                    cwd = project.path
                } else {
                    throw AutoReplyRunner.Failure("未指定文件夹位置")
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
                    throw AutoReplyRunner.Failure("文件夹不存在：\(cwd)")
                }
                let contact = try await contact(next.contactID)
                let thread: ConversationThread? = if let tid = next.threadID { try? await core.thread(tid) } else { nil }

                let canResumeNative = AutoReplySessionCLI.family(forToolID: target.toolID, binaryPath: target.binaryPath) != nil
                    && thread?.aiSessionID != nil
                    && thread?.aiTool == target.toolID
                    && thread?.folderPath == cwd

                let result: (body: String, sources: [SourceRef], sessionID: String?)
                if canResumeNative, let existingSessionID = thread?.aiSessionID {
                    do {
                        let delta = try await core.history(
                            contactID: next.contactID, before: next.id, after: thread?.aiSessionSyncedAt
                        )
                        let followUpPrompt = Prompt.autoFollowUp(
                            request: next, from: contact.displayName, projectPath: cwd, deltaHistory: delta
                        )
                        let inv = AutoReplySessionCLI.invocation(
                            toolID: target.toolID, binaryPath: target.binaryPath,
                            fallbackCommand: target.fallbackCommand, resumeSessionID: existingSessionID
                        )
                        result = try await executeAutoReply(
                            requestID: next.id, threadID: next.threadID, invocation: inv,
                            cwd: cwd, prompt: followUpPrompt
                        )
                    } catch {
                        // Do not silently retry if the owner explicitly stopped or reassigned this run.
                        if autoReplyStopped.contains(next.id) || autoReplyRestart.contains(next.id) {
                            throw error
                        }
                        // Fallback: reset stale native session and start fresh with full thread history.
                        if let tid = next.threadID {
                            try? await core.resetThreadSession(tid)
                        }
                        let fullHistory = try await core.history(contactID: next.contactID, before: next.id)
                        let freshPrompt = Prompt.autoAnswer(
                            request: next, from: contact.displayName, projectPath: cwd, history: fullHistory
                        )
                        let freshInv = AutoReplySessionCLI.invocation(
                            toolID: target.toolID, binaryPath: target.binaryPath,
                            fallbackCommand: target.fallbackCommand, resumeSessionID: nil
                        )
                        result = try await executeAutoReply(
                            requestID: next.id, threadID: next.threadID, invocation: freshInv,
                            cwd: cwd, prompt: freshPrompt
                        )
                    }
                } else {
                    let fullHistory = try await core.history(contactID: next.contactID, before: next.id)
                    let freshPrompt = Prompt.autoAnswer(
                        request: next, from: contact.displayName, projectPath: cwd, history: fullHistory
                    )
                    let freshInv = AutoReplySessionCLI.invocation(
                        toolID: target.toolID, binaryPath: target.binaryPath,
                        fallbackCommand: target.fallbackCommand, resumeSessionID: nil
                    )
                    result = try await executeAutoReply(
                        requestID: next.id, threadID: next.threadID, invocation: freshInv,
                        cwd: cwd, prompt: freshPrompt
                    )
                }

                if let tid = next.threadID {
                    try? await core.updateThreadSession(
                        threadID: tid, folderPath: cwd, aiTool: target.toolID,
                        aiSessionID: result.sessionID, syncedAt: next.createdAt
                    )
                }
                if isRunning && !autoReplyStopped.contains(next.id) {
                    _ = try? await core.answer(requestID: next.id, body: result.body, sources: result.sources, author: .executor)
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
                    autoReplyErrors[next.id] = (error as? AutoReplyRunner.Failure)?.message ?? String(describing: error)
                }
            }
            autoReplyCancel[next.id] = nil
            autoReplyRunning.remove(next.id)
            changed()
        }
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
        let parsed = AutoReplySessionCLI.parseOutput(
            rawOutput, mode: invocation.outputMode, fallbackSessionID: invocation.preassignedSessionID
        )
        let (body, sources) = Prompt.parseAutoAnswer(parsed.text)
        guard !body.isEmpty else { throw AutoReplyRunner.Failure("AI 没有给出回答") }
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
    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    private static func terminateProcessTree(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        if pid > 0 {
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-TERM", "-P", String(pid)]
            pkill.standardOutput = FileHandle.nullDevice
            pkill.standardError = FileHandle.nullDevice
            try? pkill.run()
            pkill.waitUntilExit()
        }
        if process.isRunning {
            process.terminate()
        }
    }

    static func run(shell: [String], command: String, cwd: String, stdin: String, timeout: TimeInterval,
                    environment: [String: String] = [:],
                    onStart: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell[0])
        process.arguments = Array(shell.dropFirst()) + [command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        if !environment.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in environment { env[k] = v }
            process.environment = env
        }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { throw Failure("无法启动命令：\(error.localizedDescription)") }
        let running = process
        onStart?({
            terminateProcessTree(running)
        })
        let out = Task.detached { (try? output.fileHandleForReading.readToEnd()) ?? Data() }
        let err = Task.detached { (try? errors.fileHandleForReading.readToEnd()) ?? Data() }
        try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
        let killer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            terminateProcessTree(running)
        }
        let stdout = await out.value, stderr = await err.value
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal { throw Failure("已终止或超时（\(Int(timeout)) 秒）") }
            let errTail = String(decoding: stderr, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty }) ?? ""
            let outTail = String(decoding: stdout, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { !$0.isEmpty }) ?? ""
            let detail = errTail.isEmpty ? outTail : errTail
            throw Failure("命令退出码 \(process.terminationStatus)\(detail.isEmpty ? "" : "：" + String(detail.prefix(200)))")
        }
        return String(decoding: stdout, as: UTF8.self)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
