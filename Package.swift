// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SlimVid",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SlimVidCore", targets: ["SlimVidCore"]),
        .library(name: "SlimVidHUD", targets: ["SlimVidHUD"]),
        .executable(name: "SlimVid", targets: ["SlimVid"]),
        .executable(name: "SlimVidBridge", targets: ["SlimVidBridge"])
    ],
    targets: [
        .target(
            name: "SlimVidCore",
            path: "Sources/SlimVidCore"
        ),
        .target(
            name: "SlimVidHUD",
            dependencies: ["SlimVidCore"],
            path: "Sources/SlimVidHUD"
        ),
        .executableTarget(
            name: "SlimVid",
            dependencies: ["SlimVidCore", "SlimVidHUD"],
            path: "Sources/SlimVid"
        ),
        .executableTarget(
            name: "SlimVidBridge",
            dependencies: ["SlimVidCore", "SlimVidHUD"],
            path: "Sources/SlimVidBridge"
        ),
        .executableTarget(
            name: "SlimVidVerify",
            dependencies: ["SlimVidCore"],
            path: "Sources/SlimVidVerify"
        )
    ]
)
