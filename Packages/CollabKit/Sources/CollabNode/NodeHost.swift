import CollabCore
import Foundation
import Security

/// Keychain in the app, memory in tests. Keys are namespaced by the Node (`tls.key`, `peer-token.<contactID>`, ...).
public protocol SecretStore: Sendable {
    func get(_ key: String) throws -> Data?
    func set(_ key: String, _ value: Data) throws
    func delete(_ key: String) throws
}

/// Generic-password items under `service` (one service per data dir, so two test nodes do not collide).
public final class KeychainSecretStore: SecretStore {
    public let service: String
    public init(service: String) { self.service = service }
    public func get(_ key: String) throws -> Data? {
        var item = query(key)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }
    public func set(_ key: String, _ value: Data) throws {
        let item = query(key)
        let attributes: [String: Any] = [kSecValueData as String: value, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let added = SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
            if added == errSecDuplicateItem { try check(SecItemUpdate(item as CFDictionary, attributes as CFDictionary)) }
            else { try check(added) }
        } else { try check(status) }
    }
    public func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func get(_ key: String) throws -> Data? { lock.withLock { items[key] } }
    public func set(_ key: String, _ value: Data) throws { lock.withLock { items[key] = value } }
    public func delete(_ key: String) throws { _ = lock.withLock { items.removeValue(forKey: key) } }
}

public struct NodeConfig: Sendable {
    public var dataDir: URL
    public var name: String                         // shown to friends
    public var peerPort: Int = 7443                 // 0 = pick a free port (tests)
    public var bindHost: String = "0.0.0.0"
    /// Override the primary LAN address used in links and pairing offers.
    public var advertisedHost: String?
    /// Shell used for the auto-reply command. Default = the owner's login zsh (with ~/.zshrc sourced non-interactively
    /// in AutoReplyRunner), so the command sees PATH and env without interactive tty/stdin interference. Tests use /bin/sh.
    public var autoReplyShell = ["/bin/zsh", "-lc"]
    public var autoReplyTimeout: TimeInterval = 300
    /// CIDR list; empty = RFC 1918 + link-local + loopback. Requests from other source IPs get 403.
    public var allowedRanges: [String] = []
    public var advertise = true                     // Bonjour advertise + browse
    public var pollInterval: TimeInterval = 15      // outbox delivery / reply polling
    public var core = CoreConfig()
    public init(dataDir: URL, name: String) { self.dataDir = dataDir; self.name = name }
}

/// A node found on the LAN through Bonjour that is not yet a friend.
public struct NearbyNode: Codable, Equatable, Hashable, Sendable {
    public var name: String; public var address: String; public var fingerprint: String
    public init(name: String, address: String, fingerprint: String) { self.name = name; self.address = address; self.fingerprint = fingerprint }
}

