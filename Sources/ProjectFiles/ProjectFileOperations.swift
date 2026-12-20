import Foundation

/// Why a file operation in a project folder didn't happen.
public enum ProjectFileError: Error, Equatable, Sendable, LocalizedError {
    /// The name is empty, `.` or `..`, or contains `/` or `:`.
    case invalidName(String)
    /// An item with that name is already in the folder.
    case alreadyExists(String)
    /// The item or the destination isn't inside the project folder.
    case outsideProject(String)
    /// A folder can't be moved into itself or one of its subfolders.
    case moveIntoItself(String)
    /// The item doesn't exist.
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let name):
            name.isEmpty
                ? "Enter a name."
                : "“\(name)” can’t be used as a name. Names can’t contain “/” or “:”."
        case .alreadyExists(let name):
            "An item named “\(name)” already exists. Choose a different name."
        case .outsideProject(let name):
            "“\(name)” isn’t in the project folder."
        case .moveIntoItself(let name):
            "“\(name)” can’t be moved into itself."
        case .notFound(let name):
            "“\(name)” no longer exists."
        }
    }
}

/// Names of new files and folders.
public enum ProjectFileName {
    /// A name typed by the user, without surrounding spaces.
    ///
    /// - Throws: ``ProjectFileError/invalidName(_:)`` for an empty name, `.`
    ///   or `..`, a name with `/`, `:` or a line break, or one longer than
    ///   255 bytes.
    public static func validated(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
            !trimmed.contains(where: { $0 == "/" || $0 == ":" || $0.isNewline }),
            trimmed.utf8.count <= 255
        else { throw ProjectFileError.invalidName(trimmed) }
        return trimmed
    }

    /// `name`, or the first of `name 2`, `name 3`, … that `isTaken` doesn't
    /// claim, keeping the extension: `figure.png` becomes `figure 2.png`, as
    /// the Finder names copies.
    public static func unique(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let (stem, pathExtension) = split(name)
        var number = 2
        while true {
            let candidate = pathExtension.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(pathExtension)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// `name` or a numbered variant that no item in `folder` has.
    public static func unique(_ name: String, in folder: URL, fileManager: FileManager = .default) -> String {
        unique(name) { candidate in
            fileManager.fileExists(atPath: folder.appendingPathComponent(candidate).path)
        }
    }

    /// The name without its extension, and the extension. A leading dot,
    /// as in `.gitignore`, isn't an extension; a copy number that is already
    /// there, as in `figure 2`, is dropped so copies count up.
    static func split(_ name: String) -> (stem: String, pathExtension: String) {
        var stem = name
        var pathExtension = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            stem = String(name[..<dot])
            pathExtension = String(name[name.index(after: dot)...])
        }
        if let space = stem.lastIndex(of: " "), space != stem.startIndex,
            let number = Int(stem[stem.index(after: space)...]), number >= 2
        {
            stem = String(stem[..<space])
        }
        return (stem, pathExtension)
    }
}

/// Creates, renames, moves, imports and deletes the files of one project
/// folder.
///
/// Every operation stays inside ``root``: an item or destination outside it
/// throws ``ProjectFileError/outsideProject(_:)``. Nothing is ever replaced;
/// a name that is taken throws ``ProjectFileError/alreadyExists(_:)``, and
/// imports pick a free name instead.
public struct ProjectFileOperations: Sendable {
    /// The project folder.
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var fileManager: FileManager { .default }

    /// Creates an empty file, or one with `contents`, in `folder`.
    /// - Returns: The new file's location.
    @discardableResult
    public func createFile(named name: String, in folder: URL, contents: Data = Data()) throws -> URL {
        let url = try destination(named: name, in: folder)
        guard fileManager.createFile(atPath: url.path, contents: contents) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return url
    }

