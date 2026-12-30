# Swift Multiplatform HTTP

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

One small HTTP client over each platform's own: `URLSession` on Apple, `HttpURLConnection` on Android, libcurl on Linux, `fetch` in a web page. It keeps Foundation, and its 36 MB of
data, out of Android and Linux apps.

> [!WARNING]
> **Vibe coded and highly experimental.** Almost all of this code was written by AI, directed by one person. It is not ready for real products:
> expect bugs, missing parts and changes that break your code without notice.

```swift
import SwiftMultiplatformHttp

let http = PlatformHttp()
let answer = try await http.stream(HttpRequest("https://example.com/big.zip"))
for try await piece in answer.body { save(piece) }
```

- **Streams.** The body arrives while you loop over it; nothing waits for the whole file.
- **Cancels.** Cancelling the task ends the connection.
- **Follows redirects** by OkHttp's rules, and has connect, read and whole-call timeouts. `Authorization`, `Cookie` and the usual login headers
  (`X-Api-Key`, `X-Plex-Token`, `X-Emby-Token`) don't go to another server, nor do the headers named in `privateHeaders`.
- **Tests without a network** with `FakeHttp`.

## In a web page

Build with `COMPOSE_PLATFORM=web`, which is what brings JavaScriptKit in. `PlatformHttp` is then the browser's `fetch`: no cache, no cookies,
no referrer. The app must have installed JavaScriptKit's event loop, as `runWebApp` does. Cancelling and timeouts work as elsewhere. The browser
follows redirects itself and would take a login to the next server, so a request with `Authorization`, `Cookie`, a usual login header or a name
in `privateHeaders` follows none: it fails with `HttpError.redirects`, as any request does with `followRedirects = false`. Give such a server
its final address. A server
on another origin must allow the call (CORS); when it doesn't, the device is offline or the server is down, the error is the same, because a
page is told no more. `SecureSocket` says that it is not there.

## A secure connection for other protocols

`SecureSocket` is a TCP connection with TLS from the first byte, for text protocols such as SMTP on port 465: `NWConnection` on Apple, `SSLSocket` on
Android, libcurl on Linux.

```swift
let mail = try await SecureSocket.connect(host: "smtp.example.com", port: 465)
let greeting = try await mail.readLine()          // "220 …", nil at the end
try await mail.write("EHLO my-app\r\n")
```

- **The certificate is checked** against the host's name on every platform. A wrong one throws, and nothing was sent.
- **One call at a time.** An error, a timeout (`connectTimeout`, `replyTimeout`) or a cancelled task closes the connection.
- **No STARTTLS** and no server side.
- **Tests without a network** with `SecureSocket(FakeSecureTransport(greeting: ["220 hello"]) { line in ["250 ok"] })`.

## Do you need it?

Not if your app uses Foundation on Android and Linux anyway, or runs only on Apple's systems: `URLSession` does the job there. It is for Android and Linux apps
that leave Foundation out.

## Add it to an app

```swift
.package(url: "https://github.com/CubanAzcuy/swift-multiplatform-http.git", branch: "main")
```

The product is `SwiftMultiplatformHttp`. On Android its Kotlin half comes along by itself.


## Test

```sh
swift test -j 3
```

`SecureSocketTests` need the internet: they connect to badssl.com's hosts to see certificates refused (`--skip SecureSocketTests` leaves them out).
`Tests/Web/run.ts` asks a page built here in headless Chrome, against servers on 127.0.0.1; its first lines say how.

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it the
neighbours come from GitHub.

## License

[Apache License 2.0](LICENSE).

[NOTICE](NOTICE) says what comes from where; the license texts are in [LICENSES](LICENSES).

Want to help? See [Contributing](CONTRIBUTING.md).
