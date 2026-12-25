#if canImport(Darwin)
import Foundation
#else
import SwiftMultiplatformFoundation
#endif

/// An `HttpClient` that answers from a closure, for tests and previews. Redirects and timeouts work as with the real one.
public final class FakeHttp: HttpClient, @unchecked Sendable {
    public struct Reply: Sendable {
        public var status: Int
        public var headers: HttpHeaders
        public var chunks: [[UInt8]]
        /// Seconds before each chunk.
        public var delay: Double
        /// Thrown after the chunks.
        public var error: HttpError?
        public init(status: Int = 200, headers: HttpHeaders = [:], chunks: [[UInt8]] = [], delay: Double = 0, error: HttpError? = nil) {
            (self.status, self.headers, self.chunks, self.delay, self.error) = (status, headers, chunks, delay, error)
        }
        public init(_ text: String, status: Int = 200) { self.init(status: status, chunks: [Array(text.utf8)]) }
    }

    private let lock = NSLock()
    private var sent: [HttpRequest] = []
    private let answer: @Sendable (HttpRequest) throws -> Reply
    public init(_ answer: @escaping @Sendable (HttpRequest) throws -> Reply) { self.answer = answer }
    /// What was asked for, in order.
    public var requests: [HttpRequest] { lock.withLock { sent } }

    public func exchange(_ request: HttpRequest) async throws -> HttpExchange {
        lock.withLock { sent.append(request) }
        let reply = try answer(request)
        let channel = HttpChannel(callTimeout: request.callTimeout)
        let feed = Task {
            channel.receive(status: reply.status, headers: reply.headers)
            do {
                for chunk in reply.chunks {
                    if reply.delay > request.readTimeout {          // a silence longer than the real client waits
                        try await Task.sleep(nanoseconds: UInt64(request.readTimeout * 1e9))
                        channel.finish(HttpError.timeout); return
                    }
                    if reply.delay > 0 { try await Task.sleep(nanoseconds: UInt64(reply.delay * 1e9)) }
                    channel.receive(chunk)
                }
                channel.finish(reply.error)
            } catch {}
        }
        channel.connect(stop: { feed.cancel() })
        return try await channel.exchange()
    }
}
