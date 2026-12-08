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

    func resolveAutoReplyCommand(for request: Request) -> String? {
        if let aiTool = request.aiTool, !aiTool.isEmpty {
            if aiTool == "manual" { return nil }
            return command(forToolID: aiTool)
        }
        return autoReplyCommand
    }

    /// Answers allowed (processing) requests one at a time. Safe to call often; a second call while busy is a no-op.
    /// ponytail: serial runs; revoke does not kill a running command yet (its late answer is rejected by the state machine).
    public func scheduleAutoReplies() {
        guard autoReplyTask == nil, isRunning else { return }
        autoReplyTask = Task { await drainAutoReplies() }
    }

    private func drainAutoReplies() async {
        defer { autoReplyTask = nil }
        while isRunning,
              let allowed = try? await core.allowedIncoming(),
              let next = allowed.first(where: { autoReplyErrors[$0.id] == nil && resolveAutoReplyCommand(for: $0) != nil }),
              let command = resolveAutoReplyCommand(for: next) {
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
                let history = try await core.history(contactID: next.contactID, project: next.project, before: next.id)
                let prompt = Prompt.autoAnswer(request: next, from: contact.name, projectPath: cwd, history: history)
                let output = try await AutoReplyRunner.run(
                    shell: config.autoReplyShell, command: command, cwd: cwd,
                    stdin: prompt, timeout: config.autoReplyTimeout,
                    onStart: { [weak self] cancel in
                        Task { await self?.registerAutoReplyCancel(next.id, cancel) }
                    }
                )
                let (body, sources) = Prompt.parseAutoAnswer(output)
                guard !body.isEmpty else { throw AutoReplyRunner.Failure("AI 没有给出回答") }
                _ = try? await core.answer(requestID: next.id, body: body, sources: sources, author: .executor)
            } catch {
                if autoReplyRestart.remove(next.id) != nil {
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

    private func registerAutoReplyCancel(_ requestID: String, _ cancel: @escaping @Sendable () -> Void) {
        autoReplyCancel[requestID] = cancel
    }
}

enum AutoReplyRunner {
    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    static func run(shell: [String], command: String, cwd: String, stdin: String, timeout: TimeInterval,
                    onStart: (@Sendable (@escaping @Sendable () -> Void) -> Void)? = nil) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell[0])
        process.arguments = Array(shell.dropFirst()) + [command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { throw Failure("无法启动命令：\(error.localizedDescription)") }
        let running = process
        onStart?({
            if running.isRunning { running.terminate() }
        })
        let out = Task.detached { (try? output.fileHandleForReading.readToEnd()) ?? Data() }
        let err = Task.detached { (try? errors.fileHandleForReading.readToEnd()) ?? Data() }
        try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
        let killer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            if running.isRunning { running.terminate() }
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
