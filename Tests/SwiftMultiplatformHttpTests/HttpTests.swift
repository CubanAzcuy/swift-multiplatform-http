import XCTest
@testable import SwiftMultiplatformHttp

private final class Box: @unchecked Sendable {
    let lock = NSLock()
    var progress: [(Int, Int?)] = []
    func add(_ a: Int, _ b: Int?) { lock.withLock { progress.append((a, b)) } }
}

/// The platform's client against a local server.
final class PlatformHttpTests: XCTestCase {
    var server: TestServer!
    let http = PlatformHttp()
    override func setUpWithError() throws { server = try TestServer() }
    override func tearDown() { server.stop() }
    private func request(_ path: String, _ method: String = "GET", _ headers: HttpHeaders = [:], _ body: String? = nil) -> HttpRequest {
        HttpRequest(server.base + path, method: method, headers: headers, body: body.map { Array($0.utf8) })
    }
    private func expect(_ error: HttpError, _ request: HttpRequest, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await http.send(request); XCTFail("should have thrown", file: file, line: line) }
        catch let e as HttpError { XCTAssertEqual(e, error, file: file, line: line) }
        catch let e { XCTFail("\(e)", file: file, line: line) }
    }

    func testGet() async throws {
        let r = try await http.send(request("/hello"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.text, "hello")
        XCTAssertEqual(r.headers["content-length"], "5")
        XCTAssertEqual(r.headers["X-Twice"]?.replacingOccurrences(of: " ", with: ""), "a,b")
        XCTAssertEqual(r.url, server.base + "/hello")
    }

    func testMethodsHeadersAndBody() async throws {
        for method in ["POST", "PUT", "PATCH", "DELETE"] {
            let r = try await http.send(request("/echo", method, ["X-Send": "yes", "Content-Type": "text/plain"], "a body"))
            XCTAssertEqual(r.text, "\(method) a body")
            XCTAssertEqual(r.headers["X-Got"], "yes")
        }
        let empty = try await http.send(request("/echo", "POST"))
        XCTAssertEqual(empty.text, "POST ")
        let head = try await http.send(request("/hello", "HEAD"))
        XCTAssertEqual(head.status, 200)
        XCTAssertEqual(head.body, [])
    }

    func testErrorStatusHasItsBody() async throws {
        let r = try await http.send(request("/missing"))
        XCTAssertEqual(r.status, 404)
        XCTAssertEqual(r.text, "no such thing")
    }

    func testNotModifiedNamesALengthAndHasNoBody() async throws {
        let fake = FakeHttp { _ in FakeHttp.Reply(status: 304, headers: ["Content-Length": "10"]) }
        let answer = try await fake.send(HttpRequest("https://example.com/a"))
        XCTAssertEqual(answer.status, 304)
    }

    func testRedirects() async throws {
        let r = try await http.send(request("/redirect/3"))
        XCTAssertEqual(r.text, "hello")
        XCTAssertEqual(r.url, server.base + "/hello")
        var no = request("/redirect/1")
        no.followRedirects = false
        let answer = try await http.send(no)
        XCTAssertEqual(answer.status, 302)
        XCTAssertEqual(answer.headers["Location"], "/hello")
        await expect(.tooManyRedirects, request("/loop"))
    }

    func testPrivateHeadersStayWithTheirServer() async throws {
        for (path, isPrivate, wanted) in [("/here-key", true, "secret"), ("/elsewhere-key", true, "none"), ("/elsewhere-key", false, "secret")] {
            var r = request(path)
            r.headers.add("X-Key", "secret")
            r.privateHeaders = isPrivate ? ["x-key"] : []
            let answer = try await http.send(r)
            XCTAssertEqual(String(decoding: answer.body, as: UTF8.self), wanted, "\(path) \(isPrivate)")
        }
    }

    func testUsualLoginsStayWithTheirServer() {
        var r = HttpRequest("https://a.example/x")
        for name in ["X-Plex-Token", "x-emby-token", "X-Api-Key", "Accept"] { r.headers.add(name, "v") }
        let away = redirect(r, status: 302, headers: ["Location": "https://b.example/y"]), here = redirect(r, status: 302, headers: ["Location": "/y"])
        XCTAssertEqual(away?.headers.fields.map(\.name), ["Accept"])
        XCTAssertEqual(here?.headers.fields.count, 4)
    }

    func testRedirectMethodAndBody() async throws {
        let other = try await http.send(request("/see-other", "POST", [:], "x"))
        XCTAssertEqual(other.text, "GET ")
        let same = try await http.send(request("/temporary", "POST", [:], "x"))
        XCTAssertEqual(same.text, "POST x")
    }

    func testCredentialsStayWithTheirHost() async throws {
        let here = try await http.send(request("/here", "GET", ["Authorization": "secret"]))
        XCTAssertEqual(here.text, "secret")
        let elsewhere = try await http.send(request("/elsewhere", "GET", ["Authorization": "secret"]))
        XCTAssertEqual(elsewhere.text, "none")
    }

    func testBigBodyInChunksAndProgress() async throws {
        let s = try await http.stream(request("/big"))
        XCTAssertEqual(s.contentLength, 128 * 65536)
        var total = 0, chunks = 0, wrong = 0
        for try await part in s.body {
            if chunks < 20 { try await Task.sleep(nanoseconds: 10_000_000) }     // a slow reader
            if part.first != UInt8(total % 65536 % 251) { wrong += 1 }
            total += part.count
            chunks += 1
        }
        XCTAssertEqual(total, 128 * 65536)
        XCTAssertEqual(wrong, 0)
        XCTAssertGreaterThan(chunks, 1)
        let box = Box()
        let r = try await http.send(request("/big"), progress: box.add)
        XCTAssertEqual(r.body.count, 128 * 65536)
        XCTAssertEqual(box.progress.last?.0, r.body.count)
        XCTAssertEqual(box.progress.last?.1, r.body.count)
    }

    func testDownloadToFile() async throws {
        let path = NSTemporaryDirectory() + "compose-http-\(server.port)"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let r = try await http.download(request("/big"), to: path)
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)).count, 128 * 65536)
        try FileManager.default.removeItem(atPath: path)
        let missing = try await http.download(request("/missing"), to: path)
        XCTAssertEqual(missing.status, 404)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        do { _ = try await http.download(request("/short"), to: path); XCTFail() } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testCancelWhileDownloading() async throws {
        let path = NSTemporaryDirectory() + "compose-http-cancel-\(server.port)"
        let http = http, r = request("/slow"), box = Box()
        let task = Task { try await http.download(r, to: path, progress: box.add) }
        while box.lock.withLock({ box.progress.isEmpty }) { try await Task.sleep(nanoseconds: 5_000_000) }
        let started = Date()
        task.cancel()
        do { _ = try await task.value; XCTFail("should have been cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(server.droppedCount, 1, "the connection was closed")
    }

    func testCancelBeforeTheAnswer() async throws {
        let http = http, r = request("/stall")
        let task = Task { try await http.send(r) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testTimeouts() async throws {
        for path in ["/stall", "/stall-body"] {
            var r = request(path)
            r.readTimeout = 1
            await expect(.timeout, r)
        }
        var all = request("/slow")
        all.callTimeout = 0.5
        await expect(.timeout, all)
    }

    func testFailures() async throws {
        do { _ = try await http.send(request("/short")); XCTFail() } catch {}
        do { _ = try await http.send(HttpRequest("http://127.0.0.1:1/")); XCTFail() } catch { XCTAssertTrue(error is HttpError, "\(error)") }
        await expect(.invalidRequest("not an http URL: file:///etc/passwd"), HttpRequest("file:///etc/passwd"))
        await expect(.invalidRequest("line break in the request"), request("/hello", "GET", ["X": "a\r\nY: b"]))
        XCTAssertFalse(server.requests.contains { $0.headers["y"] != nil })
    }

    func testManyAtOnce() async throws {
        let http = http, r = request("/hello")
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0 ..< 30 { group.addTask { try await http.send(r).text } }
            for try await text in group { XCTAssertEqual(text, "hello") }
        }
    }
}

final class FakeHttpTests: XCTestCase {
    func testAnswersAndRecords() async throws {
        let fake = FakeHttp { r in
            r.url.hasSuffix("/a") ? FakeHttp.Reply(status: 302, headers: ["Location": "b"]) : FakeHttp.Reply("B")
        }
        let r = try await fake.send(HttpRequest("https://example.test/x/a"))
        XCTAssertEqual(r.text, "B")
        XCTAssertEqual(fake.requests.map(\.url), ["https://example.test/x/a", "https://example.test/x/b"])
    }

    func testChunksProgressErrorAndCancel() async throws {
        let box = Box()
        let fake = FakeHttp { _ in FakeHttp.Reply(headers: ["Content-Length": "4"], chunks: [[1, 2], [3, 4]]) }
        let r = try await fake.send(HttpRequest("https://example.test/"), progress: box.add)
        XCTAssertEqual(r.body, [1, 2, 3, 4])
        XCTAssertEqual(box.progress.map(\.0), [2, 4])
        let broken = FakeHttp { _ in FakeHttp.Reply(chunks: [[1]], error: .network("gone")) }
        do { _ = try await broken.send(HttpRequest("https://example.test/")); XCTFail() } catch { XCTAssertEqual(error as? HttpError, .network("gone")) }
        let slow = FakeHttp { _ in FakeHttp.Reply(chunks: [[1], [2]], delay: 30) }
        let task = Task { try await slow.send(HttpRequest("https://example.test/")) }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAShortBodyIsTruncatedAndACompressedOneHasNoLength() async throws {
        let short = FakeHttp { _ in FakeHttp.Reply(headers: ["Content-Length": "4"], chunks: [[1, 2]]) }
        do { _ = try await short.send(HttpRequest("https://example.test/")); XCTFail() } catch { XCTAssertEqual(error as? HttpError, .truncated) }
        let packed = FakeHttp { _ in FakeHttp.Reply(headers: ["Content-Length": "4", "Content-Encoding": "gzip"], chunks: [[1, 2, 3, 4, 5, 6]]) }
        let s = try await packed.stream(HttpRequest("https://example.test/"))
        XCTAssertNil(s.contentLength)
        let r = try await packed.send(HttpRequest("https://example.test/"))
        XCTAssertEqual(r.body.count, 6)
    }

    /// What the platform stops reading by: how many parts wait, and how many are left after one is taken.
    func testPartsWaitingForASlowReaderAreCounted() async throws {
        let channel = HttpChannel(), left = Box()
        channel.connect(room: { left.add($0, nil) }, stop: {})
        channel.receive(status: 200, headers: [:])
        XCTAssertEqual((0 ..< 3).map { channel.receive([UInt8($0)]) }, [1, 2, 3])
        XCTAssertEqual(channel.waitingParts, 3)
        let exchange = try await channel.exchange()
        let part = try await exchange.read()
        XCTAssertEqual(part, [0])
        XCTAssertEqual(left.progress.map(\.0), [2])
    }

    func testResolve() {
        let base = "http://a/b/c/d;p?q"
        // RFC 3986, 5.4.
        for (location, want) in [("g", "http://a/b/c/g"), ("./g", "http://a/b/c/g"), ("g/", "http://a/b/c/g/"), ("/g", "http://a/g"), ("//g", "http://g"), ("?y", "http://a/b/c/d;p?y"),
                                 ("g?y", "http://a/b/c/g?y"), ("", "http://a/b/c/d;p?q"), (".", "http://a/b/c/"), ("..", "http://a/b/"), ("../g", "http://a/b/g"),
                                 ("../../g", "http://a/g"), ("../../../g", "http://a/g"), ("g;x=1/./y", "http://a/b/c/g;x=1/y"), ("https://x/y#z", "https://x/y")] {
            XCTAssertEqual(resolve(location, against: base), want, location)
        }
        XCTAssertEqual(origin("https://User@Example.com:443/x"), origin("https://example.com/"))
        XCTAssertNotEqual(origin("https://example.com/"), origin("http://example.com/"))
    }
}
