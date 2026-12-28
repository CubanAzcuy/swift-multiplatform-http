import SwiftMultiplatformHttp
#if canImport(Darwin)
import Foundation
import Darwin
#elseif os(Android)
import Android
import XCTest
#else
import Foundation
import Glibc
#endif

#if canImport(Darwin)
private let systemSend = Darwin.send
#elseif os(Android)
private let systemSend = Android.send
#else
private let systemSend = Glibc.send
#endif

/// A small HTTP server on 127.0.0.1, one request a connection.
final class TestServer: @unchecked Sendable {
    struct Request { var method = "", path = "", headers: [String: String] = [:], body: [UInt8] = [] }

    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var seen: [Request] = []
    /// Connections the client closed while the server was still writing.
    private var dropped = 0
    var requests: [Request] { lock.withLock { seen } }
    var droppedCount: Int { lock.withLock { dropped } }
    var base: String { "http://127.0.0.1:\(port)" }

    init() throws {
        signal(SIGPIPE, SIG_IGN)
        #if canImport(Darwin) || os(Android)
        let s = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let s = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, length) == 0 && listen(s, 64) == 0 && getsockname(s, $0, &length) == 0 }
        }
        guard ok else { throw HttpError.network("the test server: \(errno)") }
        port = UInt16(bigEndian: a.sin_port)
        fd = s
        DispatchQueue(label: "accept").async { [weak self] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { break }
                DispatchQueue(label: "connection").async { self?.serve(c); close(c) }
            }
        }
    }

    func stop() { shutdown(fd, 2); close(fd) }

    private func serve(_ c: Int32) {
        var data: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 4096)
        func more() -> Bool {
            let n = recv(c, &buffer, buffer.count, 0)
            if n > 0 { data += buffer[..<n] }
            return n > 0
        }
        var end = 0
        while true {
            if let i = data.indices.dropLast(3).first(where: { data[$0 ..< $0 + 4] == [13, 10, 13, 10] }) { end = i; break }
            if !more() { return }
        }
        var r = Request()
        let lines = String(decoding: data[..<end], as: UTF8.self).split(separator: "\r\n", omittingEmptySubsequences: false).map(String.init)
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        (r.method, r.path) = (first[0], first[1])
        for line in lines.dropFirst() {
            let p = line.split(separator: ":", maxSplits: 1)
            r.headers[p[0].lowercased()] = p.count > 1 ? String(p[1].drop { $0 == " " }) : ""
        }
        let length = Int(r.headers["content-length"] ?? "") ?? 0
        while data.count < end + 4 + length { if !more() { return } }
        r.body = Array(data[(end + 4)...])
        lock.withLock { seen.append(r) }
        answer(r, c)
    }

    private func answer(_ r: Request, _ c: Int32) {
        func send(_ bytes: [UInt8]) -> Bool {
            var at = 0
            while at < bytes.count {
                let n = bytes.withUnsafeBytes { b in systemSend(c, b.baseAddress! + at, b.count - at, 0) }
                if n <= 0 { lock.withLock { dropped += 1 }; return false }
                at += n
            }
            return true
        }
        @discardableResult
        func head(_ status: String, _ headers: [String] = [], length: Int? = 0) -> Bool {
            var all = ["HTTP/1.1 " + status, "Connection: close"] + headers
            if let length { all.append("Content-Length: \(length)") }
            return send(Array((all.joined(separator: "\r\n") + "\r\n\r\n").utf8))
        }
        func reply(_ text: String, _ status: String = "200 OK", _ headers: [String] = []) {
            head(status, headers, length: text.utf8.count)
            if r.method != "HEAD" { _ = send(Array(text.utf8)) }
        }
        let path = r.path
        if path == "/hello" { reply("hello", "200 OK", ["X-Twice: a", "X-Twice: b"]) }
        else if path == "/echo" { reply("\(r.method) \(String(decoding: r.body, as: UTF8.self))", "200 OK", ["X-Got: \(r.headers["x-send"] ?? "")"]) }
        else if path == "/missing" { reply("no such thing", "404 Not Found") }
        else if path.hasPrefix("/redirect/") {
            let n = Int(path.dropFirst(10)) ?? 0
            head("302 Found", ["Location: " + (n > 1 ? "/redirect/\(n - 1)" : "/hello")])
        }
        else if path == "/loop" { head("302 Found", ["Location: /loop"]) }
        else if path == "/see-other" { head("303 See Other", ["Location: /echo"]) }
        else if path == "/temporary" { head("307 Temporary Redirect", ["Location: /echo"]) }
        else if path == "/elsewhere" { head("302 Found", ["Location: http://localhost:\(port)/auth"]) }
        else if path == "/here" { head("302 Found", ["Location: auth"]) }
        else if path == "/auth" { reply(r.headers["authorization"] ?? "none") }
        else if path == "/key" { reply(r.headers["x-key"] ?? "none") }
        else if path == "/elsewhere-key" { head("302 Found", ["Location: http://localhost:\(port)/key"]) }
        else if path == "/here-key" { head("302 Found", ["Location: key"]) }
        else if path == "/stall" { sleep(5) }
        else if path == "/stall-body" { head("200 OK", length: 10); _ = send([1, 2, 3]); sleep(5) }
        else if path == "/short" { head("200 OK", length: 10); _ = send([1, 2, 3]) }
        else if path == "/big" || path == "/slow" {
            let part = (0 ..< 65536).map { UInt8($0 % 251) }, count = path == "/big" ? 128 : 100
            head("200 OK", length: part.count * count)
            for _ in 0 ..< count {
                if !send(part) { return }
                if path == "/slow" { usleep(50_000) }
            }
        }
        else { reply("?", "404 Not Found") }
    }
}
