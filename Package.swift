// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vellum",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VellumCore", targets: ["VellumCore"]),
        .executable(name: "Vellum", targets: ["Vellum"])
    ],
    targets: [
        .target(
            name: "VellumCore",
            path: "Sources/VellumCore",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "Vellum",
            dependencies: ["VellumCore"],
            path: "Sources/Vellum",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("CoreImage"),
                .linkedFramework("AppKit")
            ]
        ),
        .testTarget(
            name: "VellumTests",
            dependencies: ["VellumCore"],
            path: "Tests/VellumTests"
        )
    ]
)
