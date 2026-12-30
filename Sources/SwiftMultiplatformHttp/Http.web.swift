#if os(WASI)
import JavaScriptKit
import SwiftMultiplatformFoundation

/// The browser's `fetch`, with nothing stored: no cache, no cookies (unless `HttpRequest.sendsOwnCookies`), and the page's address is not
/// sent along.
///
/// What a web page can't do differently:
/// - The browser follows redirects itself, and would take a login along to wherever they lead. So a request with `Authorization`, `Cookie`, one of
///   the usual login headers or a name in `privateHeaders` follows none: the redirect is `HttpError.redirects`, as it is with `followRedirects`
///   false, because a page is not told where a redirect leads. Other requests follow, by the browser's own rules.
///   A redirect whose answer doesn't allow the page (no CORS headers), or one of the browser's preflight, can't be told from an unreachable
///   server: both are "Couldn't reach".
/// - Another origin must allow the call (CORS), and only lets the page read the answer's headers it names.
/// - `connectTimeout` has no meaning of its own: connecting counts as silence, as on Apple.
/// - Some headers are the browser's alone (`User-Agent`, `Cookie`, `Host` and more): they are dropped without a word.
/// - A page that is being left (or is hidden) is given no more time. A small request made then is sent with `keepalive`, so that it still
///   arrives: a player's "stopped here", say.
public struct PlatformHttp: HttpClient {
    public init() {}

    public func exchange(_ request: HttpRequest) async throws -> HttpExchange {
        let channel = HttpChannel(callTimeout: request.callTimeout)
        let call = try WebCall(request, channel)
        channel.connect(pull: { call.pull() }, stop: { call.abort() })
        call.start()
        return try await channel.exchange()
    }
}

/// Whether the page is hidden or being left.
private final class PageLeaving: @unchecked Sendable {
    nonisolated(unsafe) static let shared = PageLeaving()
    /// The browser gives all `keepalive` requests in flight 64 KB together.
    static let mostBytes = 16 * 1024
    private var leaving = false
    private var closures: [JSClosure] = []

    var now: Bool { leaving || JSObject.global.document.object?.visibilityState.string == "hidden" }

    private init() {
        guard let window = JSObject.global.window.object, let listen = window.addEventListener.function else { return }
        for (type, value) in [("pagehide", true), ("pageshow", false)] {
            let closure = JSClosure { [unowned self] _ in
                leaving = value
                return .undefined
            }
            closures.append(closure)
            // Capturing, so that it runs before the app's own.
            _ = listen(this: window, type, closure, true)
        }
    }
}

/// One `fetch`. A page has one thread, which is what makes it `Sendable`.
private final class WebCall: @unchecked Sendable {
    private let channel: HttpChannel
    private let address: String
    private let options: JSObject
    private let controller: JSObject
    private let silence: Double
    private let bodyBytes: Int
    private var reader: JSObject?
    private var timer: (handle: JSValue, closure: JSClosure)?

    init(_ request: HttpRequest, _ channel: HttpChannel) throws {
        self.channel = channel
        address = request.url
        bodyBytes = request.body?.count ?? 0
        silence = request.readTimeout
        // Listened for from the first request on, so that it is known before the app's own listeners ask for anything.
        _ = PageLeaving.shared
        controller = JSObject.global.AbortController.function!.new()
        options = JSObject.global.Object.function!.new()
        options.method = .string(request.method)
        options.signal = controller.signal
        options.cache = "no-store"
        options.credentials = .string(request.sendsOwnCookies ? "same-origin" : "omit")
        options.referrerPolicy = "no-referrer"
        options.redirect = .string(request.followRedirects && !carriesLogin(request) ? "follow" : "manual")
        let headers = JSObject.global.Headers.function!.new()
        for field in request.headers.fields {
            // The browser refuses a name or value with characters a header can't have. Its words would repeat the value.
            do { _ = try headers.throwing.append!(field.name, field.value) } catch { throw HttpError.invalidRequest("a header the browser refuses: \(field.name)") }
        }
        options.headers = .object(headers)
        if let body = request.body {
            guard !["GET", "HEAD"].contains(request.method.uppercased()) else { throw HttpError.invalidRequest("a browser sends no body with \(request.method)") }
            options.body = .object(JSTypedArray<UInt8>(body).jsObject)
        }
    }

