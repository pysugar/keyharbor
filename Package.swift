// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "KeyHarbor",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "KeyHarbor", targets: ["KeyHarbor"])],
    dependencies: [
        .package(url: "https://github.com/shadone/KDBXKit.git", exact: "2.0.0")
    ],
    targets: [
        .target(name: "CZxcvbn"),
        .target(name: "KeyHarborKit", dependencies: ["CZxcvbn", .product(name: "KDBXKit", package: "KDBXKit")],
                resources: [.copy("Resources/eff-large.txt")]),
        .executableTarget(name: "KeyHarbor", dependencies: ["KeyHarborKit"]),
        .testTarget(name: "KeyHarborTests", dependencies: ["KeyHarborKit"])
    ]
)
