#if os(WASI)
/// A web page opens no sockets: connecting says so, and an app takes its other way.
final class PlatformSecureTransport: SecureTransport, @unchecked Sendable {
    init(host: String, port: Int) {}
    private static let none = HttpError.network("a web page can't open a TCP connection")
    func connect() async throws { throw Self.none }
    func write(_ bytes: [UInt8]) async throws { throw Self.none }
    func read(upTo count: Int) async throws -> [UInt8] { throw Self.none }
    func close() {}
}
#endif
