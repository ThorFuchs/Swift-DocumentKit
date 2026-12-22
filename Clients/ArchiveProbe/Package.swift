// swift-tools-version: 6.2
import PackageDescription

// The same small program built twice, for Scripts/compare-docstudio.py: against this checkout, and with
// DOCSTUDIO=1 against Swift-DocStudio 0.8.0. Both have a module ProjectArchive, so never in one graph.
let old = Context.environment["DOCSTUDIO"] == "1"

let package = Package(
    name: "ArchiveProbe",
    platforms: [.macOS(.v15)],
    dependencies: [
        old
            ? .package(url: "https://github.com/ThorFuchs/Swift-DocStudio.git", exact: "0.8.0")
            : .package(name: "Swift-DocumentKit", path: "../..")
    ],
    targets: [
        .executableTarget(
            name: "ArchiveProbe",
            dependencies: [.product(name: "ProjectArchive", package: old ? "Swift-DocStudio" : "Swift-DocumentKit")],
            swiftSettings: old ? [] : [.define("STREAMING")]
        )
    ],
    swiftLanguageModes: [.v6]
)
