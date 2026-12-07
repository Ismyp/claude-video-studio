// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClaudeVideoStudio",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ClaudeVideoStudio", targets: ["ClaudeVideoStudio"])
    ],
    targets: [
        .executableTarget(
            name: "ClaudeVideoStudio",
            path: "Sources/ClaudeVideoStudio",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Metal"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
