import Foundation
import ProjectArchive

let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }

// ZipArchive comes with `import ProjectArchive`; the host doesn't name Swift-ZIP.
let archive = try ZipArchive.write([
    .file("Thesis/main.typ", Data("= Hallo".utf8)), .directory("Thesis/bilder"),
])
let project = scratch.appendingPathComponent("Thesis")
let contents = try ProjectArchive.unpack(archive, to: project)
precondition(contents.rootFolderName == "Thesis" && contents.filePaths == ["main.typ"])

let saved = scratch.appendingPathComponent("Thesis.zip")
try ProjectArchive.archive(folder: project, to: saved)
let copy = try ProjectArchive.unpack(archiveAt: saved, to: scratch.appendingPathComponent("Copy"))
precondition(copy.filePaths == ["main.typ"])
print("ProjectArchiveClient: \(copy.filePaths.count) file, \(copy.byteCount) bytes")
