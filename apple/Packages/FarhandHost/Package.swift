// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FarhandHost",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FarhandHost", targets: ["FarhandHost"]),
    ],
    dependencies: [
        .package(path: "../FarhandCore"),
        .package(path: "../FarhandClient"),
    ],
    targets: [
        .target(name: "FarhandHost", dependencies: ["FarhandCore"]),
        .testTarget(name: "FarhandHostTests", dependencies: ["FarhandHost", .product(name: "FarhandClient", package: "FarhandClient")]),
    ],
    swiftLanguageModes: [.v5]
)
