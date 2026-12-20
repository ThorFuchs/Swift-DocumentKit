import Foundation
// `ZipArchive` now comes from Swift-ZIP; `import ProjectArchive` keeps providing it.
@_exported import ZIPDeflate
import ZIPFormat

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Packs a project folder into a ZIP archive and unpacks one into a new
/// project folder, such as a project downloaded from typst.app.
///
/// ```swift
/// let zip = try ProjectArchive.archive(folder: projectURL)
/// let project = try ProjectArchive.unpack(zip, to: documents.appendingPathComponent("Thesis"))
/// ```
public enum ProjectArchive {
    /// The contents of an archive, ready to become a project folder.
    public struct Contents: Sendable, Hashable {
        /// Files and folders with paths relative to the project root.
        public var entries: [ZipArchive.Entry]
        /// The name of the one folder every entry was in, which was removed
        /// from the paths, such as `Thesis` for `Thesis/main.typ`; `nil`
        /// if the entries were at the top of the archive.
        public var rootFolderName: String?

        /// The paths of the files, sorted.
        public var filePaths: [String] { entries.filter { !$0.isDirectory }.map(\.path).sorted() }
    }

    /// Whether a project path is left out of archives: anything whose name
    /// starts with `.`, such as `.git` or `.DS_Store`.
    public static func isHidden(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    // MARK: Packing

    /// The files and folders of `folder` as archive entries, sorted by
    /// path. Hidden items (see ``isHidden(_:)``) and those `include`
    /// rejects are left out; symbolic links are never followed.
    public static func entries(
        of folder: URL, include: (_ path: String, _ isDirectory: Bool) -> Bool = { _, _ in true }
    ) throws -> [ZipArchive.Entry] {
        var entries: [ZipArchive.Entry] = []
        for item in try items(of: folder, include: include) {
            if let url = item.url {
                entries.append(.file(item.path, try Data(contentsOf: url), modified: item.modified))
            } else {
                entries.append(.directory(item.path, modified: item.modified))
            }
        }
        return entries
    }

    /// A file or folder of a project folder, before its contents are read.
    private struct Item {
        var path: String
        /// The file; `nil` for a folder.
        var url: URL?
        var modified: Date?
        var isDirectory: Bool { url == nil }
    }

    private static func items(
        of folder: URL, include: (_ path: String, _ isDirectory: Bool) -> Bool
    ) throws -> [Item] {
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey,
        ]
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSURLErrorKey: folder])
        }
        var entries: [Item] = []
        while let url = enumerator.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard let path = relativePath(of: url, in: root) else { continue }
            let isDirectory = values.isDirectory == true && values.isSymbolicLink != true
            if isHidden(path) || !include(path, isDirectory) {
                if isDirectory { enumerator.skipDescendants() }
                continue
            }
            if values.isSymbolicLink == true { continue }
            if isDirectory {
                entries.append(Item(path: path, url: nil, modified: values.contentModificationDate))
            } else if values.isRegularFile == true {
                entries.append(Item(path: path, url: url, modified: values.contentModificationDate))
            }
        }
        // Folders with files inside need no entry of their own.
        let parents = Set(
            entries.flatMap { entry in
                let components = entry.path.split(separator: "/")
                return (1..<max(components.count, 1)).map { components.prefix($0).joined(separator: "/") }
            })
        return entries.filter { !$0.isDirectory || !parents.contains($0.path) }.sorted { $0.path < $1.path }
    }

    /// `folder` as a ZIP archive, with paths relative to the folder.
    public static func archive(
        folder: URL, include: (_ path: String, _ isDirectory: Bool) -> Bool = { _, _ in true }
    ) throws -> Data {
        try ZipArchive.write(entries(of: folder, include: include))
    }

    /// Files up to this size are read whole and stored or compressed,
    /// whichever is smaller, exactly as ``archive(folder:include:)`` does.
    /// Larger files are streamed with Deflate.
    public static let streamingThreshold = 16 << 20

    /// Writes `folder` as a ZIP archive to a new file at `destination`
    /// without holding the archive or large files in memory.
    ///
    /// Archives below the ``streamingThreshold`` per file have the same bytes
    /// as ``archive(folder:include:)``. Larger files are read in 64 KiB
    /// pieces and compressed with Deflate, and ZIP64 is added where sizes or
    /// the entry count need it. The file appears complete or not at all: it
    /// is written next to `destination` and linked into place only after
    /// everything was written, never over an existing file.
    ///
    /// - Returns: The size of the archive in bytes.
    /// - Throws: ``ZipArchive/Error`` for entries Swift-ZIP refuses,
    ///   `CocoaError(.fileWriteFileExists)` when `destination` exists, file
    ///   system errors, and `CancellationError`. Nothing is left behind.
    @discardableResult
    public static func archive(
        folder: URL, to destination: URL, include: (_ path: String, _ isDirectory: Bool) -> Bool = { _, _ in true }
    ) throws -> UInt64 {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        let items = try items(of: folder, include: include)
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).packing-\(UUID().uuidString)")
        let handle = try createExclusively(staging)
        do {
            let size: UInt64
            do {
                var options = ZIPWriter.Options(
                    names: .unchecked, timestamp: nil, attributes: .unix, maximumBytes: .max,
                    compressor: ZlibDeflater())
                options.zip64 = .whenNeeded
                let writer = ZIPStreamWriter(to: ZIPFileOutput(handle), options: options)
                for item in items {
                    guard let url = item.url else {
                        try writer.add(.directory(item.path, modified: item.modified))
                        continue
                    }
                    let source = try ZIPFileSource(url: url)
                    if source.count <= UInt64(streamingThreshold) {
                        let data = try source.read(at: 0, length: Int(source.count))
                        try writer.add(.file(item.path, data, method: .smallest, modified: item.modified))
                    } else {
                        try writer.addFile(item.path, from: source, method: .deflate, modified: item.modified)
                    }
                }
                size = try writer.finish()
            } catch let error as ZIPError {
                throw ZipArchive.Error(error)
            }
            try handle.synchronize()
            try handle.close()
            try place(staging, at: destination)
            return size
        } catch {
            try? handle.close()
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    /// A new file at `url` that must not exist yet, open for writing.
    private static func createExclusively(_ url: URL) throws -> FileHandle {
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644) } ?? -1
        }
        guard descriptor >= 0 else {
            throw CocoaError(errno == EEXIST ? .fileWriteFileExists : .fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Links `staging` to `destination`, failing if it exists, then removes `staging`.
    private static func place(_ staging: URL, at destination: URL) throws {
        let status = staging.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return Int32(-1) }
                return link(from, to)
            }
        }
        guard status == 0 else {
            throw CocoaError(
                errno == EEXIST ? .fileWriteFileExists : .fileWriteUnknown, userInfo: [NSURLErrorKey: destination])
        }
        try FileManager.default.removeItem(at: staging)
    }

    // MARK: Unpacking

    /// Reads an archive as a project: drops macOS metadata (`__MACOSX`,
    /// `.DS_Store`) and other hidden items, and removes the folder every
    /// entry is in, if there is one.
    public static func contents(of data: Data, limits: ZipArchive.Limits = .default) throws -> Contents {
        try arrange(ZipArchive.read(data, limits: limits))
    }

    /// Drops metadata and hidden items and the one folder all entries are in.
    static func arrange(_ entries: [ZipArchive.Entry]) throws -> Contents {
        let entries = entries.filter { entry in
            !entry.path.split(separator: "/").contains { $0 == "__MACOSX" || $0.hasPrefix(".") }
        }
        var paths = Set<String>()
        var files = Set<String>()
        for entry in entries {
            // A path that is both a file and a folder, or twice a file,
            // can't be unpacked faithfully.
            if !entry.isDirectory, !files.insert(entry.path).inserted {
                throw ZipArchive.Error.corrupt("\(entry.path) appears twice")
            }
            paths.insert(entry.path)
        }
        for file in files where paths.contains(where: { $0.hasPrefix(file + "/") }) {
            throw ZipArchive.Error.corrupt("\(file) is both a file and a folder")
        }

        let tops = Set(entries.map { String($0.path.split(separator: "/")[0]) })
        if tops.count == 1, let top = tops.first,
            entries.contains(where: { $0.path.hasPrefix(top + "/") }),
            !entries.contains(where: { !$0.isDirectory && $0.path == top })
        {
            let stripped = entries.compactMap { entry -> ZipArchive.Entry? in
                guard entry.path != top else { return nil }
                var copy = entry
                copy.path = String(entry.path.dropFirst(top.count + 1))
                return copy
            }
            return Contents(entries: stripped, rootFolderName: top)
        }
        return Contents(entries: entries, rootFolderName: nil)
    }

    /// Writes `contents` as a new folder at `destination`, which must not
    /// exist yet. The folder appears complete or not at all: it is built
    /// next to `destination` and then moved into place.
    @discardableResult
    public static func write(_ contents: Contents, to destination: URL) throws -> URL {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).unpacking-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for entry in contents.entries {
                guard let path = try ZipArchive.normalize(entry.path) else { continue }
                let url = path.split(separator: "/").reduce(staging) { $0.appendingPathComponent(String($1)) }
                if entry.isDirectory {
                    try manager.createDirectory(at: url, withIntermediateDirectories: true)
                } else {
                    try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try entry.data.write(to: url)
                }
                if let modified = entry.modified {
                    try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                }
            }
            try manager.moveItem(at: staging, to: destination)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
        return destination
    }

    /// Unpacks an archive into a new project folder at `destination`.
    @discardableResult
    public static func unpack(_ data: Data, to destination: URL, limits: ZipArchive.Limits = .default) throws
        -> Contents
    {
        let contents = try contents(of: data, limits: limits)
        try write(contents, to: destination)
        return contents
    }

    // MARK: Unpacking archives on disk

    /// What ``unpack(archiveAt:to:profile:)`` wrote.
    public struct UnpackedArchive: Sendable, Hashable {
        /// The paths of the files written, relative to the destination, sorted.
        public var filePaths: [String]
        /// The folder every entry was in, which was removed from the paths.
        public var rootFolderName: String?
        /// The bytes written.
        public var byteCount: UInt64
    }

    /// The profile for archives on disk: Store and Deflate, ZIP64,
    /// normalized names, collisions regardless of case and Unicode form, and
    /// limits for large archives.
    public static var largeArchiveProfile: ZIPReadProfile {
        var profile = ZipArchive.profile()
        profile.limits = .zip64Archives
        profile.zip64 = true
        return profile
    }

    /// Unpacks the archive at `archive` into a new project folder at
    /// `destination` without loading it into memory.
    ///
    /// The whole archive is checked before anything is written; each entry
    /// is then streamed to its file in pieces of at most 64 KiB and checked
    /// against its size and CRC-32. The folder appears complete or not at
    /// all: on a damaged entry, an I/O error or cancellation nothing is left
    /// behind. Symbolic links are skipped, like macOS metadata and hidden items.
    @discardableResult
    public static func unpack(
        archiveAt archive: URL, to destination: URL, profile: ZIPReadProfile = largeArchiveProfile
    ) throws -> UnpackedArchive {
        let reader: ZIPReader
        do {
            reader = try ZIPReader(ZIPFileSource(url: archive, followSymbolicLinks: true), profile: profile)
        } catch let error as ZIPError {
            throw ZipArchive.Error(error)
        }
        var sources: [String: ZIPEntry] = [:]
        let placeholders = reader.entries.compactMap { entry -> ZipArchive.Entry? in
            guard entry.kind != .symbolicLink else { return nil }
            sources[entry.path] = entry
            return ZipArchive.Entry(
                path: entry.path, isDirectory: entry.kind == .directory, modified: entry.modified.date())
        }
        let layout = try arrange(placeholders)
        let prefix = layout.rootFolderName.map { $0 + "/" } ?? ""

        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).unpacking-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        var bytes: UInt64 = 0
        do {
            for item in layout.entries {
                let url = item.path.split(separator: "/").reduce(staging) { $0.appendingPathComponent(String($1)) }
                if item.isDirectory {
                    try manager.createDirectory(at: url, withIntermediateDirectories: true)
                } else {
                    guard let entry = sources[prefix + item.path] else { continue }
                    try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    var sink = try FileSink(url)
                    do {
                        try reader.extract(entry, to: &sink)
                    } catch let error as ZIPError {
                        throw ZipArchive.Error(error)
                    }
                    bytes += entry.size
                }
                if let modified = item.modified {
                    try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
                }
            }
            try manager.moveItem(at: staging, to: destination)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
        return UnpackedArchive(
            filePaths: layout.filePaths, rootFolderName: layout.rootFolderName, byteCount: bytes)
    }

    /// Writes an entry to a new file; closes it on finish or abort.
    private struct FileSink: ZIPEntrySink {
        let handle: FileHandle

        init(_ url: URL) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
            }
            handle = try FileHandle(forWritingTo: url)
        }

        mutating func write(_ bytes: UnsafeRawBufferPointer) throws {
            try handle.write(contentsOf: Data(bytes))
        }

        mutating func finish() throws { try handle.close() }
        mutating func abort() { try? handle.close() }
    }

    private static func relativePath(of url: URL, in root: URL) -> String? {
        // Don't resolve the file itself: a symbolic link must keep its own
        // path. The enumerator may report /private/var for a root of /var.
        let file = url.standardizedFileURL.path
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let alternate = base.hasPrefix("/private/") ? String(base.dropFirst("/private".count)) : "/private" + base
        for prefix in [base, alternate] where file.hasPrefix(prefix) && file.count > prefix.count {
            return String(file.dropFirst(prefix.count))
        }
        return nil
    }
}
