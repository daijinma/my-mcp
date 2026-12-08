// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CollabKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CollabCore", targets: ["CollabCore"]),
        .library(name: "CollabNode", targets: ["CollabNode"]),
        .library(name: "CollabUI", targets: ["CollabUI"]),
        .executable(name: "collab", targets: ["CollabCLI"]),
        .executable(name: "CollabInbox", targets: ["CollabInbox"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.10.0"),
        // ponytail: swift-log 1.17+ needs a newer compiler (@nonexhaustive) than Swift 6.2.1; lift when Xcode updates.
        .package(url: "https://github.com/apple/swift-log.git", "1.6.0"..<"1.17.0"),
    ],
    targets: [
        // Types, state machine, policy, SQLite store, API DTOs. No networking.
        .target(name: "CollabCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "CollabCoreTests", dependencies: ["CollabCore"]),

        // One running node: TLS identity, peer HTTPS server/client, friends, outbox, Bonjour, local API.
        .target(name: "CollabNode", dependencies: [
            "CollabCore",
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "HummingbirdTLS", package: "hummingbird"),
            .product(name: "X509", package: "swift-certificates"),
            .product(name: "Crypto", package: "swift-crypto"),
        ]),
        .testTarget(name: "CollabNodeTests", dependencies: ["CollabNode"]),

        // `collab` CLI + `collab mcp` (stdio). Talks to the running app over the local API only.
        .executableTarget(name: "CollabCLI", dependencies: ["CollabCore", .product(name: "MCP", package: "swift-sdk")]),
        .testTarget(name: "CollabCLITests", dependencies: ["CollabCLI"]),

        .target(name: "CollabUI", dependencies: ["CollabCore"]),
        // ponytail: mock-data host for UI work and PNG snapshots.
        .executableTarget(name: "CollabUIDemo", dependencies: ["CollabUI"]),

        // The menu bar app: wires NodeHost to the UI. Bundled into CollabInbox.app by scripts/bundle.sh.
        .executableTarget(name: "CollabInbox", dependencies: ["CollabNode", "CollabUI"]),
    ]
)
