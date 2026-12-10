import Foundation

enum AnswerInput: Equatable {
    case literal(String)
    case file(String)
    case stdin

    func read() throws -> String {
        switch self {
        case let .literal(answer):
            return answer
        case let .file(path):
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard let answer = try? String(contentsOf: url, encoding: .utf8) else {
                throw CLIError.usage("Could not read the answer file as UTF-8.")
            }
            return answer
        case .stdin:
            let data = try FileHandle.standardInput.readToEnd() ?? Data()
            guard let answer = String(data: data, encoding: .utf8) else {
                throw CLIError.usage("The answer on stdin must be UTF-8.")
            }
            return answer
        }
    }
}

enum Command: Equatable {
    case status
    case contacts
    case threads(contact: String?)
    case thread(String)
    case ask(String, String, String, session: String?, wait: Int?, thread: String? = nil, title: String? = nil)
    case get(String, wait: Int?)
    case cancel(String)
    case incoming
    case outgoing(contact: String? = nil)
    case reply(String, answer: AnswerInput, sources: [String])
    case mcp
}

struct Arguments {
    static let usage = """
        Usage: collab [--data-dir DIR] COMMAND
          status | contacts | incoming
          outgoing [--contact NAME]
          threads [--contact NAME]
          thread <thread-id>
          ask <contact> [<project>] "<question>" [--thread ID] [--title TEXT] [--session ID] [--wait SEC]
          get <request-id> [--wait SEC]
          cancel <request-id>
          reply <request-id> (--answer "<md>" | --answer-file PATH) [--source path:a-b]...
          mcp
        Use --json for raw output. Use --answer - to read the reply from stdin.
        """

    let command: Command
    let json: Bool
    let dataDirectory: URL

    init(_ arguments: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        var words: [String] = []
        var options: [String: [String]] = [:]
        var parseOptions = true
        var iterator = arguments.makeIterator()

        while let word = iterator.next() {
            if parseOptions && word == "--" {
                parseOptions = false
                continue
            }
            guard parseOptions && word.hasPrefix("--") else {
                words.append(word)
                continue
            }
            guard word == "--source" || options[word] == nil else {
                throw CLIError.usage("Duplicate option \(word).")
            }
            switch word {
            case "--json":
                options[word] = []
            case "--data-dir", "--session", "--wait", "--answer", "--answer-file", "--source", "--thread", "--title", "--contact":
                guard let value = iterator.next(), !value.hasPrefix("--") else {
                    throw CLIError.usage("Missing value for \(word).")
                }
                options[word, default: []].append(value)
            default:
                throw CLIError.usage("Unknown option \(word).")
            }
        }

        let path = options.removeValue(forKey: "--data-dir")?.first
            ?? environment["COLLAB_DATA_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "~/Library/Application Support/CollabInbox"
        guard !path.isEmpty else { throw CLIError.usage("The data directory must be nonempty.") }
        dataDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        json = options.removeValue(forKey: "--json") != nil

        var wait: Int?
        if let value = options["--wait"]?.first {
            guard let seconds = Int(value), (0...120).contains(seconds) else {
                throw CLIError.usage("--wait must be an integer from 0 to 120.")
            }
            wait = seconds
        }

        let operands = Array(words.dropFirst())
        let name = words.first ?? ""
        let allowed: Set<String>
        switch (name, operands.count) {
        case ("status", 0):
            command = .status
            allowed = []
        case ("contacts", 0):
            command = .contacts
            allowed = []
        case ("threads", 0):
            let contact = options["--contact"]?.first
            guard contact != "" else { throw CLIError.usage("The contact filter must be nonempty.") }
            command = .threads(contact: contact)
            allowed = ["--contact"]
        case ("thread", 1):
            command = .thread(operands[0])
            allowed = []
        case ("ask", 2), ("ask", 3):
            let session = options["--session"]?.first
            guard session != "" else { throw CLIError.usage("The session ID must be nonempty.") }
            let thread = options["--thread"]?.first
            guard thread != "" else { throw CLIError.usage("The thread ID must be nonempty.") }
            let title = options["--title"]?.first
            let project = operands.count == 3 ? operands[1] : ""
            let question = operands.count == 3 ? operands[2] : operands[1]
            command = .ask(operands[0], project, question, session: session, wait: wait, thread: thread, title: title)
            allowed = ["--session", "--wait", "--thread", "--title"]
        case ("get", 1):
            command = .get(operands[0], wait: wait)
            allowed = ["--wait"]
        case ("cancel", 1):
            command = .cancel(operands[0])
            allowed = []
        case ("incoming", 0):
            command = .incoming
            allowed = []
        case ("outgoing", 0):
            let contact = options["--contact"]?.first
            guard contact != "" else { throw CLIError.usage("The contact filter must be nonempty.") }
            command = .outgoing(contact: contact)
            allowed = ["--contact"]
        case ("reply", 1):
            let answer: AnswerInput
            switch (options["--answer"]?.first, options["--answer-file"]?.first) {
            case (let text?, nil):
                answer = text == "-" ? .stdin : .literal(text)
            case (nil, let file?) where !file.isEmpty:
                answer = .file(file)
            default:
                throw CLIError.usage("Specify one of --answer or --answer-file.")
            }
            command = .reply(operands[0], answer: answer, sources: options["--source"] ?? [])
            allowed = ["--answer", "--answer-file", "--source"]
        case ("mcp", 0) where !json:
            command = .mcp
            allowed = []
        default:
            throw CLIError.usage("Invalid command or arguments.")
        }
        if let invalid = options.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw CLIError.usage("Option \(invalid) is invalid for \(name).")
        }
    }
}
