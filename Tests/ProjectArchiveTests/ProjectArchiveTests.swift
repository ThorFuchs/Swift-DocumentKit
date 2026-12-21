import Foundation
import Testing
import ZIPFormat

@testable import ProjectArchive

/// A temporary folder with the given items; paths ending in `/` are folders.
private func makeFolder(_ items: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("projectarchive-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for (path, text) in items {
        let url = root.appendingPathComponent(path)
        if path.hasSuffix("/") {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }
    return root.standardizedFileURL
}

private func scratch() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("projectarchive-\(UUID().uuidString)")
}

private func text(_ entries: [ZipArchive.Entry], _ path: String) -> String? {
    entries.first { $0.path == path }.map { String(decoding: $0.data, as: UTF8.self) }
}

@Suite("ZIP archive")
struct ZipArchiveTests {
    @Test func roundTripsFilesFoldersAndDates() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let entries: [ZipArchive.Entry] = [
            .file("main.typ", Data("= Hallo Welt\n".utf8), modified: date),
            .file("Kapitel/Übersicht.typ", Data(String(repeating: "Typst ", count: 500).utf8)),
            .file("leer.typ", Data()),
            .directory("bilder"),
        ]
        let read = try ZipArchive.read(ZipArchive.write(entries))
        #expect(read.map(\.path) == ["main.typ", "Kapitel/Übersicht.typ", "leer.typ", "bilder"])
        #expect(read.map(\.isDirectory) == [false, false, false, true])
        #expect(read.map(\.data) == entries.map(\.data))
        let modified = try #require(read[0].modified)
        #expect(abs(modified.timeIntervalSince(date)) <= 2)
    }

    @Test func compressesWhatShrinks() throws {
        let repetitive = Data(String(repeating: "#set page(paper: \"a4\")\n", count: 1000).utf8)
        let archive = try ZipArchive.write([.file("a.typ", repetitive)])
        #expect(archive.count < repetitive.count / 10)
        // Bytes that don't shrink are stored as they are.
        var random = SystemRandomNumberGenerator()
        let noise = Data((0..<4096).map { _ in UInt8.random(in: 0...255, using: &random) })
        let stored = try ZipArchive.write([.file("noise.bin", noise)])
        #expect(stored.count < noise.count + 200)
        #expect(try ZipArchive.read(stored)[0].data == noise)
    }

    @Test func readsInfoZipArchives() throws {
        let entries = try ZipArchive.read(ZipFixtures.infoZip)
        #expect(entries.filter { !$0.isDirectory }.map(\.path).contains("Thesis/chapters/intro.typ"))
        #expect(text(entries, "Thesis/chapters/intro.typ") == "== Einleitung äöü\n")
        #expect(text(entries, "Thesis/main.typ")?.hasPrefix("#import \"chapters/intro.typ\"") == true)
    }

    @Test func readsStreamedArchivesWithDataDescriptors() throws {
        let entries = try ZipArchive.read(ZipFixtures.pythonStream)
        #expect(entries.map(\.path) == ["Kapitel/Übersicht.typ", "main.typ"])
        #expect(text(entries, "Kapitel/Übersicht.typ") == String(repeating: "= Übersicht\n", count: 10))
    }

    @Test(arguments: ["../evil.typ", "a/../../evil.typ", "/etc/passwd", "C:\\evil.typ", "..\\evil.typ"])
    func rejectsPathsThatLeaveTheArchive(path: String) throws {
        let archive = try ZipArchive.write([.file(path, Data("x".utf8))])
        #expect(throws: ZipArchive.Error.unsafePath(path)) { try ZipArchive.read(archive) }
    }

    @Test func normalizesPaths() throws {
        let archive = try ZipArchive.write([.file("./a//b\\c.typ", Data("x".utf8))])
        #expect(try ZipArchive.read(archive).map(\.path) == ["a/b/c.typ"])
    }

    @Test func detectsDamagedContents() throws {
        var archive = try ZipArchive.write([.file("a.txt", Data("abc".utf8))])
        // The stored data starts after the 30-byte header and the name.
        archive[archive.startIndex + 30 + 5] ^= 0xFF
        #expect(throws: ZipArchive.Error.checksumMismatch("a.txt")) { try ZipArchive.read(archive) }
    }

    @Test func rejectsWhatIsNotAnArchive() {
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(Data("not a zip".utf8)) }
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(Data()) }
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(ZipFixtures.infoZip.prefix(200)) }
    }

    @Test func enforcesLimits() throws {
        let many = try ZipArchive.write((0..<5).map { .file("\($0).typ", Data("x".utf8)) })
        let fewEntries = ZipArchive.Limits(maximumEntries: 4, maximumBytes: 1 << 20, maximumRatio: 200)
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(many, limits: fewEntries) }

        let big = try ZipArchive.write([.file("big.typ", Data(repeating: 0x20, count: 2 << 20))])
        let fewBytes = ZipArchive.Limits(maximumEntries: 10, maximumBytes: 1 << 20, maximumRatio: 100_000)
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(big, limits: fewBytes) }
        // Two MiB of spaces deflate to a few KiB: a ratio far above 200.
        #expect(throws: ZipArchive.Error.self) { try ZipArchive.read(big) }
        let generous = ZipArchive.Limits(maximumEntries: 10, maximumBytes: 1 << 30, maximumRatio: 100_000)
        #expect(try ZipArchive.read(big, limits: generous)[0].data.count == 2 << 20)
    }
}

