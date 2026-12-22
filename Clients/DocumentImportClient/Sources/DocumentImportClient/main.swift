import DocumentImport
import Foundation

let document = LaTeXReader.read("\\documentclass{article}\\begin{document}\\section{Eins}Text\\end{document}")
precondition(document.blocks.count == 2)
do {
    _ = try DocxReader.read(Data("no archive".utf8))
    preconditionFailure("read something that is no Word document")
} catch is DocxReader.Error {}
print("DocumentImportClient: \(document.blocks.count) blocks")
