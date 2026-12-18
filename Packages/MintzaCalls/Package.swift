// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MintzaCalls",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzaCalls", targets: ["MintzaCalls"]),
    ],
    dependencies: [
        .package(path: "../MintzaCore"),
        .package(path: "../MintzaXMPP"),
        // Pinned binary WebRTC build. Keep in sync with project.yml.
        .package(url: "https://github.com/stasel/WebRTC", exact: "159.0.0"),
    ],
    targets: [
        .target(
            name: "MintzaCalls",
            dependencies: [
                .product(name: "MintzaCore", package: "MintzaCore"),
                .product(name: "MintzaXMPP", package: "MintzaXMPP"),
                .product(name: "WebRTC", package: "WebRTC"),
            ]
        ),
    ]
)
