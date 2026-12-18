// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MintzoXMPP",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzoXMPP", targets: ["MintzoXMPP"]),
    ],
    dependencies: [
        .package(path: "../MintzoCore"),
        .package(path: "../MintzoTLS"),
        // Pinned: Martin has no Linux support and no stable API guarantees.
        .package(url: "https://github.com/tigase/Martin", exact: "3.2.4"),
        .package(url: "https://github.com/tigase/MartinOMEMO", exact: "2.2.3"),
    ],
    targets: [
        .target(
            name: "MintzoXMPP",
            dependencies: [
                .product(name: "MintzoCore", package: "MintzoCore"),
                .product(name: "MintzoTLS", package: "MintzoTLS"),
                .product(name: "Martin", package: "Martin"),
                .product(name: "MartinOMEMO", package: "MartinOMEMO"),
            ]
        ),
    ]
)
