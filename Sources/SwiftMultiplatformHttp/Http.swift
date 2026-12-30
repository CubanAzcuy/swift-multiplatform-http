// A small HTTP client, shaped like OkHttp: a request, a response, and the body as a stream.

#if canImport(Darwin)
import Foundation
#else
import SwiftMultiplatformFoundation
#endif

/// Names are matched without regard to case. Order and repeats are kept, except on Apple: URLSession joins repeated
/// headers with ", " (Set-Cookie too) and gives them no order.
public struct HttpHeaders: ExpressibleByDictionaryLiteral, Sendable, CustomStringConvertible {
    public private(set) var fields: [(name: String, value: String)] = []
    public init() {}
    public init(_ fields: [(String, String)]) { self.fields = fields.map { (name: $0.0, value: $0.1) } }
    public init(dictionaryLiteral elements: (String, String)...) { self.init(elements) }

    /// All values joined with ", ". Setting replaces them; nil removes.
    public subscript(_ name: String) -> String? {
        get { let v = values(name); return v.isEmpty ? nil : v.joined(separator: ", ") }
        set { remove(name); if let newValue { add(name, newValue) } }
    }
    public func values(_ name: String) -> [String] { let n = name.lowercased(); return fields.filter { $0.name.lowercased() == n }.map(\.value) }
    public mutating func add(_ name: String, _ value: String) { fields.append((name, value)) }
    public mutating func remove(_ name: String) { let n = name.lowercased(); fields.removeAll { $0.name.lowercased() == n } }
    public var description: String { fields.map { "\($0.name): \($0.value)" }.joined(separator: "\n") }
}

public struct HttpRequest: Sendable {
    public var url: String
    public var method: String
    public var headers: HttpHeaders
    public var body: [UInt8]?
    /// Seconds. `readTimeout` is the longest silence; `callTimeout` bounds the whole call, redirects and body included.
    /// Apple has no `connectTimeout`: connecting counts as silence there.
    public var connectTimeout: Double = 10, readTimeout: Double = 10
    public var callTimeout: Double? = nil
    public var followRedirects = true
    /// In a web page a request that holds a login follows no redirect either: it fails with `HttpError.redirects`.
    /// Names of headers that hold a login under a name of your own: `Authorization`, `Cookie`, `X-Api-Key` and the like
    /// (`X-Plex-Token`, `X-Emby-Token`) are known. A redirect to another server doesn't get them.
    public var privateHeaders: [String] = []
    /// For a web page calling its own server: the browser sends that server's cookies with the request, and keeps the ones it answers
    /// with. Never to another origin. The other platforms keep no cookies and pay it no attention.
    public var sendsOwnCookies = false

    public init(_ url: String, method: String = "GET", headers: HttpHeaders = [:], body: [UInt8]? = nil) {
        (self.url, self.method, self.headers, self.body) = (url, method, headers, body)
    }
}

public struct HttpResponse: Sendable {
    public var status: Int
    public var headers: HttpHeaders
    /// Where the answer came from, after redirects.
    public var url: String
    public var body: [UInt8]
    public var isSuccessful: Bool { (200 ..< 300).contains(status) }
    public var text: String { String(decoding: body, as: UTF8.self) }
}

public enum HttpError: Error, Equatable, Sendable {
    case invalidRequest(String)
    case timeout
    case network(String)
    case tooManyRedirects
    /// The connection closed before all of the body came.
    case truncated

    /// What a web page throws where it would have to follow a redirect it may not: see `HttpRequest.followRedirects`.
    public static let redirects = HttpError.network("the server redirects, and a web page is not told where to")
}

/// An answer whose body hasn't been read. Dropping it closes the connection.
public struct HttpStream: Sendable {
    public var status: Int
    public var headers: HttpHeaders
    public var url: String
    /// nil when the server didn't say, or compressed the body.
    public var contentLength: Int?
    /// Chunks as they arrive; nothing is read ahead of the loop by more than a few. Cancelling the task closes the connection.
    /// A cancelled loop may just end: call `Task.checkCancellation()` after it before trusting what you got.
    public var body: AsyncThrowingStream<[UInt8], Error>
}

/// One request on the wire, without redirects: what a platform (or a fake) provides.
public struct HttpExchange: Sendable {
    public var status: Int
    public var headers: HttpHeaders
    /// The next part of the body, nil at its end.
    public var read: @Sendable () async throws -> [UInt8]?
    public init(status: Int, headers: HttpHeaders, read: @escaping @Sendable () async throws -> [UInt8]?) {
        (self.status, self.headers, self.read) = (status, headers, read)
    }
}

/// `PlatformHttp` is the real one, `FakeHttp` the one for tests.
public protocol HttpClient: Sendable {
    func exchange(_ request: HttpRequest) async throws -> HttpExchange
}

