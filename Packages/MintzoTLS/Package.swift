// swift-tools-version:5.10
import PackageDescription

#if os(Linux)
// The Docker test loop links the system OpenSSL; Apple platforms use the prebuilt xcframework below.
let openSSLPackages: [Package.Dependency] = []
let openSSLTargets: [Target] = [
    .systemLibrary(
        name: "OpenSSL", path: "Sources/SystemOpenSSL", pkgConfig: "openssl",
        providers: [.apt(["libssl-dev"])]),
]
let openSSLDependency: Target.Dependency = "OpenSSL"
#else
let openSSLPackages: [Package.Dependency] = [
    // Pinned: the binary target is verified against the checksum published in that package.
    .package(url: "https://github.com/krzyzanowskim/OpenSSL-Package", exact: "3.6.5000"),
]
let openSSLTargets: [Target] = []
let openSSLDependency: Target.Dependency = .product(name: "OpenSSL", package: "OpenSSL-Package")
#endif

let package = Package(
    name: "MintzoTLS",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MintzoTLS", targets: ["MintzoTLS"]),
    ],
    dependencies: openSSLPackages,
    targets: openSSLTargets + [
        .target(name: "MintzoTLS", dependencies: [openSSLDependency]),
        .testTarget(name: "MintzoTLSTests", dependencies: ["MintzoTLS"]),
    ]
)
