import CollabCore
import Foundation
import Hummingbird
import HTTPTypes
import HummingbirdTLS
import OSLog

private let peerLogger = Logger(subsystem: "MyMCP", category: "HTTPServer")

private struct ConnectionContext: RequestContext {
    var coreContext: CoreRequestContextStorage
    let ip: String?
    init(source: Source) {
        coreContext = .init(source: source)
        ip = source.channel.remoteAddress?.ipAddress
    }
}

extension NodeHost {
    func listen(local: Bool, port: Int) async throws -> (port: Int, task: Task<Void, Never>) {
        let ready = AsyncThrowingStream<Int, Error>.makeStream()
        let responder = CallbackResponder<ConnectionContext> { request, context in
            await self.respond(request, local: local, ip: context.ip)
        }
        let app = try Application(responder: responder,
            server: local ? .http1() : .tls(tlsConfiguration: identity.tls),
            configuration: .init(address: .hostname(local ? "127.0.0.1" : config.bindHost, port: port)),
            onServerRunning: { channel in
                if let port = channel.localAddress?.port { ready.continuation.yield(port) }
                ready.continuation.finish()
            })
        let task = Task {
            do { try await app.run(); ready.continuation.finish() }
            catch { ready.continuation.finish(throwing: error) }
        }
        var iterator = ready.stream.makeAsyncIterator()
        do {
            guard let bound = try await iterator.next() else { throw CollabError.peerUnreachable }
            return (bound, task)
        } catch {
            task.cancel()
            await task.value
            throw error
        }
    }

    private func respond(_ request: Hummingbird.Request, local: Bool, ip: String?) async -> Response {
        do {
            guard local || LAN.allows(ip ?? "", ranges: config.allowedRanges) else { throw HTTPError(.forbidden) }
            let limit = 256 * 1024
            if let length = request.headers[.contentLength].flatMap(Int.init), length > limit { throw HTTPError(.contentTooLarge) }
            let data: Data
            do { data = try await Data(request.body.collect(upTo: limit).readableBytesView) }
            catch { throw HTTPError(.contentTooLarge) }
            let header = request.headers[.authorization]
            let token = header.flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
            let path = request.uri.path.split(separator: "/").map(String.init)
            if local {
                guard let localToken, token == localToken else { throw HTTPError(.unauthorized) }
                return try await localRoute(request, path: path, data: data)
            }
            guard path.first == "v1" else { throw HTTPError(.notFound) }
            return try await peerRoute(request, path: Array(path.dropFirst()), token: token, data: data, ip: ip ?? "")
        } catch {
            let failure: HTTPError
            switch error {
            case let e as HTTPError: failure = e
            case is DecodingError: failure = HTTPError(.badRequest)
            case CollabError.notPaired: failure = HTTPError(.unauthorized)
            case CollabError.notFound: failure = HTTPError(.notFound)
            case CollabError.outOfScope: failure = HTTPError(.forbidden)
            case CollabError.payloadTooLarge: failure = HTTPError(.contentTooLarge)
            case CollabError.rateLimited: failure = HTTPError(.tooManyRequests)
            case CollabError.peerUnreachable: failure = HTTPError(.serviceUnavailable)
            case is CollabError: failure = HTTPError(.conflict)
            default: failure = HTTPError(.internalServerError)
            }
            let message: String = switch error {
            case CollabError.outOfScope: "Project not found or not shared by this friend."
            case CollabError.notPaired: "Not a friend (or the friendship is not accepted yet)."
            case CollabError.notFound: "Not found."
            case CollabError.rateLimited: "Too many open requests; try again later."
            case CollabError.payloadTooLarge: "Question too long."
            case CollabError.peerUnreachable: "Friend is offline or unreachable."
            default: failure.status.reasonPhrase
            }
            return (try? json(LocalAPI.ErrorBody(error: message), status: failure.status)) ?? Response(status: failure.status)
        }
    }

