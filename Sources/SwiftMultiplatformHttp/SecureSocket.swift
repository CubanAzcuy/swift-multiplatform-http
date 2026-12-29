#if canImport(Darwin)
import Foundation
#else
import SwiftMultiplatformFoundation
#endif

/// What a `SecureSocket` talks through: the system's TLS, or a `FakeSecureTransport` in tests.
public protocol SecureTransport: AnyObject, Sendable {
    func write(_ bytes: [UInt8]) async throws
    /// Waits for at least one byte and gives up to `count`; empty when the other side has ended.
    func read(upTo count: Int) async throws -> [UInt8]
    /// Ends the connection. A call that is waiting throws at once. Calling it again does nothing.
    func close()
}

/// A TCP connection with TLS from the first byte, for protocols of text lines such as SMTP on port 465.
/// The certificate must be trusted by the system and made out to the host's name; otherwise `connect` throws and nothing was sent.
///
/// Use it from one task: one call at a time. After an error, a timeout or a cancelled call the connection is closed.
public final class SecureSocket: @unchecked Sendable {
    private let transport: SecureTransport
    private let replyTimeout: Double
    private var waiting: [UInt8] = [], ended = false      // read, not handed out yet

    /// Around a connection that is there already; for tests, a `FakeSecureTransport`.
    public init(_ transport: SecureTransport, replyTimeout: Double = 20) { (self.transport, self.replyTimeout) = (transport, replyTimeout) }
    deinit { transport.close() }

    /// `connectTimeout` covers finding the address, connecting and TLS together. `replyTimeout` is the longest wait of one write or read. In seconds.
    public static func connect(host: String, port: Int, connectTimeout: Double = 15, replyTimeout: Double = 20) async throws -> SecureSocket {
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 > 32 && $0 < 127 && !"/@?#\\".utf8.contains($0) }), (1...65535).contains(port) else {
            throw HttpError.invalidRequest("\(host):\(port)")
        }
        let transport = PlatformSecureTransport(host: host, port: port)
        _ = try await limited(transport, connectTimeout) { try await transport.connect(); return [] }
        return SecureSocket(transport, replyTimeout: replyTimeout)
    }

    public func write(_ bytes: [UInt8]) async throws {
        if bytes.isEmpty { return }
        _ = try await Self.limited(transport, replyTimeout) { [transport] in try await transport.write(bytes); return [] }
    }
    public func write(_ text: String) async throws { try await write(Array(text.utf8)) }

    /// Up to `count` bytes, as soon as there are any; empty when the other side has ended.
    public func read(upTo count: Int) async throws -> [UInt8] {
        if count <= 0 { return [] }
        if waiting.isEmpty { try await more() }
        let part = Array(waiting.prefix(count))
        waiting.removeFirst(part.count)
        return part
    }

    /// The next line without its line end (CRLF, or LF alone), or nil at the end. A line longer than `limit` bytes throws.
    public func readLine(limit: Int = 65536) async throws -> String? {
        var seen = 0
        while true {
            if let end = waiting[seen...].firstIndex(of: 10) {
                var line = waiting[..<end]
                if line.last == 13 { line.removeLast() }
                let text = String(decoding: line, as: UTF8.self)
                waiting.removeFirst(end + 1)
                return text
            }
            if waiting.count > limit { close(); throw HttpError.network("a line longer than \(limit) bytes") }
            if ended {
                if waiting.isEmpty { return nil }
                defer { waiting = [] }
                return String(decoding: waiting, as: UTF8.self)
            }
            seen = waiting.count
            try await more()
        }
    }

    public func close() { transport.close() }

    private func more() async throws {
        if ended { return }
        let part = try await Self.limited(transport, replyTimeout) { [transport] in try await transport.read(upTo: 16384) }
        if part.isEmpty { ended = true } else { waiting += part }
    }

    /// Runs `work`; closing the transport is what ends it early, when the time is over or the task is cancelled.
    private static func limited(_ transport: SecureTransport, _ seconds: Double, _ work: @Sendable () async throws -> [UInt8]) async throws -> [UInt8] {
        let late = LateFlag()
        let watch = Task {
            try await Task.sleep(nanoseconds: UInt64(max(0, min(seconds, 1e9)) * 1e9))
            late.set()
            transport.close()
        }
        defer { watch.cancel() }
        do {
            return try await withTaskCancellationHandler(operation: work, onCancel: { transport.close() })
        } catch {
            transport.close()
            if Task.isCancelled { throw CancellationError() }
            throw late.isSet ? HttpError.timeout : error
        }
    }
}

