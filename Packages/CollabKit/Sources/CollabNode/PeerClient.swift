import CollabCore
import Foundation
import Security

private final class Pin: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let fingerprint: String
    init(_ fingerprint: String) { self.fingerprint = fingerprint }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              Identity.digest(SecCertificateCopyData(leaf) as Data) == fingerprint else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum PeerClient {
    static func endpoint(_ address: String) -> URLComponents? {
        guard let c = URLComponents(string: "https://" + address), let host = c.host, !host.isEmpty,
              let port = c.port, (1...65535).contains(port), c.path.isEmpty, c.user == nil,
              c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        return c
    }

    static func exchange(address: String, fingerprint: String, path: String, method: String = "GET",
                         token: String? = nil, body: Data? = nil, selfAddress: String? = nil) async throws -> (Data, Int) {
        guard var c = endpoint(address) else { throw URLError(.badURL) }
        c.path = path
        guard let url = c.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.httpMethod = method
        request.httpBody = body
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        // Lets friends follow DHCP/VPN address changes; identity stays the pinned fingerprint + token.
        if let selfAddress { request.setValue(selfAddress, forHTTPHeaderField: PeerClient.addressHeader) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: Pin(fingerprint), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response.statusCode)
    }

    static let addressHeader = "X-Collab-Address"

    static func call<T: Decodable & Sendable>(_ type: T.Type, peer: Contact, path: String, method: String = "GET",
                                   token: String? = nil, body: Data? = nil, selfAddress: String? = nil) async throws -> T {
        let (data, status) = try await exchange(address: peer.address, fingerprint: peer.nodeID, path: path,
                                                method: method, token: token, body: body, selfAddress: selfAddress)
        switch status {
        case 200..<300: return try LocalAPI.decoder.decode(type, from: data)
        case 401: throw CollabError.notPaired
        case 403: throw CollabError.outOfScope
        case 404: throw CollabError.notFound
        case 413: throw CollabError.payloadTooLarge
        case 429: throw CollabError.rateLimited
        default: throw CollabError.peerUnreachable
        }
    }
}

struct FriendOffer: Codable { let name, address, fingerprint, token: String }
struct Ticket: Codable { let id: String }
struct FriendStatus: Codable { let status: String; let token: String? }
struct Submission: Codable {
    let clientRequestId, sessionId, project, question: String
    var newTopic: Bool? = nil     // optional, so older peers ignore it and older senders omit it
    var threadId: String? = nil   // shared persistent thread ID across both peers (v1.4+)
    var threadTitle: String? = nil
}
struct PeerStatus: Codable {
    let id: String
    let status: RequestStatus
    let reply: PeerReply?
    init(_ request: CollabCore.Request, _ reply: Reply? = nil) {
        self.id = request.id
        self.status = request.status
        self.reply = reply.map(PeerReply.init)
    }
}
struct PeerReply: Codable {
    let body: String
    let sources: [SourceRef]
    let sha256: String
    let mode: ReplyMode
    let sentAt: Date
    init(_ reply: Reply) {
        body = reply.body; sources = reply.sources; sha256 = reply.sha256; mode = reply.mode; sentAt = reply.sentAt
    }
    func reply(for id: String) -> Reply {
        Reply(requestID: id, body: body, sources: sources, sha256: sha256, mode: mode, sentAt: sentAt)
    }
}
