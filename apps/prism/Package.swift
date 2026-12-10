// swift-tools-version: 6.0
// Prism: the daily notes, a note at a time, gathered by a few lenses — the
// app reflect-mac's Prism was, on the Prism engine (../../apple, built by
// ../../apple/build.sh). Everything that reads, indexes, searches or syncs
// the graph is the engine's; the app is a view.
import PackageDescription

let package = Package(
    name: "PrismApp",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "PrismKit", targets: ["PrismKit"]),
        .executable(name: "PrismMac", targets: ["PrismMac"]),
    ],
    dependencies: [.package(path: "../../apple")],
    targets: [
        // What Prism is, whatever it is shown on: its lenses, its places, its
        // days, its notes as the engine has them — the Mac's and the phone's.
        .target(name: "PrismKit", dependencies: [.product(name: "Prism", package: "apple")]),
        // The Mac app. Wrapped as Prism.app by scripts/build-app.sh.
        .executableTarget(name: "PrismMac", dependencies: ["PrismKit", .product(name: "Prism", package: "apple"), .product(name: "PrismEditor", package: "apple"), .product(name: "PrismEmblem", package: "apple"), .product(name: "PrismDictation", package: "apple")]),
        .testTarget(name: "PrismKitTests", dependencies: ["PrismKit", .product(name: "Prism", package: "apple")]),
    ],
    swiftLanguageModes: [.v5]
)
