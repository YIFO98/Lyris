// swift-tools-version: 5.9
import PackageDescription

// LyrisKit is the platform-neutral core (Foundation only) so it can be
// built and tested on any Swift toolchain. The Lyris app target needs AppKit
// and SwiftUI, so it is only declared when the manifest runs on macOS.
var targets: [Target] = [
    .target(name: "LyrisKit"),
    .testTarget(name: "LyrisKitTests", dependencies: ["LyrisKit"]),
]
var products: [Product] = [
    .library(name: "LyrisKit", targets: ["LyrisKit"]),
]

#if os(macOS)
targets.append(
    .executableTarget(
        name: "Lyris",
        dependencies: ["LyrisKit"],
        linkerSettings: [
            // Translation ships with macOS 15; weak-link it so Lyris still
            // launches on macOS 14, where translation is unavailable.
            .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "Translation"]),
        ]
    )
)
products.append(.executable(name: "Lyris", targets: ["Lyris"]))
#endif

let package = Package(
    name: "Lyris",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
