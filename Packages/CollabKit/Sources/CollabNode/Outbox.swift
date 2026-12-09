import CollabCore
import Foundation

extension NodeHost {
    func runLoop() async {
        // ponytail: replace the fixed interval with per-request exponential backoff for large outboxes.
        while !Task.isCancelled {
            do {
                _ = try await core.expireDue()
                scheduleAutoReplies()
                for peer in try await core.contacts() {
                    try Task.checkCancellation()
                    if peer.status == .requested {
                        try? await serialized("friend." + peer.nodeID) { try await self.pollFriend(peer) }
                    }
                    if peer.status == .active { try? await refresh(peer) }
                }
                for request in try await core.requests(direction: .outgoing, status: nil) where !request.status.isTerminal {
                    try Task.checkCancellation()
                    try? await sync(request.id)
                }
            } catch {}
            try? await Task.sleep(for: .seconds(max(0.05, config.pollInterval)))
        }
    }

    private func pollFriend(_ peer: Contact) async throws {
        if try secrets.string("ticket." + peer.id) == nil { try await submitOffer(peer) }
        guard let ticket = try secrets.string("ticket." + peer.id) else { return }
        let response: FriendStatus
        do {
            response = try await PeerClient.call(FriendStatus.self, peer: peer, path: "/v1/friend-requests/" + ticket)
        } catch CollabError.notFound {
            try await rejectFriend(peer.id)
            return
        }
        guard response.status == "accepted" else { return }
        if let token = response.token { try secrets.put("peer-token." + peer.id, token) }
        guard try secrets.string("peer-token." + peer.id) != nil else { return }
        try await core.markFriendActive(peer.id)
        try secrets.delete("ticket." + peer.id)
    }

    func refresh(_ peer: Contact, force: Bool = false) async throws {
        guard force || lastRefresh[peer.id].map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        let directory = try await call([DirectoryEntry].self, peer, path: "/v1/directory")
        try await core.updatePeer(peer.id, address: nil, directory: directory, seenAt: Date())
        lastRefresh[peer.id] = Date()
    }

    func serialized(_ id: String, _ action: @escaping @Sendable () async throws -> Void) async throws {
        while let previous = operations[id] { _ = await previous.result }
        let task = Task {
            defer { operations[id] = nil }
            try Task.checkCancellation()
            try await action()
        }
        operations[id] = task
        try await task.value
    }

    func sync(_ id: String) async throws {
        try await serialized(id) { try await self.deliver(id) }
    }

    private func deliver(_ id: String) async throws {
        let request = try await core.request(id)
        guard !request.status.isTerminal else { return }
        let peer = try await contact(request.contactID)
        do {
            if let remote = request.remoteID {
                let state = try await call(PeerStatus.self, peer, path: "/v1/requests/" + remote)
                guard state.id == remote, state.status != .queued else { throw CollabError.peerUnreachable }
                if state.status != request.status {
                    try await core.updateOutgoing(id, status: state.status, reply: state.reply?.reply(for: id))
                }
            } else {
                let threadTitle: String?
                if let tid = request.threadID, let thread = try? await core.thread(tid), !thread.title.isEmpty {
                    threadTitle = thread.title
                } else {
                    threadTitle = nil
                }
                let body = Submission(clientRequestId: id, sessionId: request.sessionID, project: request.project,
                                      question: request.question, newTopic: request.newTopic,
                                      threadId: request.threadID, threadTitle: threadTitle)
                let state = try await call(PeerStatus.self, peer, path: "/v1/requests", method: "POST", body: LocalAPI.encoder.encode(body))
                // A retried submission may already be terminal. Fetch its reply before committing sent.
                if state.status == .sent {
                    let sent = try await call(PeerStatus.self, peer, path: "/v1/requests/" + state.id)
                    guard let reply = sent.reply else { throw CollabError.peerUnreachable }
                    try await core.markSubmitted(id, remoteID: state.id, status: .sent, reply: reply.reply(for: id))
                } else {
                    try await core.markSubmitted(id, remoteID: state.id, status: state.status)
                }
            }
        } catch let error as CollabError where [.outOfScope, .payloadTooLarge, .notFound].contains(error) {
            try await core.updateOutgoing(id, status: .failed, reply: nil)
        }
    }

    func cancel(id: String) async throws {
        let request = try await core.request(id)
        guard request.direction == .outgoing else { throw CollabError.notFound }
        guard !request.status.isTerminal else { return }
        if let remote = request.remoteID {
            let peer = try await contact(request.contactID)
            let state = try await call(PeerStatus.self, peer, path: "/v1/requests/" + remote, method: "DELETE")
            try await core.updateOutgoing(id, status: state.status, reply: state.reply?.reply(for: id))
        } else {
            try await core.updateOutgoing(id, status: .cancelled, reply: nil)
        }
    }

    private func call<T: Decodable & Sendable>(_ type: T.Type, _ peer: Contact, path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        guard let token = try secrets.string("peer-token." + peer.id) else { throw CollabError.notPaired }
        return try await PeerClient.call(type, peer: peer, path: path, method: method, token: token, body: body,
                                         selfAddress: address)
    }
}
