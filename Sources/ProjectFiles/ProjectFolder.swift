import Foundation

/// A file or folder in a project window's sidebar.
public struct ProjectItem: Hashable, Sendable, Identifiable {
    /// The item's location.
    public var url: URL
    /// Whether it's a folder.
    public var isDirectory: Bool
    /// The size in bytes, for files.
    public var size: Int?
    /// When it was last changed.
    public var modificationDate: Date?

    /// The file or folder name.
    public var name: String { url.lastPathComponent }

    /// The location.
    public var id: URL { url }

    public init(url: URL, isDirectory: Bool, size: Int? = nil, modificationDate: Date? = nil) {
        self.url = url
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
    }
}

/// Reads folders for a project window.
public enum ProjectFolder {
    /// Names never listed: version control data, build output and Finder
    /// metadata. Other hidden files, such as `.gitignore`, are listed.
    public static let ignoredNames: Set<String> = [
        ".git", ".build", ".swiftpm", ".DS_Store", "DerivedData", "xcuserdata", "node_modules",
    ]

    /// The items of a folder: folders first, then files, each sorted by name
    /// as the Finder sorts them.
    public static func items(in folder: URL, fileManager: FileManager = .default) throws -> [ProjectItem] {
        let urls = try fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        return
            urls
            .filter { !ignoredNames.contains($0.lastPathComponent) }
            .map { url in
                let isDirectory = isFolder(url, fileManager: fileManager)
                let snapshot = FileSnapshot.of(url, fileManager: fileManager)
                return ProjectItem(
                    url: url,
                    isDirectory: isDirectory,
                    size: isDirectory ? nil : snapshot?.size,
                    modificationDate: snapshot?.modificationDate
                )
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// Whether `url` is an existing folder.
    public static func isFolder(_ url: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
