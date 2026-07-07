// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "light-iso9660",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "LightISO9660",
            targets: ["LightISO9660"]
        )
    ],
    targets: [
        .target(
            name: "LightISO9660"
        ),
        .testTarget(
            name: "LightISO9660Tests",
            dependencies: ["LightISO9660"]
        )
    ]
)
