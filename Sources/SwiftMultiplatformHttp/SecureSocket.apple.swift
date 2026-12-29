#if canImport(Darwin)
import Foundation
import Network

/// Network.framework, which checks the certificate against the host's name by itself.
final class PlatformSecureTransport: SecureTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let calls = SocketCalls()
    private let queue = DispatchQueue(label: "compose.socket")

    init(host: String, port: Int) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: NWParameters(tls: NWProtocolTLS.Options()))
    }

    func connect() async throws {
        _ = try await calls.call { id in
            connection.stateUpdateHandler = { [calls] state in
                switch state {
                case .ready: calls.answer(id, .success([]))
                // It would try again when the network changes; the caller decides that here.
                case .waiting(let e), .failed(let e): calls.answer(id, .failure(HttpError.network("\(e)")))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }
    func write(_ bytes: [UInt8]) async throws {
        _ = try await calls.call { id in
            connection.send(content: Data(bytes), completion: .contentProcessed { [calls] e in
                calls.answer(id, e.map { .failure(HttpError.network("\($0)")) } ?? .success([]))
            })
        }
    }
    func read(upTo count: Int) async throws -> [UInt8] {
        try await calls.call { id in
            connection.receive(minimumIncompleteLength: 1, maximumLength: count) { [calls] data, _, _, e in
                if let data, !data.isEmpty { calls.answer(id, .success([UInt8](data))) }
                else { calls.answer(id, e.map { .failure(HttpError.network("\($0)")) } ?? .success([])) }
            }
        }
    }
    func close() { if calls.end() { connection.cancel() } }
}
#endif
