# Swift Multiplatform HTTP

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
![State: experimental](https://img.shields.io/badge/state-experimental-orange)

One small HTTP client over each platform's own: `URLSession` on Apple, `HttpURLConnection` on Android, libcurl on Linux. It keeps Foundation, and its 36 MB of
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

To work on several of these repos at once, put them side by side under their own names and set `SWIFT_MULTIPLATFORM_LOCAL` to that folder. Without it the
neighbours come from GitHub.

## License

[Apache License 2.0](LICENSE).

[NOTICE](NOTICE) says what comes from where; the license texts are in [LICENSES](LICENSES).

Want to help? See [Contributing](CONTRIBUTING.md).
