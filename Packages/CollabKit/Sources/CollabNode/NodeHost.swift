import CollabCore
import Foundation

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
    public func get(_ key: String) throws -> Data? { fatalError("TODO(phase2)") }
    public func set(_ key: String, _ value: Data) throws { fatalError("TODO(phase2)") }
    public func delete(_ key: String) throws { fatalError("TODO(phase2)") }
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
    /// CIDR list; empty = RFC 1918 + link-local + loopback. Requests from other source IPs get 403.
    public var allowedRanges: [String] = []
    public var advertise = true                     // Bonjour advertise + browse
    public var pollInterval: TimeInterval = 15      // outbox delivery / reply polling; backs off to 300 s per request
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
    public init?(url: String) { fatalError("TODO(phase2)") }
    public var url: String { fatalError("TODO(phase2)") }
}

/// One running node: owns Core, the TLS identity, the peer HTTPS server, the peer client (outbox + reply polling),
/// Bonjour, the local API for CLI/MCP, and the expiry timer. The GUI calls `core` directly for owner decisions
/// (decide / approveSend / rejectDraft / revokeGrant / answer) and NodeHost for anything that touches the network.
public actor NodeHost {
    public nonisolated let core: Core
    public nonisolated let config: NodeConfig

    /// Opens `<dataDir>/collab.sqlite`, loads or creates the TLS identity (private key in `secrets`).
    public init(config: NodeConfig, secrets: SecretStore) throws { fatalError("TODO(phase2)") }

    /// Starts peer server, local API (writes `<dataDir>/local.json`, mode 0600), Bonjour, outbox loop, expiry timer.
    public func start() async throws { fatalError("TODO(phase2)") }
    /// Stops everything started by `start()`; the node is offline afterwards. Removes local.json.
    public func stop() async { fatalError("TODO(phase2)") }

    public var isRunning: Bool { fatalError("TODO(phase2)") }
    /// SHA-256 hex of this node's certificate DER.
    public nonisolated var fingerprint: String { fatalError("TODO(phase2)") }
    /// "<primary LAN IPv4>:<bound peer port>".
    public var address: String { fatalError("TODO(phase2)") }
    public var myLink: FriendLink { fatalError("TODO(phase2)") }
    /// Peer port actually bound (useful when config.peerPort == 0).
    public var boundPeerPort: Int? { fatalError("TODO(phase2)") }

    /// Called (on any thread) after anything the UI shows changes: new request, status change, friend change, nearby list.
    public func setOnChange(_ handler: @escaping @Sendable () -> Void) { fatalError("TODO(phase2)") }
    public var nearby: [NearbyNode] { fatalError("TODO(phase2)") }

    // MARK: Friends (network side)
    /// Sends the friend request to the peer (pinned TLS) and records Contact(.requested). The background loop polls
    /// for the answer and activates the contact when accepted.
    public func addFriend(_ link: FriendLink) async throws -> Contact { fatalError("TODO(phase2)") }
    /// Owner accepted in the GUI: Core.acceptFriend + keep the issued token for the peer's next poll.
    public func acceptFriend(_ contactID: String) async throws { fatalError("TODO(phase2)") }
    public func rejectFriend(_ contactID: String) async throws { fatalError("TODO(phase2)") }

    // MARK: Asking (also used by the local API)
    /// Core.createOutgoing, then tries delivery immediately; the outbox loop retries while the peer is offline.
    public func ask(contactID: String, sessionID: String, project: String, question: String) async throws -> Request { fatalError("TODO(phase2)") }
    public func cancelOutgoing(_ requestID: String) async throws -> Request { fatalError("TODO(phase2)") }
}
