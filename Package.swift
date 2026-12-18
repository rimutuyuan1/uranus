// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Uranus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Uranus", targets: ["Uranus"])
    ],
    targets: [
        .executableTarget(
            name: "Uranus",
            path: "Sources/Uranus",
            resources: [.copy("SessionHub")],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Network")
            ]
        )
    ]
)
