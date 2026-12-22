// swift-tools-version: 6.2
import PackageDescription

// A host that links DocumentExport alone.
let package = Package(
    name: "DocumentExportClient",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-DocumentKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "DocumentExportClient",
            dependencies: [.product(name: "DocumentExport", package: "Swift-DocumentKit")]
        )
    ],
    swiftLanguageModes: [.v6]
)
