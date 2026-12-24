// swift-tools-version:6.0
import PackageDescription

// The neighbours come from GitHub, or from the folder SWIFT_MULTIPLATFORM_LOCAL, where each has its repo's name.
func library(_ repo: String) -> Package.Dependency {
    Context.environment["SWIFT_MULTIPLATFORM_LOCAL"].map { .package(path: "\($0)/\(repo)") } ?? .package(url: "https://github.com/CubanAzcuy/\(repo).git", branch: "main")
}
let core: (String) -> Target.Dependency = { .product(name: $0, package: "swift-multiplatform") }
// Foundation brings 36 MB of data on Android and Linux; this has the few types that are needed.
let foundation = Target.Dependency.product(name: "SwiftMultiplatformFoundation", package: "swift-multiplatform", condition: .when(platforms: [.android, .linux]))

let package = Package(
    name: "swift-multiplatform-http",
    platforms: [.iOS(.v17), .tvOS(.v17), .macOS(.v14)],
    products: [.library(name: "SwiftMultiplatformHttp", targets: ["SwiftMultiplatformHttp"])],
    dependencies: [library("swift-multiplatform")],
    targets: [
        // HttpURLConnection on Android (its Kotlin half is in Android/), URLSession on Apple, libcurl on Linux.
        .target(name: "SwiftMultiplatformHttp", dependencies: [foundation, .target(name: "CSwiftMultiplatformCurl", condition: .when(platforms: [.linux]))]),
        .systemLibrary(name: "CSwiftMultiplatformCurl", providers: [.apt(["libcurl4-openssl-dev"])]),
        .testTarget(name: "SwiftMultiplatformHttpTests", dependencies: ["SwiftMultiplatformHttp"]),
    ],
    swiftLanguageModes: [.v5]
)