    private func peerRoute(_ request: Hummingbird.Request, path: [String], token: String?, data: Data, ip: String) async throws -> Response {
        let method = request.method
        if method == .get, path == ["health"] {
            return try json(["name": config.name, "fingerprint": fingerprint, "version": "1.1"])
        }
        if method == .post, path == ["friend-requests"] {
            let cutoff = Date() - 60
            attempts = attempts.compactMapValues { value in
                let recent = value.filter { $0 > cutoff }
                return recent.isEmpty ? nil : recent
            }
            guard attempts[ip, default: []].count < 10 else { throw CollabError.rateLimited }
            attempts[ip, default: []].append(Date())
            let offer = try LocalAPI.decoder.decode(FriendOffer.self, from: data)
            guard FriendLink.validFingerprint(offer.fingerprint), offer.fingerprint.lowercased() != fingerprint,
                  !offer.name.isEmpty, !offer.token.isEmpty, PeerClient.endpoint(offer.address) != nil else { throw HTTPError(.badRequest) }
            let peer = try await core.receiveFriendRequest(name: offer.name, address: offer.address, fingerprint: offer.fingerprint.lowercased()) { [secrets] peer in
                let key = "peer-token." + peer.id
                let existing = try secrets.string(key)
                guard peer.status == .pending || peer.status == .active, existing == offer.token || (existing == nil && peer.status == .pending)
                else { throw HTTPError(.conflict) }
                if existing == nil { try secrets.put(key, offer.token) }
            }
            noteContact(peer.nodeID)
            return try json(Ticket(id: peer.id))
        }
        if method == .get, path.count == 2, path[0] == "friend-requests" {
            let c = try await contact(path[1])
            switch c.status {
            case .pending: return try json(FriendStatus(status: "pending", token: nil))
            case .active:
                let key = "deliver-token." + c.id
                let token = try secrets.string(key)
                let response = try json(FriendStatus(status: "accepted", token: token))
                if token != nil { try secrets.delete(key) }
                return response
            default: throw CollabError.notFound
            }
        }
        guard let token, let peer = try await core.authenticate(token: token) else { throw HTTPError(.unauthorized) }
        let reported = request.headers[HTTPField.Name(PeerClient.addressHeader)!].flatMap { PeerClient.endpoint($0) != nil ? $0 : nil }
        try await core.updatePeer(peer.id, address: reported != peer.address ? reported : nil, directory: nil, seenAt: Date())
        if method == .get, path == ["directory"] {
            return try await json(core.projects().filter(\.exposed).map { DirectoryEntry(name: $0.name, description: $0.description) })
        }
        if method == .post, path == ["requests"] {
            let body = try LocalAPI.decoder.decode(Submission.self, from: data)
            guard !body.clientRequestId.isEmpty else { throw HTTPError(.badRequest) }
            var q = try await core.receive(contactID: peer.id, sessionID: body.sessionId, project: body.project,
                                           question: body.question, clientRequestID: body.clientRequestId,
                                           newTopic: body.newTopic == true,
                                           threadID: body.threadId, threadTitle: body.threadTitle)
            if q.status == .awaitingApproval {
                let boundThread: ConversationThread? = if let tid = q.threadID { try? await core.thread(tid) } else { nil }
                let threadAutoApprove: Bool
                if replyDefaults.autoApproveThreadFollowUps,
                   let tid = q.threadID, !tid.isEmpty,
                   let threadFolder = boundThread?.folderPath, !threadFolder.isEmpty,
                   let threadTool = boundThread?.aiTool, !threadTool.isEmpty, threadTool != "manual" {
                    threadAutoApprove = (try? await core.hasApprovedIncoming(contactID: peer.id, threadID: tid)) == true
                } else {
                    threadAutoApprove = false
                }
                if replyDefaults.allowsAutoProcess() || threadAutoApprove {
                    let candidates = [boundThread?.aiTool, replyDefaults.toolID]
                        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0 != "manual" }
                    let chosenTool = candidates.first(where: { command(forToolID: $0) != nil })
                        ?? (replyDefaults.toolID != "manual" ? detectedTools.first?.id : nil)
                    if let toolID = chosenTool,
                       let resolvedFolder = try? await resolveFolder(for: q, thread: boundThread) {
                        do {
                            q = try await core.decide(requestID: q.id, .allowOnce, channel: .gui,
                                                      folderPath: resolvedFolder, aiTool: toolID)
                        } catch {
                            peerLogger.error("Auto-approve decide failed for \(q.id, privacy: .private): \(String(describing: error), privacy: .private)")
                        }
                    }
                }
            }
            if q.status == .processing { scheduleAutoReplies() }
            return try json(PeerStatus(q))
        }
        if path.count == 2 {
            let id = path[1]
            switch (method, path[0]) {
            case (.get, "requests"):
                let (q, reply) = try await core.fetch(requestID: id, by: peer.id)
                return try json(PeerStatus(q, reply))
            case (.delete, "requests"):
                let (q, reply) = try await core.fetch(requestID: id, by: peer.id)
                if q.status.isTerminal { return try json(PeerStatus(q, reply)) }
                let cancelled = try await core.cancel(requestID: id, by: peer.id)
                cancelAutoReplies(for: [id])
                return try json(PeerStatus(cancelled))
            case (.delete, "sessions"):
                try await core.endSession(contactID: peer.id, sessionID: id)
                return try json([String: String]())
            default: break
            }
        }
        throw HTTPError(.notFound)
    }

    private func localRoute(_ request: Hummingbird.Request, path: [String], data: Data) async throws -> Response {
        switch (request.method, path.first) {
        case (.get, "status") where path.count == 1:
            let pending = try await core.requests(direction: .incoming, status: nil).filter {
                [.awaitingApproval, .held, .draftReady].contains($0.status)
            }
            return try json(LocalAPI.Status(name: config.name, online: isRunning, address: address, fingerprint: fingerprint, pendingApprovals: pending.count))
        case (.get, "contacts") where path.count == 1:
            return try await json(core.contacts().filter { $0.status == .active }.map {
                LocalAPI.ContactInfo(
                    id: $0.id, name: $0.displayName, lastSeenAt: $0.lastSeenAt, projects: $0.directory,
                    originalName: ($0.alias?.isEmpty == false && $0.displayName != $0.name) ? $0.name : nil
                )
            })
        case (.get, "threads") where path.count == 1:
            let contactFilter = request.uri.queryParameters["contact"].map(String.init)
            let includeArchivedRaw = request.uri.queryParameters["include_archived"].map(String.init)?.lowercased()
            let includeArchived = includeArchivedRaw == "1" || includeArchivedRaw == "true"
            let contacts = try await core.contacts().filter { $0.status == .active }
            let contactsByID = Dictionary(uniqueKeysWithValues: contacts.map { ($0.id, $0) })
            let allThreads = try await core.threads(includeArchived: includeArchived)
            let allRequests = try await core.requests(direction: nil, status: nil)
            var result: [LocalAPI.ThreadInfo] = []
            for thread in allThreads {
                guard let peer = contactsByID[thread.contactID] else { continue }
                if let contactFilter, !contactFilter.isEmpty,
                   peer.id != contactFilter,
                   peer.displayName.caseInsensitiveCompare(contactFilter) != .orderedSame,
                   peer.name.caseInsensitiveCompare(contactFilter) != .orderedSame {
                    continue
                }
                result.append(try await threadInfo(thread, contactName: peer.displayName, allRequests: allRequests))
            }
            return try json(result)
        case (.get, "threads") where path.count == 2:
            let thread = try await core.thread(path[1])
            let peer = try await contact(thread.contactID)
            let allRequests = try await core.requests(direction: nil, status: nil)
            let threadReqs = allRequests
                .filter { $0.contactID == thread.contactID && $0.threadID == thread.id }
                .sorted { lhs, rhs in
                    if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                    return lhs.id < rhs.id
                }
            var messages: [LocalAPI.ThreadMessage] = []
            for r in threadReqs {
                let reply = try await core.outgoingReply(r.id)
                messages.append(.init(
                    id: r.id, direction: r.direction, project: r.project, question: r.question,
                    status: r.status, answer: reply?.body, sources: reply?.sources.map(\.formatted),
                    createdAt: r.createdAt
                ))
            }
            let summary = try await threadInfo(thread, contactName: peer.displayName, allRequests: allRequests)
            return try json(LocalAPI.ThreadDetail(thread: summary, messages: messages))
        case (.post, "ask") where path.count == 1:
            let body = try LocalAPI.decoder.decode(LocalAPI.AskBody.self, from: data)
            let contacts = try await core.contacts().filter { $0.status == .active }
            let matchingByDisplay = contacts.filter { $0.displayName.caseInsensitiveCompare(body.contact) == .orderedSame }
            let matchingByName = contacts.filter { $0.name.caseInsensitiveCompare(body.contact) == .orderedSame }
            let resolvedPeer = contacts.first(where: { $0.id == body.contact })
                ?? (matchingByDisplay.count == 1 ? matchingByDisplay[0] : nil)
                ?? (matchingByName.count == 1 ? matchingByName[0] : nil)
            guard let peer = resolvedPeer else {
                throw CollabError.notFound
            }
            let q = try await ask(contactID: peer.id, sessionID: body.sessionId, project: body.project, question: body.question,
                                  threadID: body.threadId, threadTitle: body.threadTitle)
            return try await json(info(q))
        case (.get, "requests") where path.count == 2:
            var q = try await core.request(path[1])
            guard q.direction == .outgoing else { throw CollabError.notFound }
            let wait = request.uri.queryParameters["wait"].flatMap { Double($0) } ?? 0
            guard wait.isFinite else { throw HTTPError(.badRequest) }
            let end = ContinuousClock.now + .seconds(min(120, max(0, wait)))
            while !q.status.isTerminal, isRunning, ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
                q = try await core.request(q.id)
            }
            return try await json(info(q))
        case (.post, "requests") where path.count == 3 && path.last == "cancel":
            return try await json(info(cancelOutgoing(path[1])))
        case (.get, "outgoing") where path.count == 1:
            let contactFilter = request.uri.queryParameters["contact"].map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let contacts = try await core.contacts()
            let contactsByID = Dictionary(uniqueKeysWithValues: contacts.map { ($0.id, $0) })
            let allOutgoing = try await core.requests(direction: .outgoing, status: nil)
            let filtered: [CollabCore.Request]
            if let contactFilter, !contactFilter.isEmpty {
                filtered = allOutgoing.filter { q in
                    guard let peer = contactsByID[q.contactID] else { return false }
                    return peer.id == contactFilter
                        || peer.displayName.caseInsensitiveCompare(contactFilter) == .orderedSame
                        || peer.name.caseInsensitiveCompare(contactFilter) == .orderedSame
                }
            } else {
                filtered = allOutgoing
            }
            var items: [LocalAPI.RequestInfo] = []
            for q in filtered.prefix(50) {
                if let item = try? await info(q) { items.append(item) }
            }
            return try json(items)
        case (.get, "incoming") where path.count == 1:
            let contacts = try await core.contacts()
            var items: [LocalAPI.IncomingItem] = []
            for q in try await core.allowedIncoming() {
                guard let c = contacts.first(where: { $0.id == q.contactID && $0.status == .active }) else { continue }
                let thread: ConversationThread? = if let tid = q.threadID { try? await core.thread(tid) } else { nil }
                guard let projectPath = try? await resolveFolder(for: q, thread: thread) else { continue }
                let history = try await core.history(contactID: q.contactID, before: q.id)
                let threadTitle = thread?.title
                items.append(.init(id: q.id, from: c.displayName, project: q.project, projectPath: projectPath, question: q.question,
                                   history: history.isEmpty ? nil : history,
                                   threadId: q.threadID, threadTitle: threadTitle?.isEmpty == false ? threadTitle : nil))
            }
            return try json(items)
        case (.post, "incoming") where path.count == 3 && path.last == "reply":
            let body = try LocalAPI.decoder.decode(LocalAPI.ReplyBody.self, from: data)
            let sources = try body.sources.map {
                guard let ref = SourceRef(parsing: $0), ref.startLine >= 1, ref.endLine >= ref.startLine else { throw HTTPError(.badRequest) }
                return ref
            }
            let q = try await core.answer(requestID: path[1], body: body.answer, sources: sources, author: .executor)
            return try await json(info(q))
        default: throw HTTPError(.notFound)
        }
    }

    private func info(_ q: CollabCore.Request) async throws -> LocalAPI.RequestInfo {
        let name = try await contact(q.contactID).displayName
        let reply = try await core.outgoingReply(q.id)
        return .init(id: q.id, status: q.status, contact: name, project: q.project, question: q.question,
                     answer: reply?.body, sources: reply?.sources.map(\.formatted), threadId: q.threadID)
    }

    private func threadInfo(_ thread: ConversationThread, contactName: String,
                            allRequests: [CollabCore.Request]) async throws -> LocalAPI.ThreadInfo {
        let matching = allRequests.filter { $0.contactID == thread.contactID && $0.threadID == thread.id }
        let latest = matching.first // allRequests is newest first
        let lastAnswer: String? = if let latest { try await core.outgoingReply(latest.id)?.body } else { nil }
        return LocalAPI.ThreadInfo(
            id: thread.id, contact: contactName, contactId: thread.contactID,
            title: thread.title.isEmpty ? (latest.map { String($0.question.prefix(28)) } ?? "新话题") : thread.title,
            project: thread.project, status: thread.status, aiTool: thread.aiTool,
            hasAiSession: thread.aiSessionID != nil, messageCount: matching.count,
            lastQuestion: latest?.question, lastAnswer: lastAnswer,
            createdAt: thread.createdAt, updatedAt: thread.updatedAt
        )
    }
}

private func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
    let data = try LocalAPI.encoder.encode(value)
    return Response(status: status, headers: [.contentType: "application/json"], body: .init(byteBuffer: .init(bytes: data)))
}

func writeConfig(_ config: LocalAPI.LocalConfig, dir: URL) throws {
    let tmp = dir.appendingPathComponent(".local-" + UUID().uuidString)
    let data = try LocalAPI.encoder.encode(config)
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { unlink(tmp.path) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.close()
    guard rename(tmp.path, dir.appendingPathComponent(LocalAPI.configFile).path) == 0 else {
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
}
