# First version

Swift-DocumentKit has no tag yet. The proposed first version is **`0.1.0`**. Creating it is a separate step for
the owner; nothing here publishes it.

## Swift-ZIP

`Package.swift` asks for Swift-ZIP `.upToNextMinor(from: "0.1.0")`. The tag `0.1.0` is
`e0f94f5815800fbe7d2c08f11c396833b0218117`; its `Package.swift` and `Sources` equal the candidate `42114b7`
this package was tested against before. Before `1.0.0` a minor version of Swift-ZIP may change its API, so the
range ends at the next minor version.

Swift-ZIP's zlib bridge no longer has the target name `CZlib`, so `ProjectArchive` and `DocumentImport` work in
one package graph with packages that declare one, such as Swift-Stickers `66deac65`.

## Tagging

1. Merge the pull request that moved the requirement to `0.1.0`, and wait for green CI on `main`.
2. Tag that merge commit `0.1.0`. An earlier commit pins Swift-ZIP to a revision, and SwiftPM refuses a versioned
   package that depends on a revision.
3. Resolve and build a new package that asks for Swift-DocumentKit `.upToNextMinor(from: "0.1.0")`.

## Checks

| Check | Command |
|---|---|
| Tests | `swift test` |
| One external client per product, with its package graph | `Scripts/check-clients.sh`, `Clients/*Client` |
| `ProjectArchive` and `StickerCatalog` in one program | the same script, `Clients/StickerCatalogClient` |
| Comparison with Swift-DocStudio 0.8.0 | the same script, `Scripts/compare-docstudio.py` |
| PDF output, rasterizing, Quartz filters, Trash | `swift test` on macOS |

To try a Swift-ZIP that has no tag yet, run `Scripts/check-clients.sh <Swift-ZIP folder>`. It runs the tests and
all of the above with that checkout in a disposable copy, without a change to the manifest.

The comparison builds `Clients/ArchiveProbe` twice, once against each package, since both have a module
`ProjectArchive`. It checks that:

- both write the same bytes for one project, and each opens the archives of the other, also streamed: names,
  contents, dates, empty files and empty folders;
- archives of other tools give the same project, and an unpacked project saves to the same bytes again;
- refused archives (paths, CRC-32, sizes, limits, encryption, collisions, contradicting headers) and taken
  destinations, also links, leave the archive, the neighbours and folders outside unchanged;
- symbolic links in archives are never created or followed;
- a file of 512 MiB is packed and unpacked with less than 128 MiB of memory.

## Going back

Nothing on disk changes, so going back is a change of dependencies only: restore the previous `Package.swift` and
`Package.resolved`, see [Migration.md](Migration.md). Two limits: Swift-DocStudio 0.8.0 can't read ZIP64
archives, which `archive(folder:to:)` writes from 4 GiB or 65 535 entries, and it shows names in code page 437
as Latin-1. A published tag is never moved; a fix gets a new patch version.
