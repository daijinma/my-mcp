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
        case .claude: #"claude -p --allowedTools "Read,Grep,Glob" --disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch,Task""#
        case .codex: "codex exec --sandbox read-only --skip-git-repo-check -"
        }
    }
}

public struct AutoReplyState: Sendable, Equatable {
    public var command: String?
    public var running: Set<String>
    public var errors: [String: String]
}

extension NodeHost {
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
        autoReplyErrors[requestID] = nil
        scheduleAutoReplies()
        changed()
    }

    /// Answers allowed (processing) requests one at a time. Safe to call often; a second call while busy is a no-op.
    /// ponytail: serial runs; revoke does not kill a running command yet (its late answer is rejected by the state machine).
    public func scheduleAutoReplies() {
        guard autoReplyTask == nil, autoReplyCommand != nil, isRunning else { return }
        autoReplyTask = Task { await drainAutoReplies() }
    }

    private func drainAutoReplies() async {
        defer { autoReplyTask = nil }
        while let command = autoReplyCommand, isRunning,
              let next = try? await core.allowedIncoming().first(where: { autoReplyErrors[$0.id] == nil }) {
            autoReplyRunning.insert(next.id)
            changed()
            do {
                let project = try await core.projects().first { $0.name == next.project }
                guard let project else { throw CollabError.outOfScope }
                let contact = try await contact(next.contactID)
                let history = try await core.history(contactID: next.contactID, project: next.project, before: next.id)
                let prompt = Prompt.autoAnswer(request: next, from: contact.name, projectPath: project.path, history: history)
                let output = try await AutoReplyRunner.run(shell: config.autoReplyShell, command: command, cwd: project.path,
                                                           stdin: prompt, timeout: config.autoReplyTimeout)
                let (body, sources) = Prompt.parseAutoAnswer(output)
                guard !body.isEmpty else { throw AutoReplyRunner.Failure("AI 没有给出回答") }
                _ = try? await core.answer(requestID: next.id, body: body, sources: sources, author: .executor)
            } catch {
                autoReplyErrors[next.id] = (error as? AutoReplyRunner.Failure)?.message ?? String(describing: error)
            }
            autoReplyRunning.remove(next.id)
            changed()
        }
    }
}

enum AutoReplyRunner {
    struct Failure: Error { let message: String; init(_ m: String) { message = m } }

    static func run(shell: [String], command: String, cwd: String, stdin: String, timeout: TimeInterval) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell[0])
        process.arguments = Array(shell.dropFirst()) + [command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { throw Failure("无法启动命令：\(error.localizedDescription)") }
        let out = Task.detached { (try? output.fileHandleForReading.readToEnd()) ?? Data() }
        let err = Task.detached { (try? errors.fileHandleForReading.readToEnd()) ?? Data() }
        try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
        let running = process
        let killer = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            if running.isRunning { running.terminate() }
        }
        let stdout = await out.value, stderr = await err.value
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal { throw Failure("超时（\(Int(timeout)) 秒）或被终止") }
            let tail = String(decoding: stderr, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
            throw Failure("命令退出码 \(process.terminationStatus)\(tail.isEmpty ? "" : "：" + String(tail.prefix(200)))")
        }
        return String(decoding: stdout, as: UTF8.self)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
