// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AgySwapMenuBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "AgySwapCore", targets: ["AgySwapCore"]),
        .executable(name: "AgySwapMenuBar", targets: ["AgySwapMenuBar"])
    ],
    targets: [
        .target(
            name: "AgySwapCore",
            path: "Sources/AgySwapCore"
        ),
        .executableTarget(
            name: "AgySwapMenuBar",
            dependencies: ["AgySwapCore"],
            path: "Sources/AgySwapMenuBar"
        ),
        .executableTarget(
            name: "AgySwapCoreSelfTest",
            dependencies: ["AgySwapCore"],
            path: "Tests/AgySwapCoreTests"
        )
    ]
)
