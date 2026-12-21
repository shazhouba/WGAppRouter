// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WGAppRouter",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "WGAppRouterCore", targets: ["WGAppRouterCore"]),
        .executable(name: "wg-router-daemon", targets: ["WGRouterDaemon"]),
        .executable(name: "WGAppRouter", targets: ["WGAppRouterApp"])
    ],
    targets: [
        .target(
            name: "WGAppRouterCore",
            path: "Sources/WGAppRouterCore"
        ),
        .executableTarget(
            name: "WGRouterDaemon",
            dependencies: ["WGAppRouterCore"],
            path: "Sources/WGRouterDaemon"
        ),
        .executableTarget(
            name: "WGAppRouterApp",
            dependencies: ["WGAppRouterCore"],
            path: "Sources/WGAppRouterApp"
        ),
        .testTarget(
            name: "WGAppRouterCoreTests",
            dependencies: ["WGAppRouterCore"],
            path: "Tests/WGAppRouterCoreTests"
        )
    ]
)
