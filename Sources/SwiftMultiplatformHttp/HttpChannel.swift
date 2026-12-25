// Between a platform that pushes the answer and Swift code that pulls it.

#if canImport(Darwin)
import Foundation
#else
import SwiftMultiplatformFoundation
#endif

final class HttpChannel: @unchecked Sendable {
    typealias Head = (status: Int, headers: HttpHeaders)
    private let lock = NSLock()
    private var head: Head?
    private var headWaiter: CheckedContinuation<Head, Error>?
    private var parts: [[UInt8]] = []
    private var waiter: CheckedContinuation<[UInt8]?, Error>?
    private var end: Result<Void, Error>?
    // The platform's side. Set before it starts; let go of at the end.
    private var onPull: (@Sendable () -> Void)?     // the reader waits and there is nothing
    private var onRoom: (@Sendable (Int) -> Void)?  // the reader took a part; how many are left
    private var onStop: (@Sendable () -> Void)?     // cancelled or failed: close the connection

    init(callTimeout: Double? = nil) {
        if let callTimeout { DispatchQueue.global().asyncAfter(deadline: .now() + callTimeout) { [weak self] in self?.stop(HttpError.timeout) } }
    }

    func connect(pull: (@Sendable () -> Void)? = nil, room: (@Sendable (Int) -> Void)? = nil, stop: @escaping @Sendable () -> Void) {
        lock.lock()
        let ended = end != nil
        if !ended { (onPull, onRoom, onStop) = (pull, room, stop) }
        lock.unlock()
        if ended { stop() }
    }

    func receive(status: Int, headers: HttpHeaders) {
        lock.lock()
        head = (status, headers)
        let w = headWaiter
        headWaiter = nil
        lock.unlock()
        w?.resume(returning: (status, headers))
    }

    var waitingParts: Int { lock.lock(); defer { lock.unlock() }; return parts.count }

    /// Returns how many parts wait to be read.
    @discardableResult
    func receive(_ part: [UInt8]) -> Int {
        lock.lock()
        if end != nil { lock.unlock(); return 0 }
        if let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: part)
            return 0
        }
        parts.append(part)
        let n = parts.count
        lock.unlock()
        return n
    }

    /// The platform is done: with the whole body, or with an error.
    func finish(_ error: Error? = nil) { close(error, stopping: false) }

    /// From this side: the reader has had enough, or time ran out.
    func stop(_ error: Error = CancellationError()) { close(error, stopping: true) }

    private func close(_ error: Error?, stopping: Bool) {
        lock.lock()
        if end != nil { lock.unlock(); return }
        let result: Result<Void, Error> = error.map { .failure($0) } ?? .success(())
        end = result
        if stopping { parts = [] }
        let h = headWaiter, w = waiter, stop = stopping ? onStop : nil
        (headWaiter, waiter, onPull, onRoom, onStop) = (nil, nil, nil, nil, nil)
        lock.unlock()
        h?.resume(throwing: error ?? HttpError.network("closed without an answer"))
        if let error { w?.resume(throwing: error) } else { w?.resume(returning: nil) }
        stop?()
    }

    func awaitHead() async throws -> Head {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                if let head { lock.unlock(); c.resume(returning: head) }
                else if case .failure(let e)? = end { lock.unlock(); c.resume(throwing: e) }
                else if end != nil { lock.unlock(); c.resume(throwing: HttpError.network("closed without an answer")) }
                else { headWaiter = c; lock.unlock() }
            }
        } onCancel: { stop() }
    }

    func next() async throws -> [UInt8]? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.lock()
                if !parts.isEmpty {
                    let part = parts.removeFirst(), left = parts.count, room = onRoom
                    lock.unlock()
                    room?(left)
                    c.resume(returning: part)
                } else if let end {
                    lock.unlock()
                    switch end {
                    case .success: c.resume(returning: nil)
                    case .failure(let e): c.resume(throwing: e)
                    }
                } else {
                    waiter = c
                    let pull = onPull
                    lock.unlock()
                    pull?()
                }
            }
        } onCancel: { stop() }
    }

    /// Waits for the head, then hands the rest to the reader. Dropping the exchange closes the connection.
    func exchange() async throws -> HttpExchange {
        final class Owner: Sendable {
            let channel: HttpChannel
            init(_ c: HttpChannel) { channel = c }
            deinit { channel.stop() }
        }
        let owner = Owner(self)
        let head = try await awaitHead()
        return HttpExchange(status: head.status, headers: head.headers) { try await owner.channel.next() }
    }
}