@Suite("Project archive")
struct ProjectArchiveTests {
    @Test func archivesAFolderWithoutHiddenItems() throws {
        let folder = try makeFolder([
            "main.typ": "= Hallo",
            "chapters/intro.typ": "== Intro",
            "images/": "",
            ".git/config": "[core]",
            ".DS_Store": "x",
            "chapters/.hidden.typ": "x",
        ])
        let entries = try ProjectArchive.entries(of: folder)
        #expect(entries.map(\.path) == ["chapters/intro.typ", "images", "main.typ"])
        #expect(entries.map(\.isDirectory) == [false, true, false])
    }

    @Test func archivesOnlyWhatIsIncluded() throws {
        let folder = try makeFolder(["main.typ": "x", "build/out.pdf": "x"])
        let entries = try ProjectArchive.entries(of: folder) { path, _ in path != "build" }
        #expect(entries.map(\.path) == ["main.typ"])
    }

    @Test func skipsSymbolicLinks() throws {
        let folder = try makeFolder(["main.typ": "x"])
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("link.typ"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(try ProjectArchive.entries(of: folder).map(\.path) == ["main.typ"])
    }

    @Test func unpacksWhatItArchived() throws {
        let folder = try makeFolder(["main.typ": "= Hallo", "chapters/intro.typ": "== Intro", "images/": ""])
        let destination = scratch()
        let contents = try ProjectArchive.unpack(ProjectArchive.archive(folder: folder), to: destination)
        #expect(contents.rootFolderName == nil)
        #expect(contents.filePaths == ["chapters/intro.typ", "main.typ"])
        let intro = try String(contentsOf: destination.appendingPathComponent("chapters/intro.typ"), encoding: .utf8)
        #expect(intro == "== Intro")
        var isDirectory: ObjCBool = false
        #expect(
            FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("images").path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test func dropsTheTopFolderAndFinderMetadata() throws {
        let contents = try ProjectArchive.contents(of: ZipFixtures.infoZip)
        #expect(contents.rootFolderName == "Thesis")
        #expect(contents.filePaths == ["chapters/intro.typ", "main.typ"])
    }

    @Test func keepsTheTopFolderWhenItIsNotAlone() throws {
        let contents = try ProjectArchive.contents(of: ZipFixtures.pythonStream)
        #expect(contents.rootFolderName == nil)
        #expect(contents.filePaths == ["Kapitel/Übersicht.typ", "main.typ"])
    }

    @Test func refusesToOverwrite() throws {
        let existing = try makeFolder(["main.typ": "mine"])
        let archive = try ZipArchive.write([.file("main.typ", Data("theirs".utf8))])
        #expect(throws: (any Error).self) { try ProjectArchive.unpack(archive, to: existing) }
        #expect(try String(contentsOf: existing.appendingPathComponent("main.typ"), encoding: .utf8) == "mine")
    }

    @Test func rejectsConflictingEntriesWithoutWritingAnything() throws {
        let archive = try ZipArchive.write([
            .file("a.typ", Data("1".utf8)), .file("a.typ/b.typ", Data("2".utf8)),
        ])
        let destination = scratch()
        #expect(throws: ZipArchive.Error.self) { try ProjectArchive.unpack(archive, to: destination) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: destination.deletingLastPathComponent().path
        ).filter { $0.hasPrefix(".\(destination.lastPathComponent)") }
        #expect(leftovers.isEmpty)
    }
}

@Suite("Project archive on disk")
struct ProjectArchiveOnDiskTests {
    private func save(_ archive: Data) throws -> URL {
        let url = scratch().appendingPathExtension("zip")
        try archive.write(to: url)
        return url
    }

    @Test func unpacksLikeTheInMemoryPath() throws {
        for fixture in [ZipFixtures.infoZip, ZipFixtures.pythonStream] {
            let destination = scratch()
            let unpacked = try ProjectArchive.unpack(archiveAt: save(fixture), to: destination)
            let contents = try ProjectArchive.contents(of: fixture)
            #expect(unpacked.filePaths == contents.filePaths)
            #expect(unpacked.rootFolderName == contents.rootFolderName)
            for entry in contents.entries where !entry.isDirectory {
                #expect(try Data(contentsOf: destination.appendingPathComponent(entry.path)) == entry.data)
            }
        }
    }

