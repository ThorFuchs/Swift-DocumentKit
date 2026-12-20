# Moving from Swift-DocStudio

`ProjectFiles`, `ProjectArchive`, `DocumentImport` and `DocumentExport` were copied
from Swift-DocStudio at `c7ea5cc56b57b75aabba8344de53b9cb233de7e4` (Apache-2.0) with
their tests and fixtures. Swift-DocStudio keeps its copies until every consumer has
moved; nothing there is removed by this package.

## For an app or package

1. Add Swift-DocumentKit and take these four products from it instead of from
   Swift-DocStudio. The module names don't change, so `import` lines stay.
2. Link each of these modules from one package only. A graph that gets
   `ProjectArchive` from both Swift-DocStudio and Swift-DocumentKit has two modules
   of the same name and doesn't build. Check `Package.swift`, the Xcode project's
   package references and `Package.resolved` together.
3. Run the app's import, archive and export paths, open a project offline, and keep
   the previous `Package.resolved` to go back.

**Going back:** take the four products from Swift-DocStudio again and restore the
previous `Package.resolved`. Archives and project folders are unchanged by the move.

## What changes

`ProjectArchive.swift` lost its `ZipArchive` and `CZlib`: `ZipArchive` is now
Swift-ZIP's facade, re-exported by `ProjectArchive` with the same public API
(`Entry`, `Limits`, `Error`, `read`, `write`) plus a public `normalize(_:)`. Reading
is stricter:

- Entries that collide, also by letter case or Unicode form, throw `unsafePath`.
- Names with control characters, overlapping entries, local headers that contradict
  the central directory, wrong data descriptors and data after the end of a Deflate
  stream are refused.
- Legacy names without the UTF-8 flag decode as code page 437, not Latin-1.

New: `ProjectArchive.unpack(archiveAt:to:profile:)` unpacks from disk without
loading the archive, with ZIP64 in its default `largeArchiveProfile`, and returns an
`UnpackedArchive` (file paths, root folder, bytes written).
`ProjectArchive.archive(folder:to:include:)` writes an archive straight to a new file.

The test `dosDatesRoundTrip` moved to Swift-ZIP, where DOS dates now live
(`ZIPDOSDateTime`).