extension HttpClient {
    /// Sends and follows redirects; the body is read as you loop.
    public func stream(_ request: HttpRequest) async throws -> HttpStream {
        var r = request
        let start = monotonic()
        for _ in 0 ... 20 {     // OkHttp's limit
            try Task.checkCancellation()
            try check(r)
            if let limit = request.callTimeout {
                r.callTimeout = limit - (monotonic() - start)
                if r.callTimeout! <= 0 { throw HttpError.timeout }
            }
            let x = try await exchange(r)
            if r.followRedirects, let next = redirect(r, status: x.status, headers: x.headers) { r = next; continue }
            let length = x.headers["Content-Encoding"].map { $0 == "identity" } ?? true ? x.headers["Content-Length"].flatMap { Int($0) } : nil
            let read = x.read
            // These have no body, whatever length they name (a 304 names that of the unchanged resource).
            let bodiless = r.method == "HEAD" || x.status == 204 || x.status == 304
            return HttpStream(status: x.status, headers: x.headers, url: r.url, contentLength: bodiless ? 0 : length,
                              body: AsyncThrowingStream(unfolding: { try await read() }))
        }
        throw HttpError.tooManyRedirects
    }

    /// The whole answer in memory. `progress` gets bytes so far and the total, if known.
    public func send(_ request: HttpRequest, progress: (@Sendable (Int, Int?) -> Void)? = nil) async throws -> HttpResponse {
        let s = try await stream(request)
        var body: [UInt8] = []
        try await collect(s, progress: progress) { body.append(contentsOf: $0) }
        return HttpResponse(status: s.status, headers: s.headers, url: s.url, body: body)
    }

    /// The body into a file, which appears only when all of it arrived. An unsuccessful status writes nothing and is returned.
    public func download(_ request: HttpRequest, to path: String, progress: (@Sendable (Int, Int?) -> Void)? = nil) async throws -> HttpResponse {
        var r = request
        if r.headers["Accept-Encoding"] == nil { r.headers["Accept-Encoding"] = "identity" }     // so the total is known
        let s = try await stream(r)
        var response = HttpResponse(status: s.status, headers: s.headers, url: s.url, body: [])
        if !response.isSuccessful {
            try await collect(s, progress: nil) { response.body.append(contentsOf: $0) }
            return response
        }
        let file = try DownloadFile(path)
        try await collect(s, progress: progress) { try file.write($0) }
        try file.commit()
        return response
    }

    private func collect(_ s: HttpStream, progress: (@Sendable (Int, Int?) -> Void)?, _ take: ([UInt8]) throws -> Void) async throws {
        var received = 0
        for try await part in s.body {
            try take(part)
            received += part.count
            progress?(received, s.contentLength)
        }
        try Task.checkCancellation()
        if let total = s.contentLength, received < total { throw HttpError.truncated }
    }
}

private func monotonic() -> Double {
    #if os(WASI)            // Swift does not bring in WASI's clock ids
    ProcessInfo.processInfo.systemUptime
    #else
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    #endif
}

private func check(_ r: HttpRequest) throws {
    let url = r.url.lowercased()
    guard url.hasPrefix("http://") || url.hasPrefix("https://") else { throw HttpError.invalidRequest("not an http URL: \(withoutLogin(r.url))") }
    // A line break in a header would let its value add more headers.
    func clean(_ s: String) -> Bool { !s.utf8.contains { $0 == 10 || $0 == 13 || $0 == 0 } }
    guard clean(r.url), clean(r.method), r.headers.fields.allSatisfy({ clean($0.name) && clean($0.value) }) else { throw HttpError.invalidRequest("line break in the request") }
}

/// A new file that takes its name only when all is written.
private final class DownloadFile {
    private let path: String, temp: String
    private let fd: Int32
    private var done = false
    init(_ path: String) throws {
        self.path = path
        temp = path + ".part-" + String(UInt64.random(in: .min ... .max), radix: 16)
        fd = open(temp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if fd < 0 { throw HttpError.invalidRequest("can't create \(temp): errno \(errno)") }
    }
    deinit { close(fd); if !done { unlink(temp) } }
    func write(_ bytes: [UInt8]) throws {
        let n = bytes.withUnsafeBytes { b in
            var at = 0
            while at < b.count {
                #if canImport(Darwin)
                let n = Darwin.write(fd, b.baseAddress! + at, b.count - at)
                #elseif os(Android)
                let n = Android.write(fd, b.baseAddress! + at, b.count - at)
                #elseif os(WASI)
                let n = WASILibc.write(fd, b.baseAddress! + at, b.count - at)
                #else
                let n = Glibc.write(fd, b.baseAddress! + at, b.count - at)
                #endif
                if n < 0 && errno != EINTR { break }
                at += max(0, n)
            }
            return at
        }
        if n != bytes.count { throw HttpError.invalidRequest("can't write \(temp): errno \(errno)") }
    }
    func commit() throws {
        guard fsync(fd) == 0, rename(temp, path) == 0 else { throw HttpError.invalidRequest("can't save \(path): errno \(errno)") }
        done = true
    }
}