    @Test func streamsLargeEntries() throws {
        // Hashed bytes, so the entry stays within the ratio limit.
        let big = Data((0..<(8 << 20)).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })
        let archive = try ZipArchive.write([.file("Projekt/big.txt", big), .file("Projekt/main.typ", Data("x".utf8))])
        let destination = scratch()
        let unpacked = try ProjectArchive.unpack(archiveAt: save(archive), to: destination)
        #expect(unpacked.rootFolderName == "Projekt")
        #expect(unpacked.byteCount == UInt64(big.count + 1))
        #expect(try Data(contentsOf: destination.appendingPathComponent("big.txt")) == big)
    }

    @Test func leavesNothingBehindWhenAnEntryIsDamaged() throws {
        var archive = try ZipArchive.write([.file("a.txt", Data("first".utf8)), .file("b.txt", Data("second".utf8))])
        // Damage the second entry's stored bytes: the first is already written by then.
        let second = 30 + 5 + 5 + 30 + 5
        archive[archive.startIndex + second] ^= 0xFF
        let destination = scratch()
        #expect(throws: ZipArchive.Error.checksumMismatch("b.txt")) {
            try ProjectArchive.unpack(archiveAt: save(archive), to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: destination.deletingLastPathComponent().path
        ).filter { $0.hasPrefix(".\(destination.lastPathComponent)") }
        #expect(leftovers.isEmpty)
    }

    @Test func refusesUnsafeArchivesBeforeWriting() throws {
        let destination = scratch()
        let archive = try ZipArchive.write([.file("ok.txt", Data()), .file("../evil.txt", Data())])
        #expect(throws: ZipArchive.Error.unsafePath("../evil.txt")) {
            try ProjectArchive.unpack(archiveAt: save(archive), to: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func refusesToOverwrite() throws {
        let existing = try makeFolder(["main.typ": "mine"])
        let archive = try ZipArchive.write([.file("main.typ", Data("theirs".utf8))])
        #expect(throws: (any Error).self) { try ProjectArchive.unpack(archiveAt: save(archive), to: existing) }
        #expect(try String(contentsOf: existing.appendingPathComponent("main.typ"), encoding: .utf8) == "mine")
    }
}

@Suite("Project archive written to disk")
struct ProjectArchiveToDiskTests {
    private func leftovers(beside destination: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(".\(destination.lastPathComponent)") }
    }

    @Test func writesTheSameBytesAsTheInMemoryPath() throws {
        let folder = try makeFolder(["main.typ": "= Titel", "kapitel/eins.typ": "Text", "bilder/": "", ".git/x": "y"])
        let destination = scratch().appendingPathExtension("zip")
        let size = try ProjectArchive.archive(folder: folder, to: destination)
        let written = try Data(contentsOf: destination)
        #expect(written == (try ProjectArchive.archive(folder: folder)))
        #expect(size == UInt64(written.count))
        #expect(try leftovers(beside: destination).isEmpty)
    }

    @Test func streamsFilesAboveTheThreshold() throws {
        let folder = try makeFolder(["main.typ": "= Titel"])
        // Hashed bytes, so the entry stays within the ratio limit when read back.
        let count = ProjectArchive.streamingThreshold + 1_000_000
        let big = Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 2_654_435_761) >> 13) })
        try big.write(to: folder.appendingPathComponent("video.bin"))
        let destination = scratch().appendingPathExtension("zip")
        try ProjectArchive.archive(folder: folder, to: destination)

        let reader = try ZIPReader(ZIPFileSource(url: destination), profile: ProjectArchive.largeArchiveProfile)
        let video = try #require(reader.entries.first { $0.path == "video.bin" })
        #expect(video.method == .deflate)
        #expect(video.size == UInt64(count))
        let unpacked = scratch()
        try ProjectArchive.unpack(archiveAt: destination, to: unpacked)
        #expect(try Data(contentsOf: unpacked.appendingPathComponent("video.bin")) == big)
    }

    @Test func refusesToOverwriteAndLeavesNothingBehind() throws {
        let folder = try makeFolder(["main.typ": "= Titel"])
        let destination = scratch().appendingPathExtension("zip")
        try Data("mine".utf8).write(to: destination)
        #expect(throws: (any Error).self) { try ProjectArchive.archive(folder: folder, to: destination) }
        #expect(try Data(contentsOf: destination) == Data("mine".utf8))
        #expect(try leftovers(beside: destination).isEmpty)
    }

    @Test func leavesNothingBehindWhenCancelled() async throws {
        let folder = try makeFolder(["main.typ": "= Titel", "kapitel/eins.typ": "Text"])
        let destination = scratch().appendingPathExtension("zip")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try ProjectArchive.archive(folder: folder, to: destination)
        }
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try leftovers(beside: destination).isEmpty)
    }
}
