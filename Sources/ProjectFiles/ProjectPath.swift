import Foundation

/// Paths of files in a project folder, such as `chapters/intro.typ`: always
/// relative to the folder, with `/` between components.
public enum ProjectPath {
    /// The project path of `url` in `root`, or `nil` if it isn't inside
    /// `root`. Symbolic links are resolved first, so `/tmp` and
    /// `/private/tmp` match.
    public static func of(_ url: URL, in root: URL) -> String? {
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard file.hasPrefix(prefix), file.count > prefix.count else { return nil }
        var path = String(file.dropFirst(prefix.count))
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The location of a project path in `root`, or `nil` if the path
    /// leaves the folder, such as `../secret.typ`.
    public static func url(of path: String, in root: URL) -> URL? {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !path.hasPrefix("/"),
            !components.contains(where: { $0 == ".." || $0 == "." })
        else { return nil }
        return components.reduce(root) { $0.appendingPathComponent(String($1)) }
    }

    /// Where `path` is after the item at `source` moved to `destination`:
    /// the same path if it's neither the item nor inside it.
    ///
    /// Use it to follow an open file or a setting, such as the main file,
    /// when a file or one of its folders is renamed or moved.
    public static func moved(_ path: String, from source: String, to destination: String) -> String {
        if path == source { return destination }
        guard path.hasPrefix(source + "/") else { return path }
        return destination + path.dropFirst(source.count)
    }

    /// Whether `path` is the item at `ancestor` or inside it.
    public static func isInside(_ path: String, _ ancestor: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor + "/")
    }
}
