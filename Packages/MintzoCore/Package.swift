// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "MintzoCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzoCore", targets: ["MintzoCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        .target(
            name: "MintzoCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "MintzoCoreTests",
            dependencies: ["MintzoCore"]
        ),
    ]
)
