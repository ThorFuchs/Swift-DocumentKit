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
        // Swift-ZIP has no release yet: pinned to main after its second PR (streaming writer, ZIP64 writing).
        .package(
            url: "https://github.com/ThorFuchs/Swift-ZIP.git",
            revision: "453ea39f1ce49b4f8d0ea9e8a085e52c5116b001"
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
        .testTarget(
            name: "ProjectArchiveTests",
            dependencies: ["ProjectArchive", .product(name: "ZIPFormat", package: "Swift-ZIP")]
        ),
        .target(name: "DocumentImport", dependencies: ["ProjectArchive"]),
        .testTarget(
            name: "DocumentImportTests",
            dependencies: ["DocumentImport", "ProjectArchive"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
