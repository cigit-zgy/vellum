// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vellum",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "VellumCore", targets: ["VellumCore"]),
        .executable(name: "Vellum", targets: ["Vellum"]),
        .executable(name: "VellumTestRunner", targets: ["VellumTestRunner"]),
    ],
    targets: [
        .target(
            name: "VellumCore",
            path: "Sources/VellumCore",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("AppKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate"),
                .linkedLibrary("compression"),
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
                .linkedFramework("AppKit"),
                .linkedFramework("WebKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreVideo"),
                .linkedLibrary("compression"),
            ]
        ),
        .executableTarget(
            name: "VellumTestRunner",
            dependencies: ["VellumCore"],
            path: "tests/VellumCoreTests",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("AppKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreVideo"),
                .linkedLibrary("compression"),
            ]
        ),
    ]
)
