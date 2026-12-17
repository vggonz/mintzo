// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MintzaXMPP",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzaXMPP", targets: ["MintzaXMPP"]),
    ],
    dependencies: [
        .package(path: "../MintzaCore"),
        .package(path: "../MintzaTLS"),
        // Pinned: Martin has no Linux support and no stable API guarantees.
        .package(url: "https://github.com/tigase/Martin", exact: "3.2.4"),
        .package(url: "https://github.com/tigase/MartinOMEMO", exact: "2.2.3"),
    ],
    targets: [
        .target(
            name: "MintzaXMPP",
            dependencies: [
                .product(name: "MintzaCore", package: "MintzaCore"),
                .product(name: "MintzaTLS", package: "MintzaTLS"),
                .product(name: "Martin", package: "Martin"),
                .product(name: "MartinOMEMO", package: "MartinOMEMO"),
            ]
        ),
    ]
)