    func start() {
        // Decided now, not when the request was made: it may have waited in a queue until the page was left.
        if bodyBytes <= PageLeaving.mostBytes && PageLeaving.shared.now { options.keepalive = .boolean(true) }
        arm()
        // `fetch` answers with a promise also for what it refuses, so nothing is thrown here.
        let promise = JSObject.global.fetch!(address, options).object!
        then(promise, { [self] in answer($0.object!) }, { [self] in fail($0) })
    }

    /// The reader wants the next part of the body.
    func pull() {
        guard let reader else { return }
        arm()
        then(reader.read!().object!, { [self] result in
            disarm()
            guard let result = result.object else { return }
            if result.done.boolean == true {
                channel.finish()
            } else if let chunk = result.value.object {
                channel.receive(JSTypedArray<UInt8>(unsafelyWrapping: chunk).withUnsafeBytes { [UInt8]($0) })
            }
        }, { [self] in fail($0) })
    }

    /// Cancelled, too late, or dropped.
    func abort() {
        disarm()
        _ = controller.abort!()
    }

    private func answer(_ response: JSObject) {
        disarm()
        if response.type.string == "opaqueredirect" {
            return end(HttpError.redirects)
        }
        var headers = HttpHeaders()
        let entries = JSObject.global.Array.object!.from!(response.headers).object!
        for i in 0 ..< Int(entries.length.number!) {
            let entry = entries[i].object!
            headers.add(entry[0].string!, entry[1].string!)
        }
        // The length of a compressed answer is not that of the body the browser hands over, and `Content-Encoding` can't always be read to
        // tell. The browser itself fails an answer that is cut off.
        if let method = options.method.string, method.uppercased() != "HEAD" { headers.remove("Content-Length") }
        if let body = response.body.object {
            reader = body.getReader!().object!
            channel.receive(status: Int(response.status.number!), headers: headers)
        } else {
            channel.receive(status: Int(response.status.number!), headers: headers)
            channel.finish()
        }
    }

    /// What `fetch` or the reader rejected with. A page is told no more than that it failed, and the browser's words can repeat the whole address.
    private func fail(_ reason: JSValue) {
        disarm()
        let host = origin(address)
        end(HttpError.network("Couldn't reach \(host). The device may be offline, the server may be down, or the browser blocked the call "
            + "(the server doesn't allow web pages to call it, or it is http and this page is https). A web page can't tell these apart."))
    }

    private func end(_ error: HttpError) {
        disarm()
        channel.stop(error)
    }

    private func arm() {
        disarm()
        let late = JSClosure { [weak self] _ in
            self?.channel.stop(HttpError.timeout)
            return .undefined
        }
        timer = (JSObject.global.setTimeout!(late, max(0, min(silence, 2_000_000)) * 1000), late)
    }

    private func disarm() {
        guard let timer else { return }
        _ = JSObject.global.clearTimeout!(timer.handle)
        self.timer = nil
    }

    /// One of the two runs, once; both are let go of then.
    private func then(_ promise: JSObject, _ success: @escaping (JSValue) -> Void, _ failure: @escaping (JSValue) -> Void) {
        var closures: (JSClosure, JSClosure)?
        let done = JSClosure { arguments in
            success(arguments.first ?? .undefined)
            closures = nil
            return .undefined
        }
        let failed = JSClosure { arguments in
            failure(arguments.first ?? .undefined)
            closures = nil
            return .undefined
        }
        closures = (done, failed)
        _ = closures
        _ = promise.then!(done, failed)
    }
}
#endif
