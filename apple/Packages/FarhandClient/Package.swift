// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FarhandClient",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "FarhandClient", targets: ["FarhandClient"]),
    ],
    dependencies: [
        .package(path: "../FarhandCore"),
    ],
    targets: [
        .target(name: "FarhandClient", dependencies: ["FarhandCore"]),
        .testTarget(name: "FarhandClientTests", dependencies: ["FarhandClient"]),
    ],
    swiftLanguageModes: [.v5]
)
