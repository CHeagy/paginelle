// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PDFEditor",
    platforms: [.macOS(.v14)],
    targets: [
        // The PDF engine: parses PDF files, interprets page content and rewrites
        // page content streams. No AppKit, so it can be tested on its own.
        .target(
            name: "PDFCore",
            path: "Sources/PDFCore"
        ),
        // The macOS app.
        .executableTarget(
            name: "PDFEditor",
            dependencies: ["PDFCore"],
            path: "Sources/PDFEditor"
        ),
        .testTarget(
            name: "PDFCoreTests",
            dependencies: ["PDFCore"],
            path: "Tests/PDFCoreTests"
        ),
    ]
)
