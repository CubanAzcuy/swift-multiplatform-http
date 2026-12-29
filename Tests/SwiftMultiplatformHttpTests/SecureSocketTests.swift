import XCTest
@testable import SwiftMultiplatformHttp

final class SecureSocketTests: XCTestCase {
    private func error(_ work: () async throws -> Void) async -> Error? {
        do { try await work(); return nil } catch { return error }
    }

    func testLinesGoBothWays() async throws {
        let server = FakeSecureTransport(greeting: ["220 hello"]) { $0 == "QUIT" ? nil : $0 == "EHLO me" ? ["250-one", "250 two"] : [] }
        let s = SecureSocket(server)
        var line = try await s.readLine()
        XCTAssertEqual(line, "220 hello")
        try await s.write("EHLO ")
        try await s.write("me\r\n")
        line = try await s.readLine()
        XCTAssertEqual(line, "250-one")
        let part = try await s.read(upTo: 3)
        XCTAssertEqual(part, Array("250".utf8))
        line = try await s.readLine()
        XCTAssertEqual(line, " two")
        try await s.write("QUIT\r\n")
        line = try await s.readLine()
        XCTAssertNil(line)
        XCTAssertEqual(server.lines, ["EHLO me", "QUIT"])
    }

    func testSilenceIsATimeoutAndCloses() async throws {
        let server = FakeSecureTransport { _ in [] }
        let s = SecureSocket(server, replyTimeout: 0.1)
        let e = await error { _ = try await s.readLine() }
        XCTAssertEqual(e as? HttpError, .timeout)
        XCTAssertTrue(server.closed)
        let again = await error { try await s.write("x") }
        XCTAssertNotNil(again)
    }

    func testCancellingCloses() async throws {
        let server = FakeSecureTransport { _ in [] }
        let task = Task { _ = try await SecureSocket(server).readLine() }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let e = await error { try await task.value }
        XCTAssertTrue(e is CancellationError, "\(String(describing: e))")
        XCTAssertTrue(server.closed)
    }

    func testALineWithoutEndIsRefused() async throws {
        let s = SecureSocket(FakeSecureTransport(greeting: [String(repeating: "a", count: 200)]) { _ in [] })
        let e = await error { _ = try await s.readLine(limit: 100) }
        XCTAssertNil(e, "it came with its end at once")
        let long = SecureSocket(FakeSecureTransport(greeting: [String(repeating: "a", count: 40000)]) { _ in [] })
        let f = await error { _ = try await long.readLine(limit: 100) }
        XCTAssertNotNil(f)
    }

    func testLettingGoCloses() {
        let server = FakeSecureTransport { _ in [] }
        _ = SecureSocket(server)
        XCTAssertTrue(server.closed)
    }

    func testAWrongAddressIsRefused() async {
        for (host, port) in [("", 465), ("a b", 465), ("host/path", 465), ("host", 0), ("host", 70000)] {
            let e = await error { _ = try await SecureSocket.connect(host: host, port: port) }
            XCTAssertEqual(e as? HttpError, .invalidRequest("\(host):\(port)"))
        }
    }

    /// The test server speaks no TLS, so it stays silent: the connect timeout covers TLS too. After `stop` nobody listens.
    func testNoTLSAndNobodyThere() async throws {
        let server = try TestServer()
        let e = await error { _ = try await SecureSocket.connect(host: "127.0.0.1", port: Int(server.port), connectTimeout: 0.5) }
        XCTAssertEqual(e as? HttpError, .timeout)
        let port = Int(server.port)
        server.stop()
        let f = await error { _ = try await SecureSocket.connect(host: "127.0.0.1", port: port, connectTimeout: 5) }
        guard case .network = f as? HttpError else { return XCTFail("\(String(describing: f))") }
    }

    /// Real servers. Skipped without a network.
    func testRealServers() async throws {
        let s: SecureSocket
        do { s = try await SecureSocket.connect(host: "example.com", port: 443, replyTimeout: 5) }
        catch { throw XCTSkip("no network: \(error)") }
        try await s.write("HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n")
        let first = try await s.readLine()
        XCTAssertTrue(first?.hasPrefix("HTTP/1.1 ") == true, first ?? "nil")
        while let line = try await s.readLine() { if line.isEmpty { break } }
        let end = try await s.readLine()
        XCTAssertNil(end)

        let silent = try await SecureSocket.connect(host: "example.com", port: 443, replyTimeout: 0.3)
        let late = await error { _ = try await silent.readLine() }
        XCTAssertEqual(late as? HttpError, .timeout)

        for host in ["wrong.host.badssl.com", "self-signed.badssl.com", "expired.badssl.com", "untrusted-root.badssl.com"] {
            let e = await error { _ = try await SecureSocket.connect(host: host, port: 443) }
            guard case .network(let why) = e as? HttpError else { XCTFail("\(host): \(String(describing: e))"); continue }
            print("REFUSED|\(host)|\(why)")
        }
    }
}