private final class LateFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The calls of a transport that wait for the system, each ended once: by its answer or by the end of the connection.
final class SocketCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Int64: CheckedContinuation<[UInt8], Error>] = [:]
    private var last: Int64 = 0, ended = false
    private static let closed = HttpError.network("the connection is closed")

    func call(_ start: (Int64) -> Void) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { c in
            let id: Int64? = lock.withLock {
                if ended { return nil }
                last += 1
                waiting[last] = c
                return last
            }
            if let id { start(id) } else { c.resume(throwing: Self.closed) }
        }
    }
    func answer(_ id: Int64, _ result: Result<[UInt8], Error>) { lock.withLock { waiting.removeValue(forKey: id) }?.resume(with: result) }
    /// True the first time.
    func end() -> Bool {
        let (first, all) = lock.withLock { () -> (Bool, [CheckedContinuation<[UInt8], Error>]) in
            defer { ended = true; waiting = [:] }
            return (!ended, Array(waiting.values))
        }
        for c in all { c.resume(throwing: Self.closed) }
        return first
    }
}

/// The other side of a `SecureSocket` in tests: gets each line that was written and answers with lines, or with nil to end the connection.
public final class FakeSecureTransport: SecureTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let calls = SocketCalls()
    private let reply: @Sendable (String) -> [String]?
    private var sent: [String] = [], part: [UInt8] = [], ready: [UInt8] = []
    private var hungUp = false, isClosed = false
    private var reader: (id: Int64, count: Int)?

    /// `greeting`: what the server says first.
    public init(greeting: [String] = [], _ reply: @escaping @Sendable (String) -> [String]?) {
        self.reply = reply
        ready = Self.bytes(greeting)
    }
    /// The lines written so far, without their ends.
    public var lines: [String] { lock.withLock { sent } }
    public var closed: Bool { lock.withLock { isClosed } }

    public func write(_ bytes: [UInt8]) async throws {
        if closed { throw HttpError.network("the connection is closed") }
        var whole: [String] = []
        lock.withLock {
            part += bytes
            while let end = part.firstIndex(of: 10) {
                var line = part[..<end]
                if line.last == 13 { line.removeLast() }
                whole.append(String(decoding: line, as: UTF8.self))
                part.removeFirst(end + 1)
            }
            sent += whole
        }
        for line in whole {
            let answer = reply(line)
            lock.withLock { if let answer { ready += Self.bytes(answer) } else { hungUp = true } }
        }
        deliver()
    }
    public func read(upTo count: Int) async throws -> [UInt8] {
        try await calls.call { id in
            lock.withLock { reader = (id, count) }
            deliver()
        }
    }
    public func close() {
        lock.withLock { isClosed = true }
        _ = calls.end()
    }

    private func deliver() {
        let next = lock.withLock { () -> (Int64, [UInt8])? in
            guard let r = reader, !ready.isEmpty || hungUp else { return nil }
            reader = nil
            let part = Array(ready.prefix(r.count))
            ready.removeFirst(part.count)
            return (r.id, part)
        }
        if let next { calls.answer(next.0, .success(next.1)) }
    }
    private static func bytes(_ lines: [String]) -> [UInt8] { lines.flatMap { Array(($0 + "\r\n").utf8) } }
}
