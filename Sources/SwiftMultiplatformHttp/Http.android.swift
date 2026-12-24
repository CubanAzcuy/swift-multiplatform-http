#if os(Android)
import Android
import SwiftMultiplatformFoundation

// HttpURLConnection on the threads of http/HttpEngine.kt, which calls back with each step.

private typealias Env = UnsafeMutablePointer<JNIEnv?>
nonisolated(unsafe) private var vm: UnsafeMutablePointer<JavaVM?>?
nonisolated(unsafe) private var engine: jclass?
nonisolated(unsafe) private var openID: jmethodID?, readID: jmethodID?, cancelID: jmethodID?

private let lock = NSLock()
nonisolated(unsafe) private var calls: [jlong: HttpChannel] = [:]
nonisolated(unsafe) private var lastCall: jlong = 0

@_cdecl("Java_dev_swiftmultiplatform_http_HttpEngine_start")
public func httpStart(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass) {
    let f = e.pointee!.pointee
    _ = f.GetJavaVM!(e, &vm)
    engine = f.NewGlobalRef!(e, cls)
    openID = f.GetStaticMethodID!(e, cls, "open", "(JLjava/lang/String;Ljava/lang/String;[Ljava/lang/String;[BII)V")
    readID = f.GetStaticMethodID!(e, cls, "read", "(J)V")
    cancelID = f.GetStaticMethodID!(e, cls, "cancel", "(J)V")
}

private func string(_ e: Env, _ s: jstring) -> String {
    let f = e.pointee!.pointee, n = f.GetStringLength!(e, s)
    return String(decoding: [UInt16](unsafeUninitializedCapacity: Int(n)) { b, c in f.GetStringRegion!(e, s, 0, n, b.baseAddress!); c = Int(n) }, as: UTF16.self)
}

private func withJava(_ body: (Env, JNINativeInterface) -> Void) {
    guard let vm else { return }
    var p: UnsafeMutableRawPointer?, attached: Env?
    if vm.pointee!.pointee.GetEnv!(vm, &p, jint(JNI_VERSION_1_6)) != JNI_OK { _ = vm.pointee!.pointee.AttachCurrentThread!(vm, &attached, nil) }
    defer { if attached != nil { _ = vm.pointee!.pointee.DetachCurrentThread!(vm) } }
    let e = attached ?? p!.assumingMemoryBound(to: JNIEnv?.self), f = e.pointee!.pointee
    _ = f.PushLocalFrame!(e, 64)
    defer { _ = f.PopLocalFrame!(e, nil) }
    body(e, f)
    if f.ExceptionCheck!(e) != 0 { f.ExceptionDescribe!(e); f.ExceptionClear!(e) }
}

private func tell(_ method: jmethodID?, _ id: jlong) {
    withJava { e, f in f.CallStaticVoidMethodA!(e, engine!, method!, [jvalue(j: id)]) }
}

public struct PlatformHttp: HttpClient {
    public init() {}
    public func exchange(_ request: HttpRequest) async throws -> HttpExchange {
        guard engine != nil else { throw HttpError.network("HttpStart did not run: is it in the merged manifest?") }
        let channel = HttpChannel(callTimeout: request.callTimeout)
        let id = lock.withLock { lastCall += 1; calls[lastCall] = channel; return lastCall }
        channel.connect(pull: { tell(readID, id) }, stop: { _ = lock.withLock { calls.removeValue(forKey: id) }; tell(cancelID, id) })
        withJava { e, f in
            func text(_ s: String) -> jstring? { let u = Array(s.utf16); return u.withUnsafeBufferPointer { f.NewString!(e, $0.baseAddress, jsize($0.count)) } }
            let strings = f.FindClass!(e, "java/lang/String")!
            let headers = f.NewObjectArray!(e, jsize(request.headers.fields.count * 2), strings, nil)!
            for (i, h) in request.headers.fields.enumerated() {
                for (j, s) in [h.name, h.value].enumerated() {
                    let t = text(s)
                    f.SetObjectArrayElement!(e, headers, jsize(i * 2 + j), t)
                    f.DeleteLocalRef!(e, t)
                }
            }
            let body = request.body.map { b -> jbyteArray in
                let a = f.NewByteArray!(e, jsize(b.count))!
                b.withUnsafeBytes { f.SetByteArrayRegion!(e, a, 0, jsize(b.count), $0.bindMemory(to: jbyte.self).baseAddress) }
                return a
            }
            f.CallStaticVoidMethodA!(e, engine!, openID!, [jvalue(j: id), jvalue(l: text(request.method)), jvalue(l: text(request.url)), jvalue(l: headers), jvalue(l: body),
                                                           jvalue(i: jint(request.connectTimeout * 1000)), jvalue(i: jint(request.readTimeout * 1000))])
        }
        return try await channel.exchange()
    }
}

@_cdecl("Java_dev_swiftmultiplatform_http_HttpEngine_head")
public func httpHead(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ id: jlong, _ status: jint, _ headers: jobjectArray) {
    let f = e.pointee!.pointee, n = Int(f.GetArrayLength!(e, headers))
    var out = HttpHeaders()
    func item(_ i: Int) -> String {
        let s = f.GetObjectArrayElement!(e, headers, jsize(i))!
        defer { f.DeleteLocalRef!(e, s) }
        return string(e, s)
    }
    for i in stride(from: 0, to: n - 1, by: 2) { out.add(item(i), item(i + 1)) }
    lock.withLock { calls[id] }?.receive(status: Int(status), headers: out)
}

/// A part of the body, or with no array its end.
@_cdecl("Java_dev_swiftmultiplatform_http_HttpEngine_data")
public func httpData(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ id: jlong, _ bytes: jbyteArray?, _ count: jint) {
    guard let bytes else { lock.withLock { calls.removeValue(forKey: id) }?.finish(); return }
    let f = e.pointee!.pointee
    let part = [UInt8](unsafeUninitializedCapacity: Int(count)) { b, c in
        b.withMemoryRebound(to: jbyte.self) { f.GetByteArrayRegion!(e, bytes, 0, count, $0.baseAddress) }; c = Int(count)
    }
    lock.withLock { calls[id] }?.receive(part)
}

@_cdecl("Java_dev_swiftmultiplatform_http_HttpEngine_failed")
public func httpFailed(_ e: UnsafeMutablePointer<JNIEnv?>, _ cls: jclass, _ id: jlong, _ timeout: jboolean, _ message: jstring) {
    lock.withLock { calls.removeValue(forKey: id) }?.finish(timeout != 0 ? HttpError.timeout : HttpError.network(string(e, message)))
}
#endif
