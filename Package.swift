// swift-tools-version:5.9
import PackageDescription

// One library, no dependencies. macOS is listed only so `swift test` runs on
// a Mac without a simulator; the SDK is meant for iOS apps.
let package = Package(
    name: "Viewthrough",
    platforms: [.iOS(.v15), .macOS(.v12), .tvOS(.v15), .watchOS(.v8)],
    products: [
        .library(name: "Viewthrough", targets: ["Viewthrough"]),
    ],
    targets: [
        .target(name: "Viewthrough", path: "Sources/Viewthrough"),
        .testTarget(name: "ViewthroughTests", dependencies: ["Viewthrough"], path: "Tests/ViewthroughTests"),
    ],
    swiftLanguageVersions: [.v5]
)
