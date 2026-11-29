// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "KeyHarbor",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "KeyHarbor", targets: ["KeyHarbor"])],
    dependencies: [
        .package(url: "git@z.github.com:pysugar/KDBXKit.git", revision: "3df06dd85230e399c83f949def55e4f3c74de8c6")
    ],
    targets: [
        .target(name: "CZxcvbn"),
        .target(name: "KeyHarborKit", dependencies: ["CZxcvbn", .product(name: "KDBXKit", package: "KDBXKit")],
                resources: [.copy("Resources/eff-large.txt")]),
        .executableTarget(name: "KeyHarbor", dependencies: ["KeyHarborKit"]),
        .testTarget(name: "KeyHarborTests", dependencies: ["KeyHarborKit"])
    ]
)
