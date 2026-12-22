// swift-tools-version: 6.2
import PackageDescription

// ProjectArchive and StickerCatalog in one program. Swift-Stickers 66deac65 still declares a target
// named `CZlib`, so this resolves only with a Swift-ZIP whose zlib bridge has a name of its own.
let package = Package(
    name: "StickerCatalogClient",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "Swift-DocumentKit", path: "../.."),
        .package(
            url: "https://github.com/ThorFuchs/Swift-Stickers.git",
            revision: "66deac6570d24cf092cc2f5bb835d8f8b25536c0"),
    ],
    targets: [
        .executableTarget(
            name: "StickerCatalogClient",
            dependencies: [
                .product(name: "ProjectArchive", package: "Swift-DocumentKit"),
                .product(name: "StickerCatalog", package: "Swift-Stickers"),
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
