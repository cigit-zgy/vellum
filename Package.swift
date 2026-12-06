// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vellum",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vellum", targets: ["Vellum"])
    ],
    targets: [
        .executableTarget(
            name: "Vellum",
            path: "Sources/Vellum",
            linkerSettings: [
                .linkedFramework("PDFKit"),
                .linkedFramework("Quartz"),
                .linkedFramework("CoreImage"),
                .linkedFramework("AppKit"),
            ]
        )
    ]
)
