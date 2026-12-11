// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacMainteKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MacMainteKit", targets: ["MacMainteKit"]),
    ],
    targets: [
        .target(name: "MacMainteKit"),
        .testTarget(name: "MacMainteKitTests", dependencies: ["MacMainteKit"]),
    ]
)
