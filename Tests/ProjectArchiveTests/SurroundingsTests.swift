import Foundation
import Testing

@testable import ProjectArchive

/// A folder with a project, an archive to unpack and files beside the destination.
private struct Surroundings {
    let root: URL
    var archive: URL { root.appendingPathComponent("archive.zip") }
    var destination: URL { root.appendingPathComponent("projects/new") }

    init(_ data: Data) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("surroundings-\(UUID().uuidString)")
        for folder in ["projects", "outside"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("original".utf8).write(to: root.appendingPathComponent("outside/original.txt"))
        try Data("neighbour".utf8).write(to: root.appendingPathComponent("projects/neighbour.txt"))
        try data.write(to: archive)
    }

    /// Every item with its contents, or the target of a link.
    func snapshot() throws -> [String: Data] {
        var items: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let full = root.appendingPathComponent(path).path
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full) {
                items[path] = Data("-> \(target)".utf8)
            } else {
                items[path] = FileManager.default.contents(atPath: full) ?? Data("folder".utf8)
            }
        }
        return items
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("What a refused archive leaves alone")
struct SurroundingsTests {
    /// Unpacks `data` in memory and streamed; both must fail and change nothing.
    private func expectRefusal(
        _ data: Data, _ error: ZipArchive.Error? = nil, limits: ZipArchive.Limits = .default,
        prepare: (Surroundings) throws -> Void = { _ in }, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let place = try Surroundings(data)
        defer { place.remove() }
        try prepare(place)
        let before = try place.snapshot()
        var profile = ProjectArchive.largeArchiveProfile
        if limits != .default { profile = ZipArchive.profile(limits: limits) }

        let inMemory = Result { try ProjectArchive.unpack(data, to: place.destination, limits: limits) }
        let streamed = Result {
            try ProjectArchive.unpack(archiveAt: place.archive, to: place.destination, profile: profile)
        }
        for failure in [inMemory.failure, streamed.failure] {
            #expect(failure != nil, sourceLocation: sourceLocation)
            if let error { #expect(failure as? ZipArchive.Error == error, sourceLocation: sourceLocation) }
        }
        #expect(try place.snapshot() == before, sourceLocation: sourceLocation)
    }

    @Test(arguments: ["../outside/original.txt", "a/../../outside/original.txt", "/tmp/evil.txt", "..\\evil.txt"])
    func pathsThatLeaveTheProject(path: String) throws {
        let archive = try ZipArchive.write([.file("ok.txt", Data("1".utf8)), .file(path, Data("changed".utf8))])
        try expectRefusal(archive, .unsafePath(path))
    }

    @Test func namesThatCollide() throws {
        for (first, second) in [("Main.typ", "main.typ"), ("a.typ", "a.typ"), ("a", "a/b")] {
            let archive = try ZipArchive.write([.file(first, Data("1".utf8)), .file(second, Data("2".utf8))])
            try expectRefusal(archive, .unsafePath(second))
        }
    }

    @Test func aDamagedLastEntry() throws {
        var archive = try ZipArchive.write([.file("a.txt", Data("first".utf8)), .file("b.txt", Data("second".utf8))])
        // Two local headers of 30 bytes, two names of five and the first contents of five.
        archive[archive.startIndex + 75] ^= 0xFF
        try expectRefusal(archive, .checksumMismatch("b.txt"))
    }

    @Test func archivesOverTheLimits() throws {
        let archive = try ZipArchive.write([.file("a.txt", Data(count: 600)), .file("b.txt", Data(count: 600))])
        try expectRefusal(archive, limits: .init(maximumEntries: 1, maximumBytes: 1 << 20, maximumRatio: 200))
        try expectRefusal(archive, limits: .init(maximumEntries: 10, maximumBytes: 1_000, maximumRatio: 200))
        // Four MiB of zeros in a few KiB: over the ratio of the default limits and of the profile for large archives.
        try expectRefusal(ZipArchive.write([.file("bomb.bin", Data(count: 4 << 20))]))
    }

    @Test(arguments: ["../outside", "../nowhere"])
    func destinationsThatAreLinks(target: String) throws {
        try expectRefusal(ZipArchive.write([.file("original.txt", Data("changed".utf8))])) { place in
            try FileManager.default.createSymbolicLink(
                atPath: place.destination.path, withDestinationPath: target)
        }
    }

    @Test func linksInArchivesAreSkipped() throws {
        let place = try Surroundings(ZipFixtures.symbolicLink)
        defer { place.remove() }
        let before = try place.snapshot()
        let unpacked = try ProjectArchive.unpack(archiveAt: place.archive, to: place.destination)
        #expect(unpacked.filePaths == ["a.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.destination.path) == ["a.txt"])
        #expect(try ProjectArchive.contents(of: ZipFixtures.symbolicLink).filePaths == ["a.txt"])
        try FileManager.default.removeItem(at: place.destination)
        #expect(try place.snapshot() == before)
    }

    @Test func legacyNamesAreCodePage437() throws {
        let place = try Surroundings(ZipFixtures.codePage437)
        defer { place.remove() }
        #expect(try ProjectArchive.contents(of: ZipFixtures.codePage437).filePaths == ["Küche.txt"])
        let unpacked = try ProjectArchive.unpack(archiveAt: place.archive, to: place.destination)
        #expect(unpacked.filePaths == ["Küche.txt"])
        #expect(FileManager.default.contents(atPath: place.destination.path + "/Küche.txt") == Data("x".utf8))
    }

    @Test func aProjectComesBackUnchanged() throws {
        let place = try Surroundings(Data())
        defer { place.remove() }
        let folder = place.root.appendingPathComponent("projects/thesis")
        let contents: [ZipArchive.Entry] = [
            .file("main.typ", Data(String(repeating: "= Titel\n", count: 200).utf8)), .file("leer.typ", Data()),
            .file("Kapitel/a/b/tief.typ", Data("tief".utf8)), .directory("leerer Ordner"),
            .directory("Kapitel/leer/innen"),
        ]
        try ProjectArchive.write(.init(entries: contents, rootFolderName: nil), to: folder)
        let expected = try ProjectArchive.entries(of: folder)
        #expect(Set(expected.map(\.path)) == Set(contents.map(\.path)))
        let saved = place.root.appendingPathComponent("saved.zip")
        try ProjectArchive.archive(folder: folder, to: saved)
        try ProjectArchive.unpack(archiveAt: saved, to: place.destination)
        let reopened = try ProjectArchive.entries(of: place.destination)
        #expect(reopened.map(\.path) == expected.map(\.path))
        #expect(reopened.map(\.isDirectory) == expected.map(\.isDirectory))
        #expect(reopened.map(\.data) == expected.map(\.data))
    }
}

extension Result {
    fileprivate init(_ body: () throws -> Success) where Failure == any Error { self.init(catching: body) }

    fileprivate var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
