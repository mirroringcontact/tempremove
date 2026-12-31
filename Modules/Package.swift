// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Modules",
    platforms: [.iOS("27.0")],
    products: [
        .library(name: "Modules", targets: ["Logging", "Access", "Audio", "MediaStorage", "Editing", "Capture"]),
    ],
    targets: [
        .target(name: "Logging"),
        .target(name: "Access"),
        .target(name: "Audio", dependencies: ["Logging"]),
        .target(name: "MediaStorage", dependencies: ["Access"]),
        .target(name: "Editing", dependencies: ["Access", "MediaStorage"]),
        .target(name: "Capture", dependencies: ["Access", "Audio", "Logging", "MediaStorage"]),
    ]
)
