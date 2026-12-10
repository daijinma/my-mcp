import CollabCore
import Foundation

enum CLIError: LocalizedError, Equatable {
    case notRunning
    case usage(String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .notRunning: "MyMCP is not running (start the app)."
        case let .usage(message), let .api(message): message
        }
    }
}

struct LocalResponse<Value> {
    let value: Value
    let raw: Data
}

struct LocalClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    let config: LocalAPI.LocalConfig
    let transport: Transport

    init(config: LocalAPI.LocalConfig, transport: @escaping Transport = LocalClient.urlSession) {
        self.config = config
        self.transport = transport
    }

    init(dataDirectory: URL, transport: @escaping Transport = LocalClient.urlSession) throws {
        let data: Data
        do {
            data = try Data(contentsOf: dataDirectory.appendingPathComponent(LocalAPI.configFile))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw CLIError.notRunning
        } catch {
            throw CLIError.api("Could not read MyMCP local configuration.")
        }
        guard let config = try? LocalAPI.decoder.decode(LocalAPI.LocalConfig.self, from: data),
              (1...65535).contains(config.port), !config.token.isEmpty else {
            throw CLIError.api("Invalid MyMCP local configuration.")
        }
        self.init(config: config, transport: transport)
    }

    func status() async throws -> LocalResponse<LocalAPI.Status> {
        try await send("/status")
    }

    func contacts() async throws -> LocalResponse<[LocalAPI.ContactInfo]> {
        try await send("/contacts")
    }

    func threads(contact: String? = nil, includeArchived: Bool = false) async throws -> LocalResponse<[LocalAPI.ThreadInfo]> {
        var query: [URLQueryItem] = []
        if let contact, !contact.isEmpty {
            query.append(URLQueryItem(name: "contact", value: contact))
        }
        if includeArchived {
            query.append(URLQueryItem(name: "include_archived", value: "1"))
        }
        return try await send("/threads", queryItems: query)
    }

    func thread(_ id: String) async throws -> LocalResponse<LocalAPI.ThreadDetail> {
        try await send("/threads/\(Self.pathSegment(id))")
    }

    func ask(_ body: LocalAPI.AskBody) async throws -> LocalResponse<LocalAPI.RequestInfo> {
        try await send("/ask", method: "POST", body: LocalAPI.encoder.encode(body))
    }

    func get(_ id: String, wait: Int?) async throws -> LocalResponse<LocalAPI.RequestInfo> {
        try await send("/requests/\(Self.pathSegment(id))", wait: wait)
    }

    func cancel(_ id: String) async throws -> LocalResponse<LocalAPI.RequestInfo> {
        try await send("/requests/\(Self.pathSegment(id))/cancel", method: "POST")
    }

    func incoming() async throws -> LocalResponse<[LocalAPI.IncomingItem]> {
        try await send("/incoming")
    }

    func outgoing(contact: String? = nil) async throws -> LocalResponse<[LocalAPI.RequestInfo]> {
        var query: [URLQueryItem] = []
        if let contact, !contact.isEmpty {
            query.append(URLQueryItem(name: "contact", value: contact))
        }
        return try await send("/outgoing", queryItems: query)
    }

    func reply(_ id: String, _ body: LocalAPI.ReplyBody) async throws -> LocalResponse<LocalAPI.RequestInfo> {
        try await send("/incoming/\(Self.pathSegment(id))/reply", method: "POST", body: LocalAPI.encoder.encode(body))
    }

    private static func pathSegment(_ id: String) throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard !id.isEmpty, id != ".", id != "..",
              let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw CLIError.usage("Invalid request ID.")
        }
        return encoded
    }

    private func send<Value: Decodable>(
        _ path: String, method: String = "GET", body: Data? = nil, wait: Int? = nil, queryItems: [URLQueryItem] = []
    ) async throws -> LocalResponse<Value> {
        var endpoint = URLComponents()
        endpoint.scheme = "http"
        endpoint.host = "127.0.0.1"
        endpoint.port = config.port
        endpoint.percentEncodedPath = path
        var items = queryItems
        if let wait {
            items.append(URLQueryItem(name: "wait", value: String(wait)))
        }
        if !items.isEmpty {
            endpoint.queryItems = items
        }
        guard let url = endpoint.url else { throw CLIError.api("Invalid MyMCP endpoint.") }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if let wait {
            request.timeoutInterval += TimeInterval(wait)
        }
        request.httpMethod = method
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await transport(request)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw CLIError.notRunning
        }
        guard (200...299).contains(response.statusCode) else {
            let body = try? LocalAPI.decoder.decode(LocalAPI.ErrorBody.self, from: data)
            throw CLIError.api(body?.error ?? "MyMCP returned HTTP \(response.statusCode).")
        }
        let value = try LocalAPI.decoder.decode(Value.self, from: data)
        return LocalResponse(value: value, raw: data)
    }

    private static func urlSession(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
        guard let response = response as? HTTPURLResponse else {
            throw CLIError.api("Invalid HTTP response from MyMCP.")
        }
        return (data, response)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
