import Foundation
import ProjectFiles

let root = FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

let files = ProjectFileOperations(root: root)
let created = try files.createFile(named: "intro.typ", in: root)
_ = try files.rename(created, to: "Einleitung.typ")
let items = try ProjectFolder.items(in: root)
precondition(items.count == 1)
print("ProjectFilesClient: \(items.count) item")
