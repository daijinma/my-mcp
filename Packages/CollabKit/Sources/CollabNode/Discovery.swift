import Darwin
import Foundation

public enum LAN {
    /// RFC 1918 private LANs, Tailscale/CGNAT (100.64.0.0/10), link-local, and loopback.
    public static let defaults = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16", "127.0.0.0/8"
    ]
    static func number(_ ip: String) -> UInt32? {
        var v = in_addr()
        guard inet_pton(AF_INET, ip, &v) == 1 else { return nil }
        return UInt32(bigEndian: v.s_addr)
    }
    public static func isValidCIDR(_ range: String) -> Bool {
        let trimmed = range.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), number(String(parts[0])) != nil,
              let bits = Int(parts.count == 2 ? parts[1] : "32"), (0...32).contains(bits) else { return false }
        return true
    }
    public static func allows(_ ip: String, ranges: [String]) -> Bool {
        guard let n = number(ip) else { return false }
        return (ranges.isEmpty ? defaults : ranges).contains { range in
            let parts = range.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let base = number(String(parts[0])),
                  let bits = Int(parts.count == 2 ? parts[1] : "32"), (0...32).contains(bits) else { return false }
            let mask = bits == 0 ? 0 : UInt32.max << (32 - bits)
            return n & mask == base & mask
        }
    }

    static func primaryAddress() -> String {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return "127.0.0.1" }
        defer { freeifaddrs(head) }
        var first: String?
        var item = head
        while let interface = item?.pointee {
            item = interface.ifa_next
            guard interface.ifa_flags & UInt32(IFF_UP) != 0, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let addr = interface.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
            if String(cString: interface.ifa_name).hasPrefix("en"), allows(ip, ranges: Array(defaults.prefix(3))) { return ip }
            if first == nil { first = ip }
        }
        return first ?? "127.0.0.1"
    }
}

@MainActor
final class Discovery: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private let service: NetService
    private let update: @Sendable ([NearbyNode]) -> Void
    private var resolving: [NetService] = []
    private var resolved: [NetService: NearbyNode] = [:]

    private init(name: String, port: Int, fingerprint: String, update: @escaping @Sendable ([NearbyNode]) -> Void) {
        self.update = update
        service = NetService(domain: "local.", type: "_collabinbox._tcp.", name: name, port: Int32(port))
        super.init()
        service.setTXTRecord(NetService.data(fromTXTRecord: ["name": Data(name.utf8), "fp": Data(fingerprint.utf8)]))
        browser.delegate = self
    }
    static func start(name: String, port: Int, fingerprint: String, update: @escaping @Sendable ([NearbyNode]) -> Void) -> Discovery {
        let discovery = Discovery(name: name, port: port, fingerprint: fingerprint, update: update)
        discovery.service.publish()
        discovery.browser.searchForServices(ofType: "_collabinbox._tcp.", inDomain: "local.")
        return discovery
    }
    func stop() {
        browser.stop(); service.stop()
        for peer in resolving { peer.stop(); peer.delegate = nil }
        resolving.removeAll(); resolved.removeAll()
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        resolving.removeAll { $0 == service }
        resolved.removeValue(forKey: service)
        publish()
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let record = sender.txtRecordData(), (1...65535).contains(sender.port) else { return }
        let txt = NetService.dictionary(fromTXTRecord: record)
        guard let name = txt["name"].flatMap({ String(data: $0, encoding: .utf8) }),
              let fp = txt["fp"].flatMap({ String(data: $0, encoding: .utf8) }), FriendLink.validFingerprint(fp) else { return }
        for addr in sender.addresses ?? [] where addr.count >= MemoryLayout<sockaddr_in>.size {
            let v = addr.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard v.sin_family == AF_INET else { continue }
            let ip = String(cString: inet_ntoa(v.sin_addr))
            resolved[sender] = NearbyNode(name: name, address: "\(ip):\(sender.port)", fingerprint: fp.lowercased())
            publish()
            break
        }
    }
    private func publish() { update(resolved.values.sorted { $0.name < $1.name }) }
}
