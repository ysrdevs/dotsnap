// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dotsnap",
    platforms: [.macOS("14.0")],
    targets: [
        .executableTarget(
            name: "Dotsnap",
            path: "Sources/Dotsnap",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
