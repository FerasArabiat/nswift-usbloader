// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NSwiftUSBLoader",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NSwiftUSBLoader", targets: ["NSwiftUSBLoader"]),
        .library(name: "USBCore", targets: ["USBCore"]),
        .library(name: "SwitchProtocols", targets: ["SwitchProtocols"]),
        .library(name: "NSPUtilities", targets: ["NSPUtilities"]),
    ],
    targets: [
        .executableTarget(
            name: "NSwiftUSBLoader",
            dependencies: ["USBCore", "SwitchProtocols", "NSPUtilities"],
            path: "Sources/NSwiftUSBLoader"
        ),
        .target(
            name: "USBCore",
            path: "Sources/USBCore"
        ),
        .target(
            name: "SwitchProtocols",
            dependencies: ["USBCore", "NSPUtilities"],
            path: "Sources/SwitchProtocols"
        ),
        .target(
            name: "NSPUtilities",
            path: "Sources/NSPUtilities"
        ),
        .testTarget(
            name: "USBCoreTests",
            dependencies: ["USBCore"],
            path: "Tests/USBCoreTests"
        ),
        .testTarget(
            name: "SwitchProtocolsTests",
            dependencies: ["SwitchProtocols"],
            path: "Tests/SwitchProtocolsTests"
        ),
        .testTarget(
            name: "NSPUtilitiesTests",
            dependencies: ["NSPUtilities"],
            path: "Tests/NSPUtilitiesTests"
        ),
    ]
)
