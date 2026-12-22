// swift-tools-version: 6.2
import PackageDescription

// A host that links ProjectFiles alone.
let package = Package(
    name: "ProjectFilesClient",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-DocumentKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "ProjectFilesClient",
            dependencies: [.product(name: "ProjectFiles", package: "Swift-DocumentKit")]
        )
    ],
    swiftLanguageModes: [.v6]
)
