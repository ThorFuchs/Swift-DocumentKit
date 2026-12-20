import Foundation

/// What a file looked like on disk, to notice when something else changes
/// it, such as `git checkout` in a terminal.
public struct FileSnapshot: Equatable, Sendable {
    /// The modification date.
    public var modificationDate: Date?
    /// The size in bytes.
    public var size: Int?

    public init(modificationDate: Date?, size: Int?) {
        self.modificationDate = modificationDate
        self.size = size
    }

    /// The file's current state, or `nil` if it doesn't exist.
    ///
    /// It asks the file system each time. `URL.resourceValues(forKeys:)`
    /// would not do: on Apple platforms a `URL` caches them, so a change
    /// would go unnoticed.
    public static func of(_ url: URL, fileManager: FileManager = .default) -> FileSnapshot? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return nil }
        let size = attributes[.size] as? Int ?? (attributes[.size] as? NSNumber)?.intValue
        return FileSnapshot(modificationDate: attributes[.modificationDate] as? Date, size: size)
    }
}

/// What to do when a file changed on disk while it's open.
public enum ExternalChange: Equatable, Sendable {
    /// Nothing changed.
    case none
    /// It changed and the editor has no unsaved edits: reload it.
    case reload
    /// It changed and the editor has unsaved edits: ask.
    case conflict
    /// It was deleted or moved away.
    case removed

    /// Compares a file with the snapshot taken when it was last read or
    /// saved.
    ///
    /// - Parameters:
    ///   - current: The file's state now, or `nil` if it's gone.
    ///   - known: The state when it was last read or saved.
    ///   - hasUnsavedEdits: Whether the editor's text differs from what was
    ///     last read or saved.
    public init(current: FileSnapshot?, known: FileSnapshot?, hasUnsavedEdits: Bool) {
        guard let current else {
            self = known == nil ? .none : .removed
            return
        }
        if current == known {
            self = .none
        } else {
            self = hasUnsavedEdits ? .conflict : .reload
        }
    }
}
