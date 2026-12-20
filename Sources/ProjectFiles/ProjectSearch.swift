import Foundation

/// What to look for in a project: the text and how it matches.
public struct ProjectSearchQuery: Hashable, Sendable {
    /// The text, or a regular expression when ``isRegularExpression``.
    public var text: String
    /// Whether upper and lower case must match.
    public var isCaseSensitive: Bool
    /// Whether matches must be whole words: not preceded or followed by a
    /// letter, digit or `_`.
    public var matchesWholeWords: Bool
    /// Whether ``text`` is an ICU regular expression, such as `#set\s+text`.
    /// A replacement can then use `$1` for the first group and `\$` for a
    /// dollar sign.
    public var isRegularExpression: Bool

    public init(
        _ text: String, isCaseSensitive: Bool = false, matchesWholeWords: Bool = false,
        isRegularExpression: Bool = false
    ) {
        self.text = text
        self.isCaseSensitive = isCaseSensitive
        self.matchesWholeWords = matchesWholeWords
        self.isRegularExpression = isRegularExpression
    }

    /// Whether there is nothing to look for.
    public var isEmpty: Bool { text.isEmpty }

    /// The compiled query.
    /// - Throws: ``ProjectSearchError/invalidPattern(_:)`` for a regular
    ///   expression that doesn't compile.
    public func matcher() throws -> ProjectSearchMatcher {
        try ProjectSearchMatcher(self)
    }
}

/// Why a search didn't run.
public enum ProjectSearchError: Error, Equatable, Sendable, LocalizedError {
    /// The regular expression doesn't compile.
    case invalidPattern(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPattern(let pattern): "“\(pattern)” isn’t a valid regular expression."
        }
    }
}

/// A compiled ``ProjectSearchQuery`` that finds and replaces matches in a
/// text. Ranges are UTF-16 ranges, as `NSString` and text views count.
public struct ProjectSearchMatcher: @unchecked Sendable {
    // NSRegularExpression is immutable and safe to share between threads.
    private let expression: NSRegularExpression
    /// The query it was made from.
    public let query: ProjectSearchQuery

    init(_ query: ProjectSearchQuery) throws {
        self.query = query
        var pattern = query.isRegularExpression ? query.text : NSRegularExpression.escapedPattern(for: query.text)
        if query.matchesWholeWords {
            pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{N}_])"
        }
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !query.isCaseSensitive { options.insert(.caseInsensitive) }
        do {
            expression = try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            throw ProjectSearchError.invalidPattern(query.text)
        }
    }

    /// The ranges of the matches in `text`, in order. Empty matches, such
    /// as of `^`, are left out.
    public func ranges(in text: String) -> [NSRange] {
        results(in: text).map(\.range)
    }

    private func results(in text: String) -> [NSTextCheckingResult] {
        let string = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: string.length))
            .filter { $0.range.length > 0 }
    }

    /// The text that replaces a match: `template` as typed for a plain
    /// query, with `$1` and the like filled in for a regular expression.
    private func replacement(for result: NSTextCheckingResult, in text: String, template: String) -> String {
        guard query.isRegularExpression else { return template }
        return expression.replacementString(for: result, in: text, offset: 0, template: template)
    }

    /// `text` with matches replaced.
    /// - Parameters:
    ///   - template: The replacement; see ``ProjectSearchQuery/isRegularExpression``.
    ///   - ranges: The matches to replace, or `nil` for all. A range that
    ///     isn't a match of `text` (any more) is skipped.
    /// - Returns: The new text and the number of replaced matches.
    public func replacing(
        in text: String, with template: String, only ranges: Set<NSRange>? = nil
    ) -> (text: String, count: Int) {
        guard let edit = edit(in: text, with: template, only: ranges) else { return (text, 0) }
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        return (result, edit.count)
    }

    /// The replacement of matches in `text` as one edit: the span from the
    /// first to the last replaced match and the new text of that span, so a
    /// text view can apply it as a single undoable change.
    /// - Returns: The edit, or `nil` if nothing matches.
    public func edit(in text: String, with template: String, only ranges: Set<NSRange>? = nil) -> ProjectTextEdit? {
        let chosen = results(in: text).filter { ranges?.contains($0.range) ?? true }
        guard let first = chosen.first, let last = chosen.last else { return nil }
        let string = text as NSString
        var replacement = ""
        var position = first.range.location
        for result in chosen {
            replacement += string.substring(with: NSRange(location: position, length: result.range.location - position))
            replacement += self.replacement(for: result, in: text, template: template)
            position = NSMaxRange(result.range)
        }
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        return ProjectTextEdit(range: span, replacement: replacement, count: chosen.count)
    }
}

