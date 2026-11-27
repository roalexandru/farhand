// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FarhandCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "FarhandCore", targets: ["FarhandCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0"),
        .package(url: "https://github.com/stasel/WebRTC.git", from: "158.0.0"),
    ],
    targets: [
        .target(
            name: "FarhandCore",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "WebRTC", package: "WebRTC"),
            ]
        ),
        .testTarget(name: "FarhandCoreTests", dependencies: ["FarhandCore"]),
    ],
    swiftLanguageModes: [.v5]
)
