// swift-tools-version: 6.2
import PackageDescription

// A host that links ProjectArchive alone and gets ZipArchive through it.
let package = Package(
    name: "ProjectArchiveClient",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "Swift-DocumentKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "ProjectArchiveClient",
            dependencies: [.product(name: "ProjectArchive", package: "Swift-DocumentKit")]
        )
    ],
    swiftLanguageModes: [.v6]
)
