#if os(Linux)
import CSwiftMultiplatformCurl
import SwiftMultiplatformFoundation
import Glibc

/// libcurl makes the connection and its TLS (it checks the certificate and the host's name) and then hands the bytes over as they are.
final class PlatformSecureTransport: SecureTransport, @unchecked Sendable {
    private let calls = SocketCalls()
    private let line: CurlLine
    private let queue = DispatchQueue(label: "compose.socket")     // curl's handle is for one thread at a time

    init(host: String, port: Int) { line = CurlLine("https://\(host):\(port)") }

    private func run(_ work: @escaping @Sendable (CurlLine) throws -> [UInt8]) async throws -> [UInt8] {
        try await calls.call { id in
            queue.async { [calls, line] in calls.answer(id, Result { try work(line) }) }
        }
    }
    func connect() async throws { _ = try await run { try $0.connect(); return [] } }
    func write(_ bytes: [UInt8]) async throws { _ = try await run { try $0.write(bytes); return [] } }
    func read(upTo count: Int) async throws -> [UInt8] { try await run { try $0.read(count) } }
    func close() {
        if !calls.end() { return }
        line.stopped = true
        queue.async { [line] in line.free() }
    }
}

private final class CurlLine: @unchecked Sendable {
    let url: String
    var stopped = false     // set from another thread, only ever to true
    private var curl: UnsafeMutableRawPointer?
    init(_ url: String) { self.url = url }

    private func check(_ code: CURLcode) throws {
        if code != CURLE_OK { throw HttpError.network(String(cString: curl_easy_strerror(code))) }
    }
    func connect() throws {
        _ = curlStarted
        curl = curl_easy_init()
        guard let curl else { throw HttpError.network("curl did not start") }
        _ = url.withCString { compose_setopt_string(curl, CURLOPT_URL, $0) }
        compose_setopt_long(curl, CURLOPT_CONNECT_ONLY, 1)
        compose_setopt_long(curl, CURLOPT_SSL_ENABLE_ALPN, 0)     // it is not HTTP that follows
        compose_setopt_long(curl, CURLOPT_NOSIGNAL, 1)
        compose_setopt_long(curl, CURLOPT_NOPROGRESS, 0)
        compose_setopt_pointer(curl, CURLOPT_XFERINFODATA, Unmanaged.passUnretained(self).toOpaque())
        compose_setopt_progress(curl) { me, _, _, _, _ in Unmanaged<CurlLine>.fromOpaque(me!).takeUnretainedValue().stopped ? 1 : 0 }
        try check(curl_easy_perform(curl))
    }
    func write(_ bytes: [UInt8]) throws {
        var at = 0
        while at < bytes.count {
            var n = 0
            let code = bytes.withUnsafeBytes { curl_easy_send(curl, $0.baseAddress! + at, $0.count - at, &n) }
            if code == CURLE_AGAIN { try wait(POLLOUT); continue }
            try check(code)
            at += n
        }
    }
    func read(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        while true {
            var n = 0
            let code = buffer.withUnsafeMutableBytes { curl_easy_recv(curl, $0.baseAddress!, $0.count, &n) }
            if code == CURLE_AGAIN { try wait(POLLIN); continue }
            try check(code)
            return Array(buffer[..<n])
        }
    }
    /// A tenth of a second at most, then the caller tries again: TLS may need the other direction.
    private func wait(_ events: Int32) throws {
        if stopped { throw HttpError.network("the connection is closed") }
        var p = pollfd(fd: compose_socket(curl), events: Int16(events), revents: 0)
        _ = poll(&p, 1, 100)
    }
    func free() {
        if let curl { curl_easy_cleanup(curl) }
        curl = nil
    }
}
#endif
