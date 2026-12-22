// swift-tools-version: 6.2
import PackageDescription

// A host that links DocumentImport alone.
let package = Package(
    name: "DocumentImportClient",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-DocumentKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "DocumentImportClient",
            dependencies: [.product(name: "DocumentImport", package: "Swift-DocumentKit")]
        )
    ],
    swiftLanguageModes: [.v6]
)
