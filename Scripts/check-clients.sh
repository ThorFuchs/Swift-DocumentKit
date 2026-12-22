#!/bin/sh
# Builds and runs an external client for every product, then compares
# ProjectArchive with Swift-DocStudio 0.8.0 in separate builds.
#
#   Scripts/check-clients.sh                    with the Swift-ZIP this package asks for
#   Scripts/check-clients.sh <Swift-ZIP folder> also swift test, all with that checkout instead
#
# Everything runs in a disposable copy: the manifest, Package.resolved and
# the checkout stay as they are. Set SKIP_STICKERS=1 to leave out the client
# with StickerCatalog, which needs a Swift-ZIP without a target named CZlib.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
zip=${1:+$(cd "$1" && pwd)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
copy="$work/Swift-DocumentKit"
mkdir "$copy"
(cd "$root" && tar cf - --exclude .build --exclude .git .) | (cd "$copy" && tar xf -)

# Makes the package in the current folder use the candidate.
use_candidate() {
    [ -n "$zip" ] || return 0
    swift package edit Swift-ZIP --path "$zip"
}

# Fails when the graph holds the old package, two ZIP providers, or for the
# given client anything it must not know.
check_graph() {
    graph=$(swift package show-dependencies --format flatlist 2>/dev/null | tr '[:upper:]' '[:lower:]' | sort)
    echo "$1: $(echo "$graph" | tr '\n' ' ')"
    expected="swift-documentkit swift-zip"
    [ "$1" != StickerCatalogClient ] || expected="swift-documentkit swift-stickers swift-zip"
    if [ "$(echo "$graph" | tr '\n' ' ')" != "$expected " ]; then
        echo "error: $1 expected $expected" >&2
        exit 1
    fi
}

if [ -n "$zip" ]; then
    echo "Swift-ZIP: $zip $(git -C "$zip" rev-parse HEAD 2>/dev/null || true)"
    (cd "$copy" && use_candidate && swift test)
fi

clients="ProjectFilesClient ProjectArchiveClient DocumentImportClient DocumentExportClient"
[ "${SKIP_STICKERS:-}" = 1 ] || clients="$clients StickerCatalogClient"
for client in $clients; do
    (cd "$copy/Clients/$client" && use_candidate && check_graph "$client" && swift run "$client")
done

cp -R "$copy/Clients/ArchiveProbe" "$work/OldProbe"
(cd "$copy/Clients/ArchiveProbe" && use_candidate && swift build -c release)
(cd "$work/OldProbe" && DOCSTUDIO=1 swift build -c release)
new=$(cd "$copy/Clients/ArchiveProbe" && swift build -c release --show-bin-path)
old=$(cd "$work/OldProbe" && DOCSTUDIO=1 swift build -c release --show-bin-path)
python3 "$root/Scripts/compare-docstudio.py" "$old/ArchiveProbe" "$new/ArchiveProbe"
