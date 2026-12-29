#if os(Android)
import Android
import SwiftMultiplatformFoundation

// SSLSocket on the threads of http/SocketEngine.kt, which answers each call once.

nonisolated(unsafe) private var engine: jclass?
nonisolated(unsafe) private var connectID: jmethodID?, writeID: jmethodID?, readID: jmethodID?, closeID: jmethodID?

private let lock = NSLock()
nonisolated(unsafe) private var sockets: [jlong: SocketCalls] = [:]
nonisolated(unsafe) private var lastSocket: jlong = 0

@_cdecl("Java_dev_swiftmultiplatform_http_SocketEngine_start")
public func httpSocketStart(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass) {
    let f = e.pointee!.pointee
    engine = f.NewGlobalRef!(e, cls)
    connectID = f.GetStaticMethodID!(e, cls, "connect", "(JJLjava/lang/String;I)V")
    writeID = f.GetStaticMethodID!(e, cls, "write", "(JJ[B)V")
    readID = f.GetStaticMethodID!(e, cls, "read", "(JJI)V")
    closeID = f.GetStaticMethodID!(e, cls, "close", "(J)V")
}

final class PlatformSecureTransport: SecureTransport, @unchecked Sendable {
    private let host: String, port: Int, socket: jlong
    private let calls = SocketCalls()

    init(host: String, port: Int) {
        (self.host, self.port) = (host, port)
        socket = lock.withLock { lastSocket += 1; return lastSocket }
        lock.withLock { sockets[socket] = calls }
    }
    func connect() async throws {
        guard engine != nil else { throw HttpError.network("HttpStart did not run: is it in the merged manifest?") }
        _ = try await calls.call { id in
            withJava { e, f in
                let u = Array(host.utf16), name = u.withUnsafeBufferPointer { f.NewString!(e, $0.baseAddress, jsize($0.count)) }
                f.CallStaticVoidMethodA!(e, engine!, connectID!, [jvalue(j: socket), jvalue(j: id), jvalue(l: name), jvalue(i: jint(port))])
            }
        }
    }
    func write(_ bytes: [UInt8]) async throws {
        _ = try await calls.call { id in
            withJava { e, f in
                let a = f.NewByteArray!(e, jsize(bytes.count))!
                bytes.withUnsafeBytes { f.SetByteArrayRegion!(e, a, 0, jsize(bytes.count), $0.bindMemory(to: jbyte.self).baseAddress) }
                f.CallStaticVoidMethodA!(e, engine!, writeID!, [jvalue(j: socket), jvalue(j: id), jvalue(l: a)])
            }
        }
    }
    func read(upTo count: Int) async throws -> [UInt8] {
        try await calls.call { id in
            withJava { e, f in f.CallStaticVoidMethodA!(e, engine!, readID!, [jvalue(j: socket), jvalue(j: id), jvalue(i: jint(count))]) }
        }
    }
    func close() {
        if !calls.end() { return }
        _ = lock.withLock { sockets.removeValue(forKey: socket) }
        if engine != nil { withJava { e, f in f.CallStaticVoidMethodA!(e, engine!, closeID!, [jvalue(j: socket)]) } }
    }
}

@_cdecl("Java_dev_swiftmultiplatform_http_SocketEngine_answer")
public func httpSocketAnswer(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ socket: jlong, _ id: jlong, _ bytes: jbyteArray?, _ count: jint, _ error: jstring?) {
    let result: Result<[UInt8], Error>
    if let error {
        result = .failure(HttpError.network(string(e, error)))
    } else if let bytes, count > 0 {
        let f = e.pointee!.pointee
        result = .success([UInt8](unsafeUninitializedCapacity: Int(count)) { b, c in
            b.withMemoryRebound(to: jbyte.self) { f.GetByteArrayRegion!(e, bytes, 0, count, $0.baseAddress) }; c = Int(count)
        })
    } else {
        result = .success([])
    }
    lock.withLock { sockets[socket] }?.answer(id, result)
}
#endif
