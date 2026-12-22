import DocumentExport

let pages = try ExportPageSelection.ranges("1-3, 5").resolve(pageCount: 6)
let names = ExportFileNames.pages(base: "report", numbers: [1, 2], pageCount: 12, pathExtension: "png")
precondition(names.count == 2)
print("DocumentExportClient: \(pages.count) pages, \(names[0])")
