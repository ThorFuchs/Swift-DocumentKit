# First version

Swift-DocumentKit has no tag yet. It can get one once it depends on a released Swift-ZIP.

## Open: the Swift-ZIP requirement

`Package.swift` still pins Swift-ZIP to the revision `453ea39`. That revision, and every later one up to
`2a82ad0`, has a target named `CZlib`, so `ProjectArchive` and `DocumentImport` can't be used in one package graph
with `StickerCatalog` at Swift-Stickers `66deac65`:

```text
error: multiple packages ('swift-stickers', 'swift-zip') declare targets with a conflicting name: 'CZlib'
```

[Swift-ZIP #6](https://github.com/ThorFuchs/Swift-ZIP/pull/6) renames the target. Its commit
`42114b78ffdb5ac052150d1902b91d7f836b773e` is the candidate this package is tested against, proposed as Swift-ZIP
`0.1.0`. No Swift-ZIP tag exists yet, so the requirement stays as it is.

## Order

1. **Swift-ZIP tag.** Check that it holds the tested sources. In a Swift-ZIP checkout this prints nothing:

   ```sh
   git diff --stat 42114b78ffdb5ac052150d1902b91d7f836b773e <tag> -- Package.swift Sources
   ```

2. **Requirement here.** Replace the revision, then resolve and commit `Package.resolved`:

   ```swift
   .package(url: "https://github.com/ThorFuchs/Swift-ZIP.git", .upToNextMinor(from: "0.1.0"))
   ```

   ```sh
   rm Package.resolved && swift package resolve
   ```

   Before `1.0.0` a minor version of Swift-ZIP may change its API, so the range ends at the next minor version.
3. **Acceptance again.** In CI remove `SWIFT_ZIP_CANDIDATE` and run `Scripts/check-clients.sh` without a folder. It
   then uses the released version, also beside `StickerCatalog`. Resolve and build a new package that names
   Swift-DocumentKit by the merged commit.
4. **Swift-DocumentKit tag**, on the merged commit with green CI.

A package that depends on Swift-DocumentKit by version can't be resolved before step 4: SwiftPM refuses a
versioned package that itself depends on a revision.

## Checks

| Check | Command |
|---|---|
| Tests with the pinned Swift-ZIP | `swift test` |
| Tests with a Swift-ZIP checkout, in a disposable copy | `Scripts/check-clients.sh <folder>` |
| One external client per product, with its package graph | the same script, `Clients/*Client` |
| `ProjectArchive` and `StickerCatalog` in one program | the same script, `Clients/StickerCatalogClient` |
| Comparison with Swift-DocStudio 0.8.0 | the same script, `Scripts/compare-docstudio.py` |
| PDF output, rasterizing, Quartz filters, Trash | `swift test` on macOS |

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
