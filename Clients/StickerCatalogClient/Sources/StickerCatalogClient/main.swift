import Foundation
import ProjectArchive
import StickerCatalog

let catalog = try StickerCatalogModel.bundled()
let ids = Data(catalog.motifs.map { "\($0.id)" }.joined(separator: "\n").utf8)
let read = try ZipArchive.read(ZipArchive.write([.file("sticker/motifs.txt", ids)]))
precondition(read.map(\.data) == [ids])
print("StickerCatalogClient: \(catalog.motifs.count) motifs through one archive")
