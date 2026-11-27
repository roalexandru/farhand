// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FarhandCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "FarhandCore", targets: ["FarhandCore"]),
    ],
    dependencies: [
        // Exact pins (F-14). Bumping either is a deliberate, reviewed change: update this
        // file, re-resolve, commit every Package.resolved (incl. apple/Package.resolved) and,
        // for WebRTC, the xcframework checksum checked by scripts/release-mac.sh.
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.41.0"),
        // Third-party prebuilt xcframework (binaryTarget, checksum enforced by SwiftPM from
        // the manifest at this tag). Longer term: mirror or self-build.
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "158.0.0"),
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
