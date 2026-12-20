import Foundation
import ProjectFiles
import Testing

/// A temporary folder with files and their texts.
private func makeProject(_ files: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("projectsearch-\(UUID().uuidString)", isDirectory: true)
    for (path, text) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    return root.standardizedFileURL
}

private func read(_ path: String, in root: URL) throws -> String {
    String(decoding: try Data(contentsOf: root.appendingPathComponent(path)), as: UTF8.self)
}

@Suite("Project search")
struct ProjectSearchTests {
    @Test func plainTextIgnoresCaseByDefault() throws {
        let matcher = try ProjectSearchQuery("typst").matcher()
        #expect(
            matcher.ranges(in: "Typst and typst, TYPST.") == [
                NSRange(location: 0, length: 5), NSRange(location: 10, length: 5), NSRange(location: 17, length: 5),
            ])
        let exact = try ProjectSearchQuery("typst", isCaseSensitive: true).matcher()
        #expect(exact.ranges(in: "Typst and typst") == [NSRange(location: 10, length: 5)])
    }

    @Test func plainTextTreatsRegexCharactersLiterally() throws {
        let matcher = try ProjectSearchQuery("#set text(").matcher()
        #expect(matcher.ranges(in: "#set text(lang: \"de\")\n#set text(size: 11pt)").count == 2)
        let dollar = try ProjectSearchQuery("$x$").matcher()
        #expect(dollar.ranges(in: "Let $x$ be") == [NSRange(location: 4, length: 3)])
    }

    @Test func wholeWordsSkipPartsOfWords() throws {
        let matcher = try ProjectSearchQuery("fig", matchesWholeWords: true).matcher()
        #expect(
            matcher.ranges(in: "fig figure fig_1 fig. @fig äfig") == [
                NSRange(location: 0, length: 3), NSRange(location: 17, length: 3), NSRange(location: 23, length: 3),
            ])
        // A query that starts or ends with punctuation still works.
        let label = try ProjectSearchQuery("<intro>", matchesWholeWords: true).matcher()
        #expect(label.ranges(in: "= Intro <intro>") == [NSRange(location: 8, length: 7)])
    }

    @Test func regularExpressionsWithGroups() throws {
        let query = ProjectSearchQuery(#"#set text\(size: (\d+)pt\)"#, isRegularExpression: true)
        let matcher = try query.matcher()
        let result = matcher.replacing(in: "#set text(size: 11pt)\nbody", with: "#set text(size: $1.5pt)")
        #expect(result.text == "#set text(size: 11.5pt)\nbody")
        #expect(result.count == 1)
        // ^ and $ match at lines; empty matches are left out.
        let lines = try ProjectSearchQuery("^= ", isRegularExpression: true).matcher()
        #expect(lines.ranges(in: "= A\ntext\n= B").count == 2)
        #expect(try ProjectSearchQuery("x*", isRegularExpression: true).matcher().ranges(in: "abc").isEmpty)
    }

    @Test func plainReplacementKeepsDollarSigns() throws {
        let matcher = try ProjectSearchQuery("pi").matcher()
        #expect(matcher.replacing(in: "pi and pi", with: "$pi$").text == "$pi$ and $pi$")
    }

    @Test func invalidRegularExpressionThrows() {
        #expect(throws: ProjectSearchError.invalidPattern("(a")) {
            try ProjectSearchQuery("(a", isRegularExpression: true).matcher()
        }
    }

    @Test func replacesOnlyChosenMatches() throws {
        let matcher = try ProjectSearchQuery("a").matcher()
        let result = matcher.replacing(
            in: "a-a-a", with: "bb", only: [NSRange(location: 2, length: 1), NSRange(location: 3, length: 1)])
        // Location 3 isn't a match, so it is skipped.
        #expect(result.text == "a-bb-a")
        #expect(result.count == 1)
    }

    @Test func editSpansFirstToLastMatch() throws {
        let matcher = try ProjectSearchQuery("old").matcher()
        let edit = try #require(matcher.edit(in: "x old y old z", with: "new"))
        #expect(edit.range == NSRange(location: 2, length: 9))
        #expect(edit.replacement == "new y new")
        #expect(edit.count == 2)
        #expect(matcher.edit(in: "nothing", with: "new") == nil)
    }

    @Test func groupsMatchesByFileWithLinesAndPreviews() throws {
        let texts = [
            "main.typ": "= Intro\n  See @fig-a and @fig-b.\r\nMore",
            "chapters/b.typ": "nothing",
            "chapters/a.typ": "@fig-a",
        ]
        let results = try ProjectSearch.search(ProjectSearchQuery("@fig"), in: texts)
        #expect(results.files.map(\.path) == ["chapters/a.typ", "main.typ"])
        #expect(results.matchCount == 3)
        #expect(!results.isTruncated)
        let main = try #require(results.files.last)
        #expect(main.matches.map(\.line) == [2, 2])
        #expect(main.matches[0].preview == "See @fig-a and @fig-b.")
        let preview = main.matches[1].preview as NSString
        #expect(preview.substring(with: main.matches[1].previewRange) == "@fig")
        #expect(main.matches[0].range == NSRange(location: 14, length: 4))
    }

    @Test func countsLinesAfterCRLFAndCR() throws {
        let results = try ProjectSearch.search(ProjectSearchQuery("x"), in: ["a.txt": "a\r\nb\rc\nx"])
        #expect(results.files.first?.matches.first?.line == 4)
    }

    @Test func longLinesAreShortenedAroundTheMatch() throws {
        let line = String(repeating: "a", count: 300) + "MATCH" + String(repeating: "b", count: 300)
        let results = try ProjectSearch.search(ProjectSearchQuery("match"), in: ["a.txt": line])
        let match = try #require(results.files.first?.matches.first)
        #expect(match.preview.hasPrefix("…"))
        #expect(match.preview.hasSuffix("…"))
        #expect((match.preview as NSString).substring(with: match.previewRange) == "MATCH")
        #expect((match.preview as NSString).length < 200)
    }

    @Test func stopsAtTheLimit() throws {
        let texts = ["a.txt": "x x x", "b.txt": "x x"]
        let results = try ProjectSearch.search(ProjectSearchQuery("x"), in: texts, limit: 4)
        #expect(results.matchCount == 4)
        #expect(results.isTruncated)
    }

    @Test func searchesTextFilesOfAFolderAndOpenTexts() throws {
        let root = try makeProject([
            "main.typ": "#import \"lib.typ\": old",
            "lib.typ": "#let old = 1",
            "notes/readme.md": "old notes",
            ".git/config": "old",
            "image.png": "old\u{0}binary",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Set(ProjectSearch.textFiles(in: root).keys) == ["main.typ", "lib.typ", "notes/readme.md"])

        // The open file's unsaved text wins over the disk.
        let results = try ProjectSearch.search(
            ProjectSearchQuery("old", matchesWholeWords: true), in: root, open: ["lib.typ": "#let new = 1"])
        #expect(results.files.map(\.path) == ["main.typ", "notes/readme.md"])
    }

    @Test func replacesInFilesAndUndoes() throws {
        let root = try makeProject(["a.typ": "old old", "b.typ": "old", "c.typ": "none"])
        defer { try? FileManager.default.removeItem(at: root) }
        let changes = try ProjectTextChanges.replacing(
            ProjectSearchQuery("old"), with: "new", inFiles: ["a.typ", "b.typ", "c.typ"], of: root)
        #expect(changes.paths == ["a.typ", "b.typ"])
        #expect(changes.count == 3)
        #expect(changes.inverse.count == 3)
        #expect(try changes.write(in: root).isEmpty)
        #expect(try read("a.typ", in: root) == "new new")
        #expect(try read("b.typ", in: root) == "new")

        // Undo skips a file that changed since.
        try Data("edited".utf8).write(to: root.appendingPathComponent("b.typ"))
        #expect(try changes.inverse.write(in: root) == ["b.typ"])
        #expect(try read("a.typ", in: root) == "old old")
        #expect(try read("b.typ", in: root) == "edited")
    }

    @Test func replacesChosenMatchesInFiles() throws {
        let root = try makeProject(["a.typ": "old old", "b.typ": "old"])
        defer { try? FileManager.default.removeItem(at: root) }
        let changes = try ProjectTextChanges.replacing(
            ProjectSearchQuery("old"), with: "new", inFiles: ["a.typ", "b.typ"], of: root,
            only: ["a.typ": [NSRange(location: 4, length: 3)]])
        try changes.write(in: root)
        #expect(try read("a.typ", in: root) == "old new")
        #expect(try read("b.typ", in: root) == "old")
    }
}
