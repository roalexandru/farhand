// swift-tools-version: 6.0
import PackageDescription

// On-demand end-to-end tests against the real apps: the Farhand Mac host runs in the test
// VM, this package's agent runs next to it, and the client is either FarhandCore (here) or
// the iOS app in the Simulator (apple/Apps/iOSUITests). Run everything with scripts/e2e-vm.sh.
let package = Package(
    name: "FarhandE2E",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FarhandE2EAgent", targets: ["FarhandE2EAgent"]),
    ],
    dependencies: [
        .package(path: "../Packages/FarhandCore"),
        // Same exact pin as FarhandCore (the tests render frames through RTCVideoRenderer).
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "158.0.0"),
    ],
    targets: [
        // JSON shapes shared by the agent and the tests.
        .target(name: "E2EProtocol"),
        // Runs inside the VM, in the test user's GUI session. Granted Accessibility, Post
        // Event and Full Disk Access there (FarhandVM/tcc/grant.sql).
        .executableTarget(name: "FarhandE2EAgent", dependencies: ["E2EProtocol"]),
        // Mac-side client tests. Skipped unless FARHAND_E2E_AGENT is set (scripts/e2e-vm.sh).
        .testTarget(name: "FarhandVMTests", dependencies: [
            "E2EProtocol",
            .product(name: "FarhandCore", package: "FarhandCore"),
            .product(name: "WebRTC", package: "WebRTC"),
        ]),
    ],
    swiftLanguageModes: [.v5]
)
