import Foundation
import MCP

/// The SDK starts request handlers independently of its receive loop. Keep stdout
/// alive after stdin closes until the already-read requests have been answered.
actor StdioConnection: Transport {
    private let stdio = StdioTransport()
    nonisolated let logger = StdioTransport().logger
    private var pending: Set<ID> = []
    private var drainWaiter: CheckedContinuation<Void, Never>?
    private var initializeWaiter: (ID, CheckedContinuation<Void, Never>)?
    private var lastWrite: Task<Void, Error>?

    func connect() async throws {
        try await stdio.connect()
    }

    func disconnect() async {
        await stdio.disconnect()
    }

    func send(_ data: Data) async throws {
        let previousWrite = lastWrite
        let write = Task { [stdio] in
            _ = await previousWrite?.result
            try await stdio.send(data)
        }
        lastWrite = write
        defer {
            for frame in frames(in: data) {
                if let id = frame.id { complete(id) }
            }
        }
        try await write.value
    }

    func receive() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    for try await data in await stdio.receive() {
                        await forward(data, to: continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func waitForResponses() async {
        guard !pending.isEmpty else { return }
        await withCheckedContinuation { drainWaiter = $0 }
    }

    private func forward(_ data: Data, to continuation: AsyncThrowingStream<Data, Error>.Continuation) async {
        let incoming = frames(in: data)
        for frame in incoming {
            if frame.method == CancelledNotification.name, let id = frame.params?.requestId {
                complete(id)
            } else if frame.method != nil, let id = frame.id {
                pending.insert(id)
            }
        }
        let initialization = incoming.first { $0.method == Initialize.name }?.id
        if let initialization {
            // A pipe can deliver the whole handshake before the SDK starts handling it.
            await withCheckedContinuation {
                initializeWaiter = (initialization, $0)
                continuation.yield(data)
            }
        } else {
            continuation.yield(data)
        }
    }

    private func complete(_ id: ID) {
        pending.remove(id)
        if let (initializeID, waiter) = initializeWaiter, initializeID == id {
            initializeWaiter = nil
            waiter.resume()
        }
        if pending.isEmpty {
            drainWaiter?.resume()
            drainWaiter = nil
        }
    }

    private struct Frame: Decodable {
        let id: ID?
        let method: String?
        let params: CancelledNotification.Parameters?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try? fields.decode(ID.self, forKey: .id)
            method = fields.contains(.result) || fields.contains(.error)
                ? nil : try? fields.decode(String.self, forKey: .method)
            params = method == CancelledNotification.name
                ? try? fields.decode(CancelledNotification.Parameters.self, forKey: .params) : nil
        }

        private enum CodingKeys: String, CodingKey { case id, method, params, result, error }
    }

    private func frames(in data: Data) -> [Frame] {
        let decoder = JSONDecoder()
        if let frame = try? decoder.decode(Frame.self, from: data) {
            return [frame]
        }
        return (try? decoder.decode([Frame].self, from: data)) ?? []
    }
}
