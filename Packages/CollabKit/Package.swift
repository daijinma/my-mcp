// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CollabKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CollabCore", targets: ["CollabCore"]),
        .library(name: "CollabUI", targets: ["CollabUI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(name: "CollabCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "CollabCoreTests", dependencies: ["CollabCore"]),
        .target(name: "CollabUI", dependencies: ["CollabCore"]),
        // ponytail: demo host for the menu bar UI with mock data; the real app target arrives in Phase 2/4.
        .executableTarget(name: "CollabUIDemo", dependencies: ["CollabUI"]),
    ]
)