/// A change of a text: a UTF-16 range and what replaces it.
public struct ProjectTextEdit: Hashable, Sendable {
    /// The UTF-16 range of the old text.
    public var range: NSRange
    /// The new text of the range.
    public var replacement: String
    /// How many matches it replaces.
    public var count: Int

    public init(range: NSRange, replacement: String, count: Int) {
        self.range = range
        self.replacement = replacement
        self.count = count
    }
}

/// A match in a file of the project.
public struct ProjectSearchMatch: Hashable, Sendable, Identifiable {
    /// The file's project path, such as `chapters/intro.typ`.
    public var path: String
    /// The UTF-16 range in the file's text.
    public var range: NSRange
    /// The line, from 1.
    public var line: Int
    /// The line's text around the match, without leading spaces; may start
    /// or end with `…` when the line is long.
    public var preview: String
    /// The match's UTF-16 range in ``preview``.
    public var previewRange: NSRange

    public var id: String { "\(path):\(range.location):\(range.length)" }

    public init(path: String, range: NSRange, line: Int, preview: String, previewRange: NSRange) {
        self.path = path
        self.range = range
        self.line = line
        self.preview = preview
        self.previewRange = previewRange
    }
}

/// The matches in one file.
public struct ProjectSearchFile: Hashable, Sendable, Identifiable {
    /// The file's project path.
    public var path: String
    /// Its matches, in order.
    public var matches: [ProjectSearchMatch]

    public var id: String { path }

    public init(path: String, matches: [ProjectSearchMatch]) {
        self.path = path
        self.matches = matches
    }
}

/// The matches of a search, grouped by file.
public struct ProjectSearchResults: Hashable, Sendable {
    /// The files with matches, sorted by path as the Finder sorts names.
    public var files: [ProjectSearchFile]
    /// Whether the search stopped at ``ProjectSearch/maximumMatches``.
    public var isTruncated: Bool

    public init(files: [ProjectSearchFile] = [], isTruncated: Bool = false) {
        self.files = files
        self.isTruncated = isTruncated
    }

    /// No matches.
    public static let empty = ProjectSearchResults()

    /// The number of matches in all files.
    public var matchCount: Int { files.reduce(0) { $0 + $1.matches.count } }
}

/// Finds and replaces text in every text file of a project folder.
///
/// A window passes the texts of its open files, so unsaved edits are
/// searched and replaced in the editor (undoable there), while other files
/// are read from and written to disk.
public enum ProjectSearch {
    /// Larger files are left out.
    public static let maximumFileBytes = 4 * 1024 * 1024
    /// A search stops after this many matches.
    public static let maximumMatches = 5_000
    /// The most UTF-16 units of a line shown before a match.
    static let previewLead = 40
    /// The most UTF-16 units of a preview.
    static let previewLength = 160

    /// The text files of a project folder by project path: files that are
    /// UTF-8 text, not larger than ``maximumFileBytes``, outside
    /// ``ProjectFolder/ignoredNames``.
    public static func textFiles(in root: URL, fileManager: FileManager = .default) -> [String: String] {
        var texts: [String: String] = [:]
        for path in filePaths(in: root, fileManager: fileManager) {
            guard let url = ProjectPath.url(of: path, in: root), let text = readText(url) else { continue }
            texts[path] = text
        }
        return texts
    }

