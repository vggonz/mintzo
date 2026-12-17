// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "MintzaCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzaCore", targets: ["MintzaCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "MintzaCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "MintzaCoreTests",
            dependencies: ["MintzaCore"]
        ),
    ]
)
