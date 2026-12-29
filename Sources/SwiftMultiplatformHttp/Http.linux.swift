#if os(Linux)
import CSwiftMultiplatformCurl
import SwiftMultiplatformFoundation
import Glibc

private let curlStarted: Void = { curl_global_init(Int(CURL_GLOBAL_DEFAULT)) }()

/// libcurl, one thread per running request.
public struct PlatformHttp: HttpClient {
    public init() {}
    public func exchange(_ request: HttpRequest) async throws -> HttpExchange {
        _ = curlStarted
        let channel = HttpChannel(callTimeout: request.callTimeout)
        let call = CurlCall(channel, request)
        channel.connect(room: { _ in call.wake.signal() }, stop: { call.stopped = true; call.wake.signal() })
        DispatchQueue(label: "compose.http").async { call.run() }
        return try await channel.exchange()
    }
}

private final class CurlCall: @unchecked Sendable {
    let channel: HttpChannel, request: HttpRequest
    let wake = DispatchSemaphore(value: 0)
    var stopped = false     // set from another thread, only ever to true
    private var curl: UnsafeMutableRawPointer!
    private var headers = HttpHeaders()
    private var lastData = 0.0, moved: curl_off_t = -1
    private var timedOut = false, connected = false

    init(_ channel: HttpChannel, _ request: HttpRequest) { (self.channel, self.request) = (channel, request) }

    private func now() -> Double { var t = timespec(); clock_gettime(CLOCK_MONOTONIC, &t); return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    func run() {
        curl = curl_easy_init()
        defer { curl_easy_cleanup(curl) }
        func set(_ o: CURLoption, _ v: Int) { compose_setopt_long(curl, o, v) }
        func set(_ o: CURLoption, _ v: String) { _ = v.withCString { compose_setopt_string(curl, o, $0) } }
        set(CURLOPT_URL, request.url)
        set(CURLOPT_PROTOCOLS_STR, "http,https")
        set(CURLOPT_NOSIGNAL, 1)
        set(CURLOPT_CONNECTTIMEOUT_MS, Int(request.connectTimeout * 1000))
        set(CURLOPT_ACCEPT_ENCODING, "")     // decodes what curl can, also when the request names the encodings itself
        if request.method == "HEAD" { set(CURLOPT_NOBODY, 1) }
        if let body = request.body {
            set(CURLOPT_POSTFIELDSIZE, body.count)
            body.withUnsafeBytes { _ = compose_setopt_pointer(curl, CURLOPT_COPYPOSTFIELDS, UnsafeMutableRawPointer(mutating: $0.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!)) }
        } else if ["POST", "PUT", "PATCH"].contains(request.method) {
            set(CURLOPT_POSTFIELDSIZE, 0)
            set(CURLOPT_COPYPOSTFIELDS, "")
        }
        if request.method != "HEAD" { set(CURLOPT_CUSTOMREQUEST, request.method) }

        var list: UnsafeMutablePointer<curl_slist>? = curl_slist_append(nil, "Expect:")
        for f in request.headers.fields { list = curl_slist_append(list, f.value.isEmpty ? "\(f.name);" : "\(f.name): \(f.value)") }
        defer { curl_slist_free_all(list) }
        compose_setopt_pointer(curl, CURLOPT_HTTPHEADER, UnsafeMutableRawPointer(list))

        let me = Unmanaged.passUnretained(self).toOpaque()
        compose_setopt_pointer(curl, CURLOPT_HEADERDATA, me)
        compose_setopt_data(curl, CURLOPT_HEADERFUNCTION) { p, size, n, me in
            Unmanaged<CurlCall>.fromOpaque(me!).takeUnretainedValue().header(UnsafeRawBufferPointer(start: p, count: size * n))
        }
        compose_setopt_pointer(curl, CURLOPT_WRITEDATA, me)
        compose_setopt_data(curl, CURLOPT_WRITEFUNCTION) { p, size, n, me in
            Unmanaged<CurlCall>.fromOpaque(me!).takeUnretainedValue().body(UnsafeRawBufferPointer(start: p, count: size * n))
        }
        set(CURLOPT_NOPROGRESS, 0)
        compose_setopt_pointer(curl, CURLOPT_XFERINFODATA, me)
        compose_setopt_progress(curl) { me, _, downloaded, _, uploaded in
            Unmanaged<CurlCall>.fromOpaque(me!).takeUnretainedValue().tick(downloaded + uploaded)
        }

        lastData = now()
        let code = curl_easy_perform(curl)
        if timedOut || code == CURLE_OPERATION_TIMEDOUT { channel.finish(HttpError.timeout) }
        else if code == CURLE_PARTIAL_FILE { channel.finish(HttpError.truncated) }
        else if code != CURLE_OK { channel.finish(HttpError.network(String(cString: curl_easy_strerror(code)))) }
        else { channel.finish() }
    }

    private func header(_ b: UnsafeRawBufferPointer) -> Int {
        lastData = now()
        let line = String(decoding: b.prefix { $0 != 13 && $0 != 10 }, as: UTF8.self)
        if line.hasPrefix("HTTP/") {
            headers = HttpHeaders()
        } else if line.isEmpty {
            var status = 0
            compose_status(curl, &status)
            if status >= 200 { channel.receive(status: status, headers: headers) }     // 1xx: another head follows
        } else if let colon = line.firstIndex(of: ":") {
            var value = line[line.index(after: colon)...].drop { $0 == " " || $0 == "\t" }
            while value.last == " " || value.last == "\t" { value.removeLast() }
            headers.add(String(line[..<colon]), String(value))
        }
        return b.count
    }

    private func body(_ b: UnsafeRawBufferPointer) -> Int {
        if stopped { return 0 }
        channel.receive([UInt8](b))
        // The reader is behind. Asked anew after each wake: parts taken before signalled too.
        while channel.waitingParts >= 4 && !stopped { wake.wait() }
        lastData = now()
        return stopped ? 0 : b.count
    }

    /// Called often, also while nothing arrives: the place to cancel and to notice silence.
    private func tick(_ total: curl_off_t) -> Int32 {
        if total != moved { moved = total; lastData = now() }
        // Connecting has a limit of its own. The silence counts from when the request could go out.
        if !connected && compose_pretransfer(curl) > 0 { connected = true; lastData = now() }
        let limit = connected ? request.readTimeout : max(request.readTimeout, request.connectTimeout)
        if now() - lastData > limit { timedOut = true; return 1 }
        return stopped ? 1 : 0
    }
}
#endif