    /// The project paths of the files in a folder, without ignored names.
    static func filePaths(in root: URL, fileManager: FileManager) -> [String] {
        var result: [String] = []
        var folders = [(url: root, path: "")]
        while let (folder, prefix) = folders.popLast() {
            guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where !ProjectFolder.ignoredNames.contains(name) {
                let url = folder.appendingPathComponent(name)
                let path = prefix.isEmpty ? name : prefix + "/" + name
                var isDirectory: ObjCBool = false
                // Links aren't followed, so a link to a parent can't loop.
                let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink ?? false
                guard !isLink, fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    folders.append((url, path))
                } else {
                    result.append(path)
                }
            }
        }
        return result
    }

    /// The text of a file, or `nil` if it's too large or not UTF-8 text.
    public static func readText(_ url: URL) -> String? {
        guard let size = FileSnapshot.of(url)?.size, size <= maximumFileBytes,
            let data = try? Data(contentsOf: url), !data.contains(0)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Finds the matches of a query in texts.
    /// - Parameters:
    ///   - query: What to find.
    ///   - texts: The texts by project path.
    ///   - limit: The most matches to find.
    /// - Throws: ``ProjectSearchError/invalidPattern(_:)``.
    public static func search(
        _ query: ProjectSearchQuery, in texts: [String: String], limit: Int = maximumMatches
    ) throws -> ProjectSearchResults {
        guard !query.isEmpty else { return .empty }
        let matcher = try query.matcher()
        var files: [ProjectSearchFile] = []
        var remaining = limit
        let paths = texts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for path in paths {
            guard remaining > 0 else { return ProjectSearchResults(files: files, isTruncated: true) }
            let text = texts[path]!
            var ranges = matcher.ranges(in: text)
            guard !ranges.isEmpty else { continue }
            if ranges.count > remaining {
                ranges = Array(ranges.prefix(remaining))
                remaining = 0
                files.append(ProjectSearchFile(path: path, matches: matches(ranges, in: text, path: path)))
                return ProjectSearchResults(files: files, isTruncated: true)
            }
            remaining -= ranges.count
            files.append(ProjectSearchFile(path: path, matches: matches(ranges, in: text, path: path)))
        }
        return ProjectSearchResults(files: files)
    }

    /// Finds the matches of a query in a project folder. Open files are
    /// searched as their editors show them, saved or not.
    /// - Parameters:
    ///   - open: The texts of open files by project path; they replace the
    ///     files on disk.
    public static func search(
        _ query: ProjectSearchQuery, in root: URL, open: [String: String] = [:], limit: Int = maximumMatches
    ) throws -> ProjectSearchResults {
        guard !query.isEmpty else { return .empty }
        _ = try query.matcher()
        let texts = textFiles(in: root).merging(open) { _, open in open }
        return try search(query, in: texts, limit: limit)
    }

    /// Describes matches with line numbers and previews.
    static func matches(_ ranges: [NSRange], in text: String, path: String) -> [ProjectSearchMatch] {
        let string = text as NSString
        var line = 1
        var position = 0
        return ranges.map { range in
            // Count lines incrementally; ranges are in order.
            while position < range.location {
                let unit = string.character(at: position)
                if unit == 0x0A
                    || (unit == 0x0D && (position + 1 >= string.length || string.character(at: position + 1) != 0x0A))
                {
                    line += 1
                }
                position += 1
            }
            let (preview, previewRange) = self.preview(of: range, in: string)
            return ProjectSearchMatch(
                path: path, range: range, line: line, preview: preview, previewRange: previewRange)
        }
    }

    /// The line around a match, trimmed, with the match's range in it.
    static func preview(of range: NSRange, in string: NSString) -> (String, NSRange) {
        let lineRange = string.lineRange(for: NSRange(location: range.location, length: 0))
        var start = lineRange.location
        var end = NSMaxRange(lineRange)
        // Drop the line break and leading spaces.
        while end > start, [0x0A, 0x0D].contains(string.character(at: end - 1)) { end -= 1 }
        while start < range.location, [0x20, 0x09].contains(string.character(at: start)) { start += 1 }
        var prefix = ""
        var suffix = ""
        if range.location - start > previewLead {
            start = range.location - previewLead
            // Don't split a surrogate pair.
            if start > 0, UTF16.isTrailSurrogate(string.character(at: start)) { start += 1 }
            prefix = "…"
        }
        let matchEnd = min(NSMaxRange(range), end)
        if end - start > previewLength {
            var cut = max(matchEnd, start + previewLength)
            if cut < end, UTF16.isTrailSurrogate(string.character(at: cut)) { cut += 1 }
            if cut < end {
                end = cut
                suffix = "…"
            }
        }
        let body = string.substring(with: NSRange(location: start, length: end - start))
        let location = (prefix as NSString).length + range.location - start
        return (prefix + body + suffix, NSRange(location: location, length: matchEnd - range.location))
    }
}

