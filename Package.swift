// swift-tools-version: 6.2
import PackageDescription

// File operations shared by the document apps: project folders, project
// archives, document import and PDF export. Each product stands alone, so an
// app links only what it uses. ZIP containers come from Swift-ZIP.
let package = Package(
    name: "Swift-DocumentKit",
    platforms: [.macOS(.v15), .iOS(.v18), .visionOS(.v2)],
    products: [
        .library(name: "DocumentExport", targets: ["DocumentExport"]),
        .library(name: "ProjectFiles", targets: ["ProjectFiles"]),
        .library(name: "ProjectArchive", targets: ["ProjectArchive"]),
        .library(name: "DocumentImport", targets: ["DocumentImport"]),
    ],
    dependencies: [
        // Swift-ZIP has no release yet: pinned to the reviewed revision of its first PR.
        .package(
            url: "https://github.com/ThorFuchs/Swift-ZIP.git",
            revision: "f9c95e7ef895d2dfb178bab21fde4d138de6e6e9"
        )
    ],
    targets: [
        .target(name: "DocumentExport"),
        .testTarget(name: "DocumentExportTests", dependencies: ["DocumentExport"]),
        .target(name: "ProjectFiles"),
        .testTarget(name: "ProjectFilesTests", dependencies: ["ProjectFiles"]),
        .target(
            name: "ProjectArchive",
            dependencies: [.product(name: "ZIPDeflate", package: "Swift-ZIP")]
        ),
        .testTarget(name: "ProjectArchiveTests", dependencies: ["ProjectArchive"]),
        .target(name: "DocumentImport", dependencies: ["ProjectArchive"]),
        .testTarget(
            name: "DocumentImportTests",
            dependencies: ["DocumentImport", "ProjectArchive"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
