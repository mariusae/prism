// swift-tools-version: 6.0
// Weft Light: Weft's rivers and cards with Reflect's lightness — few
// things to learn, one window, one palette (docs/weft-light.md). On the
// Prism engine (../../apple, built by ../../apple/build.sh); everything
// that reads, indexes, searches or syncs the graph is the engine's.
import PackageDescription

let package = Package(
    name: "WeftLight",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "LightKit", targets: ["LightKit"]),
        .executable(name: "WeftLight", targets: ["WeftLight"]),
    ],
    dependencies: [.package(path: "../../apple")],
    targets: [
        // What the app is, on the Mac and the phone alike: the graph, its
        // notes being written, its places and its days.
        .target(name: "LightKit", dependencies: [.product(name: "Prism", package: "apple")]),
        // The Mac app: AppKit, with PrismEditor's editor in each card.
        // Wrapped as Weft Light.app by scripts/build-app.sh.
        .executableTarget(name: "WeftLight", dependencies: ["LightKit", .product(name: "Prism", package: "apple"), .product(name: "PrismEditor", package: "apple")]),
        .testTarget(name: "LightKitTests", dependencies: ["LightKit", .product(name: "Prism", package: "apple")]),
    ],
    swiftLanguageModes: [.v5]
)
