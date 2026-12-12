// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MahoPumiceKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MahoPumiceKit", targets: ["MahoPumiceKit"]),
    ],
    targets: [
        .target(name: "MahoPumiceKit"),
        .testTarget(name: "MahoPumiceKitTests", dependencies: ["MahoPumiceKit"]),
    ]
)