/// Replaced texts of files on disk, which can be written back.
///
/// Each change remembers the text before and after, so ``inverse`` undoes a
/// replacement; a file that changed since is left alone.
public struct ProjectTextChanges: Hashable, Sendable {
    /// One file's change.
    public struct Change: Hashable, Sendable {
        /// The project path.
        public var path: String
        /// The text it had.
        public var before: String
        /// The text it gets.
        public var after: String
        /// How many matches it replaces.
        public var count: Int

        public init(path: String, before: String, after: String, count: Int = 1) {
            self.path = path
            self.before = before
            self.after = after
            self.count = count
        }
    }

    /// The changes, one per file.
    public var changes: [Change]

    public init(_ changes: [Change] = []) {
        self.changes = changes
    }

    /// The changes that undo these.
    public var inverse: ProjectTextChanges {
        ProjectTextChanges(changes.map { Change(path: $0.path, before: $0.after, after: $0.before, count: $0.count) })
    }

    /// The project paths of the files.
    public var paths: [String] { changes.map(\.path) }

    /// How many matches they replace.
    public var count: Int { changes.reduce(0) { $0 + $1.count } }

    /// Whether nothing changes.
    public var isEmpty: Bool { changes.isEmpty }

    /// The replacement of a query's matches in files on disk.
    /// - Parameters:
    ///   - query: What to replace.
    ///   - template: The replacement.
    ///   - paths: The files, by project path.
    ///   - root: The project folder.
    ///   - ranges: The matches to replace by path, or `nil` for all matches
    ///     of a file.
    public static func replacing(
        _ query: ProjectSearchQuery, with template: String, inFiles paths: [String], of root: URL,
        only ranges: [String: Set<NSRange>]? = nil
    ) throws -> ProjectTextChanges {
        let matcher = try query.matcher()
        var changes: [Change] = []
        for path in paths {
            guard let url = ProjectPath.url(of: path, in: root), let text = ProjectSearch.readText(url) else {
                continue
            }
            let result = matcher.replacing(in: text, with: template, only: ranges.map { $0[path] ?? [] })
            if result.count > 0 {
                changes.append(Change(path: path, before: text, after: result.text, count: result.count))
            }
        }
        return ProjectTextChanges(changes)
    }

    /// Writes each file's new text where the file still has the old text.
    /// - Returns: The project paths of files that were left alone because
    ///   they changed since, or are gone.
    @discardableResult
    public func write(in root: URL) throws -> [String] {
        var skipped: [String] = []
        for change in changes {
            guard let url = ProjectPath.url(of: change.path, in: root),
                ProjectSearch.readText(url) == change.before
            else {
                skipped.append(change.path)
                continue
            }
            try Data(change.after.utf8).write(to: url, options: .atomic)
        }
        return skipped
    }
}
