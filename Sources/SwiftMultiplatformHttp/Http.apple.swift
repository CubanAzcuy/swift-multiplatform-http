#if canImport(Darwin)
import Foundation

/// URLSession, with nothing stored: no cache, no cookies.
public struct PlatformHttp: HttpClient {
    public init() {}
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        (c.urlCache, c.httpCookieStorage, c.httpShouldSetCookies, c.requestCachePolicy) = (nil, nil, false, .reloadIgnoringLocalCacheData)
        return URLSession(configuration: c)
    }()

    public func exchange(_ request: HttpRequest) async throws -> HttpExchange {
        guard let url = URL(string: request.url) else { throw HttpError.invalidRequest("bad URL: \(withoutLogin(request.url))") }
        var r = URLRequest(url: url)
        r.httpMethod = request.method
        r.httpBody = request.body.map { Data($0) }
        r.timeoutInterval = request.readTimeout
        for f in request.headers.fields { r.addValue(f.value, forHTTPHeaderField: f.name) }
        let channel = HttpChannel(callTimeout: request.callTimeout)
        let task = Self.session.dataTask(with: r), call = AppleCall(channel, task)
        task.delegate = call
        channel.connect(room: { call.room(left: $0) }, stop: { task.cancel() })
        task.resume()
        return try await channel.exchange()
    }
}

private final class AppleCall: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let channel: HttpChannel
    private weak var task: URLSessionTask?
    private let lock = NSLock()
    private var paused = false
    init(_ channel: HttpChannel, _ task: URLSessionTask) { (self.channel, self.task) = (channel, task) }

    func room(left: Int) {
        lock.withLock { if paused && left < 4 { paused = false; task?.resume() } }
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let r = response as! HTTPURLResponse
        channel.receive(status: r.statusCode, headers: HttpHeaders(r.allHeaderFields.map { ("\($0.key)", "\($0.value)") }))
        completionHandler(.allow)
    }
    /// Redirects are followed by the shared code.
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { if channel.receive([UInt8](data)) >= 8 && !paused { paused = true; dataTask.suspend() } }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        channel.finish(error.map { e in (e as? URLError)?.code == .timedOut ? HttpError.timeout : HttpError.network(e.localizedDescription) })
    }
}
#endif
