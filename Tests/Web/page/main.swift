// The page of `Tests/Web/run.ts`: `window.ask(number, url, header, listed)` makes one request with `header` set and `listed` in `privateHeaders`,
// and puts how it ended in `window.answers[number]`.
import JavaScriptEventLoop
import JavaScriptKit
import SwiftMultiplatformHttp

private func answer(to request: HttpRequest) async -> String {
    do {
        let response = try await PlatformHttp().send(request)
        return "\(response.status) \(response.text)"
    } catch let error as HttpError where error == .redirects {
        return "redirects"
    } catch {
        return "\(error)"
    }
}

JavaScriptEventLoop.installGlobalExecutor()

nonisolated(unsafe) let ask = JSClosure { arguments in
    let number = Int(arguments[0].number!), header = arguments[2].string!, listed = arguments[3].string!
    var request = HttpRequest(arguments[1].string!)
    if !header.isEmpty { request.headers.add(header, "made-up-login") }
    if !listed.isEmpty { request.privateHeaders = [listed] }
    let asked = request
    Task { @MainActor in
        let ended = await answer(to: asked)
        JSObject.global.answers.object![number] = .string(ended)
    }
    return .undefined
}
JSObject.global.answers = .object(JSObject.global.Object.function!.new())
JSObject.global.ask = .object(ask)
