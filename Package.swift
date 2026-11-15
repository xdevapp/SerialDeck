// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SerialKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SerialIO", targets: ["SerialIO"]),
        .library(name: "SerialText", targets: ["SerialText"]),
        .library(name: "SerialFlash", targets: ["SerialFlash"]),
    ],
    targets: [
        .target(name: "SerialIO"),
        .target(name: "SerialText"),
        .target(name: "SerialFlash"),
        .testTarget(name: "SerialIOTests", dependencies: ["SerialIO"]),
        .testTarget(name: "SerialTextTests", dependencies: ["SerialText"]),
        .testTarget(name: "SerialFlashTests", dependencies: ["SerialFlash"]),
    ]
)
