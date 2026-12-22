import Foundation
import ProjectArchive

// ArchiveProbe pack|unpack|pack-stream|unpack-stream <from> <to>
// Prints `ok <top folder or ->` or `refused <error case>`.
let arguments = CommandLine.arguments
guard arguments.count == 4 else { fatalError("usage: ArchiveProbe <command> <from> <to>") }
let from = URL(fileURLWithPath: arguments[2])
let to = URL(fileURLWithPath: arguments[3])

do {
    switch arguments[1] {
    case "pack":
        try ProjectArchive.archive(folder: from).write(to: to)
        print("ok -")
    case "unpack":
        let contents = try ProjectArchive.unpack(Data(contentsOf: from), to: to)
        print("ok \(contents.rootFolderName ?? "-")")
    #if STREAMING
    case "pack-stream":
        try ProjectArchive.archive(folder: from, to: to)
        print("ok -")
    case "unpack-stream":
        let unpacked = try ProjectArchive.unpack(archiveAt: from, to: to)
        print("ok \(unpacked.rootFolderName ?? "-")")
    #endif
    default:
        fatalError("unknown command \(arguments[1])")
    }
} catch let error as ZipArchive.Error {
    switch error {
    case .corrupt: print("refused corrupt")
    case .unsupported: print("refused unsupported")
    case .unsafePath: print("refused unsafePath")
    case .tooLarge: print("refused tooLarge")
    case .checksumMismatch: print("refused checksumMismatch")
    }
} catch {
    print("refused file")
}