    /// Creates a folder in `folder`.
    /// - Returns: The new folder's location.
    @discardableResult
    public func createFolder(named name: String, in folder: URL) throws -> URL {
        let url = try destination(named: name, in: folder)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Gives a file or folder a new name in the same folder. Changing only
    /// the case, as `intro.typ` to `Intro.typ`, works on case-insensitive
    /// volumes too.
    /// - Returns: The new location.
    @discardableResult
    public func rename(_ url: URL, to name: String) throws -> URL {
        try checkExisting(url)
        let name = try ProjectFileName.validated(name)
        guard name != url.lastPathComponent else { return url }
        let folder = url.deletingLastPathComponent()
        let target = folder.appendingPathComponent(name)
        let caseOnly = name.lowercased() == url.lastPathComponent.lowercased()
        if caseOnly {
            // A case-insensitive volume sees the target as the item itself.
            let temporary = folder.appendingPathComponent(".\(UUID().uuidString).renaming")
            try fileManager.moveItem(at: url, to: temporary)
            try fileManager.moveItem(at: temporary, to: target)
            return target
        }
        guard !exists(target) else { throw ProjectFileError.alreadyExists(name) }
        try fileManager.moveItem(at: url, to: target)
        return target
    }

    /// Moves a file or folder into another folder of the project, keeping
    /// its name.
    /// - Returns: The new location, or `url` if it's already in `folder`.
    @discardableResult
    public func move(_ url: URL, into folder: URL) throws -> URL {
        try checkExisting(url)
        try checkFolder(folder)
        let name = url.lastPathComponent
        if let source = ProjectPath.of(url, in: root), let target = ProjectPath.of(folder, in: root),
            ProjectPath.isInside(target, source)
        {
            throw ProjectFileError.moveIntoItself(name)
        }
        let destination = folder.appendingPathComponent(name)
        if same(url.deletingLastPathComponent(), folder) { return url }
        guard !exists(destination) else { throw ProjectFileError.alreadyExists(name) }
        try fileManager.moveItem(at: url, to: destination)
        return destination
    }

    /// Copies files or folders from anywhere, such as a drop from the
    /// Finder, into a folder of the project. A name that is taken gets a
    /// number, as `figure 2.png`.
    /// - Returns: The copies' locations, in the order of `sources`.
    @discardableResult
    public func importItems(_ sources: [URL], into folder: URL) throws -> [URL] {
        try checkFolder(folder)
        var copies: [URL] = []
        for source in sources {
            guard fileManager.fileExists(atPath: source.path) else {
                throw ProjectFileError.notFound(source.lastPathComponent)
            }
            // Copying a folder into itself would never end.
            if same(folder, source) || ProjectPath.of(folder, in: source) != nil {
                throw ProjectFileError.moveIntoItself(source.lastPathComponent)
            }
            let name = ProjectFileName.unique(source.lastPathComponent, in: folder, fileManager: fileManager)
            let copy = folder.appendingPathComponent(name)
            try fileManager.copyItem(at: source, to: copy)
            copies.append(copy)
        }
        return copies
    }

    /// Writes data that has no file of its own, such as a pasted image or a
    /// drop from another app, as a new file in a folder of the project. A
    /// name that is taken gets a number.
    /// - Returns: The new file's location.
    @discardableResult
    public func importData(_ data: Data, named name: String, into folder: URL) throws -> URL {
        try checkFolder(folder)
        let name = ProjectFileName.unique(try ProjectFileName.validated(name), in: folder, fileManager: fileManager)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Moves a file or folder to the Trash, where the user can get it back.
    ///
    /// Some volumes, such as network shares and some file providers, have
    /// no Trash; then this throws and the item stays, and the app can offer
    /// ``delete(_:)``. On Linux there is no Trash, so it always throws.
    /// - Returns: The item's location in the Trash, if the system says.
    @discardableResult
    public func moveToTrash(_ url: URL) throws -> URL? {
        try checkExisting(url)
        #if canImport(Darwin)
        var trashed: NSURL?
        try fileManager.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
        #else
        throw CocoaError(.featureUnsupported, userInfo: [NSFilePathErrorKey: url.path])
        #endif
    }

    /// Deletes a file or folder for good.
    public func delete(_ url: URL) throws {
        try checkExisting(url)
        try fileManager.removeItem(at: url)
    }

    // MARK: - Checks

    /// A new item's location: a valid, free name in a folder of the project.
    private func destination(named name: String, in folder: URL) throws -> URL {
        try checkFolder(folder)
        let name = try ProjectFileName.validated(name)
        let url = folder.appendingPathComponent(name)
        guard !exists(url) else { throw ProjectFileError.alreadyExists(name) }
        return url
    }

    /// Whether `url` is the project folder or inside it.
    private func isInProject(_ url: URL) -> Bool {
        same(url, root) || ProjectPath.of(url, in: root) != nil
    }

    private func checkFolder(_ folder: URL) throws {
        guard isInProject(folder) else { throw ProjectFileError.outsideProject(folder.lastPathComponent) }
        guard ProjectFolder.isFolder(folder, fileManager: fileManager) else {
            throw ProjectFileError.notFound(folder.lastPathComponent)
        }
    }

    /// An existing item inside the project, but not the project folder.
    private func checkExisting(_ url: URL) throws {
        guard ProjectPath.of(url, in: root) != nil else {
            throw ProjectFileError.outsideProject(url.lastPathComponent)
        }
        guard exists(url) else { throw ProjectFileError.notFound(url.lastPathComponent) }
    }

    /// Whether an item is at `url`; a broken symbolic link counts.
    private func exists(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    private func same(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath().path
            == rhs.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