/// `collabinbox://add?addr=10.0.3.7:7443&fp=<hex>&name=Alice`
public struct FriendLink: Equatable, Sendable {
    public var name: String; public var address: String; public var fingerprint: String
    public init(name: String, address: String, fingerprint: String) { self.name = name; self.address = address; self.fingerprint = fingerprint }
    static func validFingerprint(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }
    public init?(url: String) {
        guard let c = URLComponents(string: url), c.scheme?.lowercased() == "collabinbox", c.host == "add",
              c.path.isEmpty, let items = c.queryItems else { return nil }
        func field(_ key: String) -> String? {
            let matches = items.filter { $0.name == key }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard let name = field("name"), !name.isEmpty, let address = field("addr"), PeerClient.endpoint(address) != nil,
              let fp = field("fp"), Self.validFingerprint(fp) else { return nil }
        self.init(name: name, address: address, fingerprint: fp.lowercased())
    }
    public var url: String {
        var c = URLComponents()
        c.scheme = "collabinbox"; c.host = "add"
        c.queryItems = [.init(name: "addr", value: address), .init(name: "fp", value: fingerprint), .init(name: "name", value: name)]
        return c.string ?? ""
    }
}

/// One running node: owns Core, the TLS identity, the peer HTTPS server, the peer client (outbox + reply polling),
/// Bonjour, the local API for CLI/MCP, and the expiry timer. The GUI calls `core` directly for owner decisions
/// (decide / approveSend / rejectDraft / revokeGrant / answer) and NodeHost for anything that touches the network.
public actor NodeHost {
    public nonisolated let core: Core
    public nonisolated let config: NodeConfig

    let secrets: SecretStore
    let identity: Identity
    var changed: @Sendable () -> Void = {}
    var localToken: String?
    var attempts: [String: [Date]] = [:]
    var lastRefresh: [String: Date] = [:]
    private var servers: [Task<Void, Never>] = []
    private var loop: Task<Void, Never>?
    private var starting: Task<Void, Error>?
    private var stopping: Task<Void, Never>?
    private var observing = false
    private var lastPort: Int?
    private var discovery: Discovery?
    private var candidates: [NearbyNode] = []
    private var known = Set<String>()
    var operations: [String: Task<Void, Error>] = [:]
    var autoReplyCommand: String?
    var autoReplyRunning: Set<String> = []
    var autoReplyErrors: [String: String] = [:]
    var autoReplyTask: Task<Void, Never>?
    var autoReplyCancel: [String: @Sendable () -> Void] = [:]
    var autoReplyStopped: Set<String> = []
    var autoReplyRestart: Set<String> = []
    var detectedTools: [LocalAITool] = []
    var replyDefaults = ReplyDefaults()
    public private(set) var boundPeerPort: Int?
    public private(set) var isRunning = false

    public init(config: NodeConfig, secrets: SecretStore) throws {
        self.config = config
        self.secrets = secrets
        try FileManager.default.createDirectory(at: config.dataDir, withIntermediateDirectories: true)
        identity = try Identity(config: config, secrets: secrets)
        core = try Core(store: Store(path: config.dataDir.appendingPathComponent("collab.sqlite").path), config: config.core)
    }
    public nonisolated var fingerprint: String { identity.fingerprint }
    /// Re-read every time: the LAN IP can change while the app runs (DHCP, Wi-Fi switch, VPN).
    public var address: String { "\(config.advertisedHost ?? LAN.primaryAddress()):\(boundPeerPort ?? lastPort ?? config.peerPort)" }
    public var myLink: FriendLink { FriendLink(name: config.name, address: address, fingerprint: fingerprint) }
    public func setOnChange(_ handler: @escaping @Sendable () -> Void) {
        changed = handler
        if !observing {
            observing = true
            core.observeChanges { [weak self] in Task { await self?.changed() } }
        }
    }
    public var nearby: [NearbyNode] { candidates.filter { $0.fingerprint != fingerprint && !known.contains($0.fingerprint) } }

    public func start() async throws {
        if let stopping { await stopping.value; return try await start() }
        if let starting { return try await starting.value }
        if isRunning { return }
        let task = Task { try await open() }
        starting = task
        try await task.value
    }

    private func open() async throws {
        defer { starting = nil }
        do {
            let peer = try await listen(local: false, port: lastPort ?? config.peerPort)
            servers.append(peer.task)
            boundPeerPort = peer.port
            let local = try await listen(local: true, port: 0)
            servers.append(local.task)
            let token = randomToken()
            try writeConfig(.init(port: local.port, token: token), dir: config.dataDir)
            localToken = token
            known = Set(try await core.contacts().map(\.nodeID))
            if config.advertise {
                discovery = await Discovery.start(name: config.name, port: peer.port, fingerprint: fingerprint) { [weak self] nodes in
                    Task { await self?.discovered(nodes) }
                }
            }
            lastPort = peer.port
            lastRefresh.removeAll()
            isRunning = true
            loop = Task { await runLoop() }
            changed()
        } catch {
            await close()
            throw error
        }
    }

    private func discovered(_ nodes: [NearbyNode]) async {
        candidates = nodes
        if let friends = try? await core.contacts() {
            for node in nodes {
                guard let friend = friends.first(where: { $0.nodeID == node.fingerprint }), friend.address != node.address else { continue }
                try? await core.updatePeer(friend.id, address: node.address, directory: nil, seenAt: nil)
            }
        }
        changed()
    }

    public func stop() async {
        if let stopping { return await stopping.value }
        let task = Task {
            if let starting { _ = await starting.result }
            await close()
            stopping = nil
        }
        stopping = task
        await task.value
    }

    private func close() async {
        isRunning = false
        if localToken != nil { try? FileManager.default.removeItem(at: config.dataDir.appendingPathComponent(LocalAPI.configFile)) }
        localToken = nil
        await stopAllAutoReplies()
        loop?.cancel()
        let active = Array(operations.values)
        for operation in active { operation.cancel() }
        for server in servers { server.cancel() }
        for server in servers { await server.value }
        servers = []
        for operation in active { _ = await operation.result }
        await loop?.value
        loop = nil
        if let discovery { await discovery.stop() }
        discovery = nil
        candidates = []
        boundPeerPort = nil
        changed()
    }

    public func addFriend(_ link: FriendLink) async throws -> Contact {
        guard isRunning, let link = FriendLink(url: link.url), link.fingerprint != fingerprint else { throw CollabError.outOfScope }
        try await serialized("friend." + link.fingerprint) { try await self.offer(link) }
        guard let contact = try await core.contacts().first(where: { $0.nodeID == link.fingerprint }) else { throw CollabError.notFound }
        return contact
    }

    private func offer(_ link: FriendLink) async throws {
        if let existing = try await core.contacts().first(where: { $0.nodeID == link.fingerprint }) {
            guard existing.status != .blocked else { throw CollabError.notPaired }
            if existing.status != .requested { return }
            if try secrets.get("ticket." + existing.id) != nil { return }
            if try secrets.get("offer." + existing.id) != nil {
                try await submitOffer(existing)
                return
            }
        }
        let (peer, _) = try await core.addRequestedFriend(name: link.name, address: link.address, fingerprint: link.fingerprint) {
            [secrets, config, address, fingerprint] peer, token in
            let offer = FriendOffer(name: config.name, address: address, fingerprint: fingerprint, token: token)
            try secrets.set("offer." + peer.id, LocalAPI.encoder.encode(offer))
        }
        known.insert(peer.nodeID)
        changed()
        try await submitOffer(peer)
    }

    func submitOffer(_ peer: Contact) async throws {
        guard let data = try secrets.get("offer." + peer.id) else { throw CollabError.notFound }
        let ticket = try await PeerClient.call(Ticket.self, peer: peer, path: "/v1/friend-requests", method: "POST", body: data)
        try secrets.put("ticket." + peer.id, ticket.id)
        try secrets.delete("offer." + peer.id)
    }

    public func acceptFriend(_ contactID: String) async throws {
        _ = try await core.acceptFriend(contactID) { [secrets] token in
            try secrets.put("deliver-token." + contactID, token)
        }
    }
    public func rejectFriend(_ contactID: String) async throws {
        let contact = try await contact(contactID)
        try await core.removeFriend(contactID)
        known.remove(contact.nodeID)
        for prefix in ["ticket.", "offer.", "peer-token.", "deliver-token."] { try secrets.delete(prefix + contactID) }
        changed()
    }

    public func deleteFriend(_ contactID: String) async throws {
        let contact = try await contact(contactID)
        operations["friend." + contact.nodeID]?.cancel()
        let revokedIDs = try await core.deleteContact(contactID)
        cancelAutoReplies(for: revokedIDs)
        known.remove(contact.nodeID)
        lastRefresh[contactID] = nil
        for prefix in ["ticket.", "offer.", "peer-token.", "deliver-token."] { try secrets.delete(prefix + contactID) }
        changed()
    }

    public func blockFriend(_ contactID: String) async throws {
        let contact = try await contact(contactID)
        operations["friend." + contact.nodeID]?.cancel()
        let revokedIDs = try await core.blockContact(contactID)
        cancelAutoReplies(for: revokedIDs)
        known.insert(contact.nodeID)
        lastRefresh[contactID] = nil
        for prefix in ["ticket.", "offer.", "peer-token.", "deliver-token."] { try secrets.delete(prefix + contactID) }
        changed()
    }

    public func unblockFriend(_ contactID: String) async throws {
        let contact = try await contact(contactID)
        guard contact.status == .blocked else { throw CollabError.notPaired }
        try await core.unblockContact(contactID)
        known.remove(contact.nodeID)
        lastRefresh[contactID] = nil
        for prefix in ["ticket.", "offer.", "peer-token.", "deliver-token."] { try secrets.delete(prefix + contactID) }
        changed()
    }

    func contact(_ id: String) async throws -> Contact {
        guard let c = try await core.contacts().first(where: { $0.id == id }) else { throw CollabError.notFound }
        return c
    }

    var freeChatDirectory: URL {
        config.dataDir.appendingPathComponent("free-chat", isDirectory: true)
    }

    func ensureFreeChatDirectory() throws -> String {
        let dir = freeChatDirectory
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        return dir.path
    }

    /// Resolves the local folder for answering an incoming request.
    /// Free questions (`project == ""`) fall back to an isolated `0700` empty directory under `dataDir` instead of `$HOME`.
    public func resolveFolder(for request: Request, thread: ConversationThread?) async throws -> String? {
        if let folder = request.folderPath, !folder.isEmpty {
            return folder
        }
        if let threadFolder = thread?.folderPath, !threadFolder.isEmpty {
            return threadFolder
        }
        let projects = try await core.projects()
        if !request.project.isEmpty {
            return projects.first(where: { $0.name == request.project && $0.exposed })?.path
        }
        if let defaultFolder = replyDefaults.folderPath, !defaultFolder.isEmpty {
            return defaultFolder
        }
        if let firstExposed = projects.first(where: \.exposed)?.path, !firstExposed.isEmpty {
            return firstExposed
        }
        return try ensureFreeChatDirectory()
    }

    public func ask(contactID: String, sessionID: String, project: String, question: String,
                    threadID: String? = nil, threadTitle: String? = nil) async throws -> Request {
        // When a specific project is requested, verify up front that the friend shares it.
        // An empty project ("") is allowed as a general message: the receiver picks the folder when replying.
        if !project.isEmpty {
            var peer = try await contact(contactID)
            if isRunning, !peer.directory.contains(where: { $0.name == project }) {
                try? await refresh(peer, force: true)
                peer = try await contact(contactID)
            }
            guard peer.directory.contains(where: { $0.name == project }) else { throw CollabError.outOfScope }
        }
        let request = try await core.createOutgoing(
            contactID: contactID, sessionID: sessionID, project: project, question: question,
            threadID: threadID, threadTitle: threadTitle
        )
        if isRunning { try? await sync(request.id) }
        return try await core.request(request.id)
    }

    public func cancelOutgoing(_ requestID: String) async throws -> Request {
        try await serialized(requestID) { try await self.cancel(id: requestID) }
        return try await core.request(requestID)
    }

    func noteContact(_ fp: String) { known.insert(fp); changed() }
}
