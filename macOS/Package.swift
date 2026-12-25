// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Wavelink",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Wavelink", targets: ["Wavelink"])
    ],
    targets: [
        .executableTarget(
            name: "Wavelink",
            path: ".",
            exclude: ["Tests"]
        ),
        .testTarget(
            name: "WavelinkTests",
            dependencies: ["Wavelink"],
            path: "Tests"
        )
    ]
)
