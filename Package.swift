// swift-tools-version:6.0
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let core: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform") }
// Foundation brings 36 MB of data on Android and Linux; this has the few types that are needed.
let foundation = Target.Dependency.product(name: "SwiftMultiplatformFoundation", package: "swift-multiplatform", condition: .when(platforms: [.android, .linux, .wasi]))

// JavaScriptKit is only for a web page. It is asked for only when building one, so that the other platforms never fetch it.
let isWeb = Context.environment["COMPOSE_PLATFORM"] == "web"
let javaScript: [Target.Dependency] = isWeb ? [.product(name: "JavaScriptKit", package: "JavaScriptKit", condition: .when(platforms: [.wasi]))] : []

// The page that Tests/Web/run.ts asks in a browser.
let webTests: [Target] = !isWeb ? [] : [.executableTarget(name: "WebRedirectPage", dependencies: ["SwiftMultiplatformHttp",
    .product(name: "JavaScriptKit", package: "JavaScriptKit"), .product(name: "JavaScriptEventLoop", package: "JavaScriptKit")], path: "Tests/Web/page")]

let package = Package(
    name: "swift-multiplatform-http",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [.library(name: "SwiftMultiplatformHttp", targets: ["SwiftMultiplatformHttp"])],
    dependencies: [library("swift-multiplatform")] + (isWeb ? [.package(url: "https://github.com/swiftwasm/JavaScriptKit.git", .upToNextMinor(from: "0.65.0"))] : []),
    targets: [
        // HttpURLConnection on Android (its Kotlin half is in Android/), URLSession on Apple, libcurl on Linux, fetch in a web page.
        .target(name: "SwiftMultiplatformHttp", dependencies: [foundation, .target(name: "CSwiftMultiplatformCurl", condition: .when(platforms: [.linux]))] + javaScript),
        .systemLibrary(name: "CSwiftMultiplatformCurl", providers: [.apt(["libcurl4-openssl-dev"])]),
        .testTarget(name: "SwiftMultiplatformHttpTests", dependencies: ["SwiftMultiplatformHttp"]),
    ] + webTests,
    swiftLanguageModes: [.v5]
)
