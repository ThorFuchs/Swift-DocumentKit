import Foundation
import ProjectFiles
import Testing

/// A temporary folder with the given items; paths ending in `/` are folders.
private func makeFolder(_ paths: [String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("projectfiles-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for path in paths {
        let url = root.appendingPathComponent(path)
        if path.hasSuffix("/") {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
    }
    return root.standardizedFileURL
}

private func names(in folder: URL) throws -> [String] {
    try ProjectFolder.items(in: folder).map(\.name)
}

@Suite("Project folder")
struct ProjectFolderTests {
    @Test func listsFoldersFirstAndSkipsToolData() throws {
        let root = try makeFolder([
            "README.md", "b.swift", "a10.txt", "a2.txt", ".gitignore",
            "Sources/", "docs/", ".git/HEAD", ".build/debug/", ".DS_Store",
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        let items = try ProjectFolder.items(in: root)

        #expect(items.map(\.name) == ["docs", "Sources", ".gitignore", "a2.txt", "a10.txt", "b.swift", "README.md"])
        #expect(items.map(\.isDirectory) == [true, true, false, false, false, false, false])
        #expect(items.first { $0.name == "b.swift" }?.size == 7)
        #expect(items.first { $0.name == "docs" }?.size == nil)
    }

    @Test func snapshotsNoticeChanges() throws {
        let root = try makeFolder(["a.txt"])
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("a.txt")
        let known = FileSnapshot.of(url)

        try Data("longer text".utf8).write(to: url)
        let current = FileSnapshot.of(url)

        #expect(ExternalChange(current: current, known: known, hasUnsavedEdits: false) == .reload)
        #expect(ExternalChange(current: current, known: known, hasUnsavedEdits: true) == .conflict)
        #expect(ExternalChange(current: current, known: current, hasUnsavedEdits: true) == ExternalChange.none)
        #expect(ExternalChange(current: nil, known: known, hasUnsavedEdits: false) == .removed)
    }
}

@Suite("Project paths")
struct ProjectPathTests {
    @Test func convertsBetweenURLsAndPaths() throws {
        let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        #expect(ProjectPath.of(root.appendingPathComponent("chapters/intro.typ"), in: root) == "chapters/intro.typ")
        #expect(ProjectPath.of(root, in: root) == nil)
        #expect(ProjectPath.of(URL(fileURLWithPath: "/tmp/projectile/a"), in: root) == nil)
        #expect(ProjectPath.url(of: "a/b.typ", in: root)?.path == "/tmp/project/a/b.typ")
        #expect(ProjectPath.url(of: "../secret", in: root) == nil)
        #expect(ProjectPath.url(of: "/etc/passwd", in: root) == nil)
    }

    @Test func followsMoves() {
        #expect(ProjectPath.moved("main.typ", from: "main.typ", to: "thesis.typ") == "thesis.typ")
        #expect(ProjectPath.moved("ch/a.typ", from: "ch", to: "chapters") == "chapters/a.typ")
        #expect(ProjectPath.moved("chx/a.typ", from: "ch", to: "chapters") == "chx/a.typ")
        #expect(ProjectPath.isInside("ch/a.typ", "ch"))
        #expect(!ProjectPath.isInside("chx", "ch"))
    }
}

@Suite("File names")
struct ProjectFileNameTests {
    @Test func validatesNames() throws {
        #expect(try ProjectFileName.validated("  intro.typ ") == "intro.typ")
        #expect(try ProjectFileName.validated(".gitignore") == ".gitignore")
        for bad in ["", "  ", ".", "..", "a/b", "a:b", "a\nb", String(repeating: "x", count: 256)] {
            #expect(throws: ProjectFileError.self) { try ProjectFileName.validated(bad) }
        }
    }

    @Test func numbersCopiesLikeTheFinder() {
        let taken: Set = ["figure.png", "figure 2.png", "notes", ".gitignore"]
        #expect(ProjectFileName.unique("new.png") { taken.contains($0) } == "new.png")
        #expect(ProjectFileName.unique("figure.png") { taken.contains($0) } == "figure 3.png")
        #expect(ProjectFileName.unique("figure 2.png") { taken.contains($0) } == "figure 3.png")
        #expect(ProjectFileName.unique("notes") { taken.contains($0) } == "notes 2")
        #expect(ProjectFileName.unique(".gitignore") { taken.contains($0) } == ".gitignore 2")
    }
}

@Suite("File operations")
struct ProjectFileOperationsTests {
    @Test func createsFilesAndFolders() throws {
        let root = try makeFolder(["main.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFileOperations(root: root)

        let folder = try files.createFolder(named: "chapters", in: root)
        let file = try files.createFile(named: "intro.typ", in: folder, contents: Data("= Intro".utf8))

        #expect(try String(contentsOf: file, encoding: .utf8) == "= Intro")
        #expect(try names(in: root) == ["chapters", "main.typ"])
        #expect(throws: ProjectFileError.alreadyExists("main.typ")) {
            try files.createFile(named: "main.typ", in: root)
        }
        #expect(throws: ProjectFileError.alreadyExists("chapters")) {
            try files.createFolder(named: "chapters", in: root)
        }
        #expect(throws: ProjectFileError.invalidName("a/b")) {
            try files.createFile(named: "a/b", in: root)
        }
    }

    @Test func renames() throws {
        let root = try makeFolder(["main.typ", "intro.typ", "img/"])
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFileOperations(root: root)

        let renamed = try files.rename(root.appendingPathComponent("intro.typ"), to: "Intro.typ")
        #expect(renamed.lastPathComponent == "Intro.typ")
        #expect(try names(in: root) == ["img", "Intro.typ", "main.typ"])

        let folder = try files.rename(root.appendingPathComponent("img"), to: "images")
        #expect(folder.lastPathComponent == "images")

        #expect(throws: ProjectFileError.alreadyExists("main.typ")) {
            try files.rename(renamed, to: "main.typ")
        }
        #expect(throws: ProjectFileError.notFound("gone.typ")) {
            try files.rename(root.appendingPathComponent("gone.typ"), to: "x.typ")
        }
        #expect(throws: ProjectFileError.self) {
            try files.rename(root, to: "other")
        }
    }

    @Test func movesInsideTheProject() throws {
        let root = try makeFolder(["main.typ", "a.png", "ch/", "ch/sub/", "other/a.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFileOperations(root: root)
        let chapters = root.appendingPathComponent("ch")

        let moved = try files.move(root.appendingPathComponent("main.typ"), into: chapters)
        #expect(ProjectPath.of(moved, in: root) == "ch/main.typ")
        #expect(try files.move(moved, into: chapters) == moved)

        #expect(throws: ProjectFileError.moveIntoItself("ch")) {
            try files.move(chapters, into: chapters.appendingPathComponent("sub"))
        }
        #expect(throws: ProjectFileError.alreadyExists("a.png")) {
            try files.move(root.appendingPathComponent("a.png"), into: root.appendingPathComponent("other"))
        }
        let outside = FileManager.default.temporaryDirectory
        #expect(throws: ProjectFileError.outsideProject(outside.lastPathComponent)) {
            try files.move(root.appendingPathComponent("a.png"), into: outside)
        }
    }

    @Test func importsWithFreeNames() throws {
        let root = try makeFolder(["figure.png", "images/"])
        let source = try makeFolder(["figure.png", "data/table.csv"])
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
        }
        let files = ProjectFileOperations(root: root)

        let copies = try files.importItems(
            [source.appendingPathComponent("figure.png"), source.appendingPathComponent("data")], into: root)

        #expect(copies.map(\.lastPathComponent) == ["figure 2.png", "data"])
        #expect(try String(contentsOf: copies[0], encoding: .utf8) == "figure.png")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("data/table.csv").path))

        let pasted = try files.importData(Data([1, 2]), named: "figure.png", into: root)
        #expect(pasted.lastPathComponent == "figure 3.png")

        #expect(throws: ProjectFileError.moveIntoItself("images")) {
            try files.importItems([root.appendingPathComponent("images")], into: root.appendingPathComponent("images"))
        }
    }

    @Test func deletes() throws {
        let root = try makeFolder(["main.typ", "old/x.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFileOperations(root: root)

        try files.delete(root.appendingPathComponent("old"))

        #expect(try names(in: root) == ["main.typ"])
        #expect(throws: ProjectFileError.self) { try files.delete(root) }
    }

    #if os(macOS)
    @Test func movesToTheTrash() throws {
        let root = try makeFolder(["main.typ", "draft.typ"])
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFileOperations(root: root)

        let trashed = try files.moveToTrash(root.appendingPathComponent("draft.typ"))

        #expect(try names(in: root) == ["main.typ"])
        if let trashed { try? FileManager.default.removeItem(at: trashed) }
    }
    #endif
}
