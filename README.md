# Swift-DocumentKit

File operations shared by the document apps ViewMarkdown, TypstDocs and CodeDocs:
project folders, project archives, document import and PDF export. Each product
stands alone, so an app links only what it uses. ZIP containers come from
[Swift-ZIP](https://github.com/ThorFuchs/Swift-ZIP); everything else has no
dependencies.

The four modules moved here from Swift-DocStudio unchanged in API: `import
ProjectArchive` still provides `ZipArchive`. See [Docs/Migration.md](Docs/Migration.md).

| Product | What it does |
| --- | --- |
| `ProjectFiles` | Project folders: listing for a sidebar, external changes, file management (new, rename, move, import, Trash) and find and replace across files |
| `ProjectArchive` | ZIP archives: a project folder as ZIP, and a ZIP (such as a typst.app download) as a new project folder, also streamed from disk for large archives |
| `DocumentImport` | Reads Word (DOCX) and LaTeX documents into a neutral document model that each app writes in its own format |
| `DocumentExport` | Format-agnostic PDF post-processing: page selection, optimization, PNG/JPEG pages, Quartz filters |

## ProjectFiles

The folder model of a project window, taken from CodeDocs, and the file
operations behind its sidebar. No UI, so it builds and tests on Linux.

```swift
import ProjectFiles

let items = try ProjectFolder.items(in: root)            // folders first, no .git or .DS_Store
let files = ProjectFileOperations(root: root)
let chapter = try files.createFile(named: "intro.typ", in: root)
let renamed = try files.rename(chapter, to: "Intro.typ")  // a case-only rename works too
try files.importItems(droppedURLs, into: root)           // "figure.png" → "figure 2.png" if taken
try files.moveToTrash(renamed)                           // throws where there is no Trash: offer delete(_:)

// Follow an open file or a setting when its folder is renamed.
let main = ProjectPath.moved("ch/main.typ", from: "ch", to: "chapters")  // "chapters/main.typ"
```

Every operation stays inside the project folder and never replaces an item:
a taken name throws `ProjectFileError.alreadyExists`, imports pick a free name
as the Finder does for copies. `FileSnapshot` and `ExternalChange` tell a
window when another app, or `git checkout`, changed an open file.

### Find and replace in a project

```swift
let query = ProjectSearchQuery("old", isCaseSensitive: false, matchesWholeWords: true)
// Open files are searched as their editors show them, saved or not.
let results = try ProjectSearch.search(query, in: root, open: [openPath: editorText])
for file in results.files {
    for match in file.matches { print(file.path, match.line, match.preview) }
}

// Open file: one edit for the text view, so it's a single undo step.
let edit = try query.matcher().edit(in: editorText, with: "new")

// Other files: written to disk, and undone with `inverse`.
let changes = try ProjectTextChanges.replacing(query, with: "new", inFiles: otherPaths, of: root)
try changes.write(in: root)
try changes.inverse.write(in: root)   // skips files that changed since
```

With `isRegularExpression`, the replacement can use `$1` for groups. Files
that aren't UTF-8 text or are larger than 4 MB are left out; a search stops
after 5,000 matches (`isTruncated`).


## ProjectArchive

Packs a project folder into a ZIP archive and unpacks one into a new project
folder. Hidden items such as `.git` and `.DS_Store` stay out of archives;
unpacking drops `__MACOSX` and the one folder every entry is in, as in
`Thesis/main.typ`.

```swift
import ProjectArchive

let zip = try ProjectArchive.archive(folder: projectURL)
let contents = try ProjectArchive.unpack(downloaded, to: parent.appendingPathComponent("Thesis"))
contents.rootFolderName  // "Thesis" if the archive had one top folder
contents.filePaths       // ["chapters/intro.typ", "main.typ"]

// Large archives, ZIP64 included, straight from and to disk:
let unpacked = try ProjectArchive.unpack(archiveAt: zipURL, to: parent.appendingPathComponent("Export"))
try ProjectArchive.archive(folder: projectURL, to: parent.appendingPathComponent("Export.zip"))
```

`ZipArchive` (from Swift-ZIP) reads and writes archives in memory, stored or
with Deflate. Reading checks the whole archive first: paths that leave it,
colliding names, overlapping entries, contradicting headers, damaged data and
zip bombs are rejected (`ZipArchive.Limits`); symbolic links are skipped.
`unpack(archiveAt:to:profile:)` does the same checks and then streams each entry
to its file in pieces of at most 64 KiB, so an archive never has to fit in
memory; its default profile reads ZIP64. Unpacking builds the folder next to its
destination and moves it into place, so it appears complete or not at all, also
when an entry turns out damaged or the task is cancelled.
`archive(folder:to:include:)` writes an archive to a new file without holding it
in memory: files up to `streamingThreshold` (16 MiB) give the same bytes as
`archive(folder:)`, larger ones are streamed with Deflate, and ZIP64 is added
only where needed. The file is written next to its destination and linked into
place at the end, never over an existing file. Encrypted and
multi-part archives aren't supported.

## DocumentImport

Reads a Word document (`.docx`) into `ImportedDocument`, a neutral model of
blocks (title, headings, paragraphs, quotes, code, lists, tables, equations,
page breaks) and inline content (styled text, links, images, footnotes,
equations). Each app turns the model into its own format, such as Typst or
Markdown. The reader is written in Swift on top of `ProjectArchive`; nothing
runs outside the app.

```swift
import DocumentImport

let document = try DocxReader.read(contentsOf: url)
document.title   // from the Title paragraph or the document properties
document.blocks  // [.title(...), .heading(level: 1, ...), .paragraph(...), ...]
document.media   // images by relationship ID, with file names
document.notes   // what was left out or simplified, each with a disposition
document.comments // reviewers' comments with author, date and the text they refer to
document.fields  // content controls as form fields, with title, tag and value
```

Headings come from outline levels and heading styles (also localized and
derived ones), lists from Word numbering with their marker style (bullets,
numbers, letters, Roman numerals) and start number, tables keep merged
cells, and equations (OMML) become LaTeX. Comments are kept beside the text,
and `.comment(id:)` marks where each one belongs. A content control that
still shows its prompt becomes `.field(...)` instead of the prompt text.
Headers and footers, text boxes, embedded objects and deleted tracked
changes are left out and reported in `notes`, where `disposition` says
whether a feature was approximated, kept as metadata, left out or isn't
supported.

`LaTeXReader` reads LaTeX into the same model, without running TeX. It
covers what most articles, theses and notes use: sections and chapters, text
styles, lists, tables with `\multicolumn` and `\multirow`, figures,
footnotes, links, labels and references, quotes, verbatim code and
theorem-like environments. Formulas stay LaTeX for the app to convert, with
the definitions of the macros they use; text macros are expanded.

```swift
let document = try LaTeXReader.read(contentsOf: mainTeX)  // \input files are read next to it
```

References become links named after their labels (LaTeX's numbers aren't
known without running TeX), citations keep their keys, and unknown commands
keep their text; all of this is listed in `notes`.

## DocumentExport

The export helpers work on PDF bytes that the app already made, with Typst,
WebKit or anything else. They never touch a live view.

```swift
import DocumentExport

let pdf = try session.compile().pdf
let output = try PDFOutputWriter.make(
    pdf, expectedPageCount: pageCount, selection: .ranges("1-3, 5"), optimization: .screen)
let pages = try PDFPageRasterizer.render(pdf, options: PDFRasterOptions(dpi: 144, encoding: .png))
let names = ExportFileNames.pages(
    base: "report", numbers: pages.map(\.number), pageCount: pageCount, pathExtension: "png")
```

- `ExportPageSelection` reads ranges such as `1-3, 5` and never clamps a
  page that is not there.
- `PDFOutputWriter` keeps the exact bytes for a whole, unoptimized document.
  Every rewrite is checked for page count, geometry, rotation and text.
- `PDFPageRasterizer` plans the pixel budget from the real crop boxes before
  it draws (72, 144, 300 or 600 DPI; 600 for one page only).
- `QuartzPDFOutput` applies the system's installed Quartz filters (macOS).
- `ExportFileNames` names one file per page so they sort in page order.

Page selection and file names work everywhere, including Linux. PDF writing
needs PDFKit, rasterizing Core Graphics and ImageIO.

## Requirements

Swift 6.2 or later; macOS 15, iOS 18 or visionOS 2. Linux for the parts above.
`ProjectArchive` links the system zlib through Swift-ZIP (`zlib1g-dev` on Linux).

## Checks

```sh
swift test
Scripts/check-clients.sh <Swift-ZIP folder>   # external clients, and ProjectArchive against Swift-DocStudio 0.8.0
swift format lint --strict --recursive Sources Tests Clients Package.swift
```

[Docs/Release.md](Docs/Release.md) lists what is missing for the first version.

## License

Apache 2.0.
