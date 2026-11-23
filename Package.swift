// swift-tools-version: 5.10
import PackageDescription

// Standalone Roon client: MOO over WebSocket (TCP 9330), SOOD discovery
// (UDP 9003), pairing, transport, browse, image. No app code lives here.
let package = Package(
    name: "RoonKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RoonKit", targets: ["RoonKit"]),
    ],
    dependencies: [
        // Test-only: a local WebSocket server for WebSocketMOOSocketTests.
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
    ],
    targets: [
        .target(name: "RoonKit"),
        .testTarget(
            name: "RoonKitTests",
            dependencies: [
                "RoonKit",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ],
            resources: [.copy("Fixtures")]
        ),
    ]
)
