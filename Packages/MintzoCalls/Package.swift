// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MintzoCalls",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzoCalls", targets: ["MintzoCalls"]),
    ],
    dependencies: [
        .package(path: "../MintzoCore"),
        .package(path: "../MintzoXMPP"),
        // Pinned binary WebRTC build. Keep in sync with project.yml.
        .package(url: "https://github.com/stasel/WebRTC", exact: "159.0.0"),
    ],
    targets: [
        .target(
            name: "MintzoCalls",
            dependencies: [
                .product(name: "MintzoCore", package: "MintzoCore"),
                .product(name: "MintzoXMPP", package: "MintzoXMPP"),
                .product(name: "WebRTC", package: "WebRTC"),
            ]
        ),
    ]
)
