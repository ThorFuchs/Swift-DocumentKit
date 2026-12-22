#!/usr/bin/env python3
"""Compares ProjectArchive with the one of Swift-DocStudio 0.8.0.

    compare-docstudio.py <ArchiveProbe of DocStudio> <ArchiveProbe of DocumentKit>

Both programs pack and unpack the same projects and archives. Results must be
equal except for the differences Docs/Migration.md lists, and no refused
archive may change anything around its destination.
"""
import hashlib
import io
import os
import random
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import unicodedata
import zipfile
import zlib
from pathlib import Path

OLD, NEW = (os.path.abspath(path) for path in sys.argv[1:3])
READERS = {"old": (OLD, "unpack"), "new": (NEW, "unpack"), "new-stream": (NEW, "unpack-stream")}
WRITERS = {"old": (OLD, "pack"), "new": (NEW, "pack"), "new-stream": (NEW, "pack-stream")}
failures = []
count = 0


def check(condition, message):
    global count
    count += 1
    if not condition:
        failures.append(message)
        print("FAILED", message)


def run(tool, source, target):
    program, command = tool
    result = subprocess.run([program, command, str(source), str(target)], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else f"crashed {result.returncode}"


def tree(root, dates=True):
    """Every item below `root`: kind, contents and, for files, the date."""
    items = {}
    for folder, folders, files in os.walk(root):
        for name in folders + files:
            path = Path(folder, name)
            info = path.lstat()
            key = unicodedata.normalize("NFC", str(path.relative_to(root)))
            if stat.S_ISLNK(info.st_mode):
                items[key] = ("link", os.readlink(path))
            elif stat.S_ISDIR(info.st_mode):
                items[key] = ("folder",)
            else:
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                items[key] = ("file", digest, int(info.st_mtime) if dates else 0)
    return items


def header(name, data, *, local_name=None, flags=0, method=0, crc=None, size=None, packed=None, made_by=20,
           external=0, descriptor=b"", offset=None):
    return dict(name=name, data=data, local_name=local_name or name, flags=flags, method=method,
                crc=zlib.crc32(data) if crc is None else crc, size=len(data) if size is None else size,
                packed=data if packed is None else packed, made_by=made_by, external=external,
                descriptor=descriptor, offset=offset)


def raw(*entries):
    """An archive written field by field, also with contradictions no ZIP tool writes."""
    body, central = b"", b""
    for e in entries:
        offset = len(body) if e["offset"] is None else e["offset"]
        fields = (e["flags"], e["method"], 0, 0x5A21, e["crc"], len(e["packed"]), e["size"])
        if e["offset"] is None:
            body += struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, *fields, len(e["local_name"]), 0)
            body += e["local_name"] + e["packed"] + e["descriptor"]
        central += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, e["made_by"], 20, *fields, len(e["name"]),
                               0, 0, 0, 0, e["external"], offset) + e["name"]
    return body + central + struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, len(entries), len(entries),
                                        len(central), len(body), 0)


def deflated(data):
    packer = zlib.compressobj(6, zlib.DEFLATED, -15)
    return packer.compress(data) + packer.flush()


class Pipe(io.RawIOBase):
    """Not seekable, so zipfile writes data descriptors."""

    def __init__(self):
        self.bytes = bytearray()

    def writable(self):
        return True

    def write(self, data):
        self.bytes += data
        return len(data)


def python_zip(entries, method=zipfile.ZIP_DEFLATED, stream=False, comment=b""):
    target = Pipe() if stream else io.BytesIO()
    with zipfile.ZipFile(target, "w", method) as archive:
        archive.comment = comment
        for name, data in entries:
            info = zipfile.ZipInfo(name, (2026, 3, 4, 5, 6, 8))
            info.compress_type = method
            archive.writestr(info, data)
    return bytes(target.bytes) if stream else target.getvalue()


def make_project(root):
    """A project with stored, compressed, nested and empty items."""
    noise = random.Random(4)
    files = {
        "main.typ": b"= Hallo\n" * 40,
        "leer.typ": b"",
        "Kapitel/\u00dcbersicht.typ": "Einleitung \u00e4\u00f6\u00fc\n".encode() * 200,
        "Kapitel/a/b/c/tief.typ": b"tief",
        "bilder/noise.bin": noise.randbytes(300_000),
        "bilder/\U0001F4D0 plan.svg": b"<svg/>" * 500,
        "daten/gross.bin": noise.randbytes(17 << 20),
        "mit leerzeichen & zeichen.txt": b"x",
        ".git/config": b"[core]",
        ".DS_Store": b"x",
    }
    for name, data in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        os.utime(path, (1_790_000_000, 1_790_000_000))
    for name in ["leerer ordner", "Kapitel/leer/innen"]:
        (root / name).mkdir(parents=True)
    os.symlink("/etc/hosts", root / "verweis.txt")
    os.symlink("bilder", root / "verweis-ordner")


def visible(items):
    return {k: v for k, v in items.items() if v[0] != "link" and not any(p.startswith(".") for p in k.split("/"))}


def compare_projects(work):
    project = work / "projekt"
    project.mkdir()
    make_project(project)
    before = tree(project)
    archives = {}
    for name, tool in WRITERS.items():
        archives[name] = work / f"{name}.zip"
        check(run(tool, project, archives[name]) == "ok -", f"{name} packs the project")
    check(archives["old"].read_bytes() == archives["new"].read_bytes(), "both versions write the same bytes")
    with zipfile.ZipFile(archives["new-stream"]) as archive:
        check(archive.testzip() is None, "Python reads the streamed archive")
        methods = {info.compress_type for info in archive.infolist() if info.file_size}
        check(methods == {0, 8}, "the archive has stored and compressed entries")
    for writer, archive in archives.items():
        for reader, tool in READERS.items():
            target = work / f"{writer}-{reader}"
            check(run(tool, archive, target) == "ok -", f"{reader} opens the archive of {writer}")
            check(tree(target) == visible(before), f"{writer} to {reader}: the project comes back unchanged")
            again = work / f"{writer}-{reader}.zip"
            check(run(WRITERS["new"], target, again) == "ok -", f"{writer} to {reader}: saves again")
            check(again.read_bytes() == archives["new"].read_bytes(), f"{writer} to {reader}: same bytes when saved again")
            shutil.rmtree(target)
            again.unlink()
    check(tree(project) == before, "packing leaves the project alone")


def foreign_archives():
    text = b"= Text\n" * 300
    entries = [("Thesis/main.typ", text), ("Thesis/leer.typ", b""), ("Thesis/Kapitel/\u00dcbersicht.typ", text),
               ("Thesis/bilder/", b""), ("Thesis/.DS_Store", b"x"), ("__MACOSX/Thesis/._main.typ", b"x")]
    unflagged = "\u00dcbersicht.typ".encode()
    return {
        "python deflated": python_zip(entries),
        "python stored": python_zip(entries, zipfile.ZIP_STORED),
        "python streamed": python_zip(entries, stream=True),
        "comment at the end": python_zip(entries, comment=b"exported"),
        "UTF-8 names without the flag": raw(header(unflagged, b"x"), header(b"a.txt", b"y")),
        "backslashes and ./": raw(header(b".\\Kapitel\\\\eins.typ", b"x"), header(b"a.txt", b"y")),
        "no entries": raw(),
    }


LINK = dict(made_by=3 << 8 | 20, external=0o120777 << 16)
# name: (archive, result of 0.8.0, result now)
UNSAFE = {
    "parent folder": (raw(header(b"ok.txt", b"1"), header(b"../evil.txt", b"x")), "unsafePath", "unsafePath"),
    "parent folder inside": (raw(header(b"a/../../evil.txt", b"x")), "unsafePath", "unsafePath"),
    "parent folder with backslash": (raw(header(b"..\\evil.txt", b"x")), "unsafePath", "unsafePath"),
    "absolute path": (raw(header(b"/tmp/evil.txt", b"x")), "unsafePath", "unsafePath"),
    "drive letter": (raw(header(b"C:\\evil.txt", b"x")), "unsafePath", "unsafePath"),
    "wrong CRC in the second entry": (
        raw(header(b"a.txt", b"first"), header(b"b.txt", b"second", crc=1)), "checksumMismatch", "checksumMismatch"),
    "wrong size": (raw(header(b"a.txt", b"abcdef", size=5)), "corrupt", "corrupt"),
    "encrypted": (raw(header(b"a.txt", b"x", flags=1)), "unsupported", "unsupported"),
    "other method": (raw(header(b"a.txt", b"x", method=12)), "unsupported", "unsupported"),
    "file and folder": (raw(header(b"a", b"x"), header(b"a/b", b"y")), "corrupt", "unsafePath"),
    "same file twice": (raw(header(b"a", b"x"), header(b"a", b"y")), "corrupt", "unsafePath"),
    "zip bomb": (raw(header(b"a.txt", bytes(4 << 20), method=8, packed=deflated(bytes(4 << 20)))), "tooLarge", "tooLarge"),
    "cut off": (python_zip([("a.txt", b"x" * 500)])[:-30], "corrupt", "corrupt"),
    "names that differ in Unicode form": (
        raw(header("\u00e9.txt".encode(), b"1"), header("e\u0301.txt".encode(), b"2")), "corrupt", "unsafePath"),
    # Stricter on purpose, see Docs/Migration.md. `None`: 0.8.0 unpacked these.
    "names that differ in case": (raw(header(b"Main.typ", b"1"), header(b"main.typ", b"2")), None, "unsafePath"),
    "control character": (raw(header(b"a\nb.txt", b"x")), None, "unsafePath"),
    "local header with another name": (raw(header(b"a.txt", b"x", local_name=b"b.txt")), None, "corrupt"),
    "wrong data descriptor": (
        raw(header(b"a.txt", b"x", flags=8, descriptor=struct.pack("<IIII", 0x08074B50, 1, 1, 1))), None, "corrupt"),
    "bytes after the Deflate stream": (
        raw(header(b"a.txt", b"text", method=8, packed=deflated(b"text") + b"more")), None, "corrupt"),
    "overlapping entries": (
        raw(header(b"a.txt", b"x"), header(b"a.txt", b"x", offset=0) | {"name": b"b.txt"}), None, "corrupt"),
}


def surroundings(work, name):
    """A destination's folder with neighbours that must not change."""
    area = work / name
    (area / "outside").mkdir(parents=True)
    (area / "outside/original.txt").write_bytes(b"original")
    (area / "in").mkdir()
    (area / "in/neighbour.txt").write_bytes(b"neighbour")
    return area


def compare_archives(work):
    for name, archive in foreign_archives().items():
        area = surroundings(work, name.replace("/", "-"))
        (area / "x.zip").write_bytes(archive)
        results = {}
        for reader, tool in READERS.items():
            target = area / "in" / reader
            results[reader] = (run(tool, area / "x.zip", target), tree(target) if target.exists() else None)
            check((area / "x.zip").read_bytes() == archive, f"{name}: {reader} leaves the archive alone")
        check(results["old"][0].startswith("ok"), f"{name}: 0.8.0 opens it ({results['old'][0]})")
        check(results["new"] == results["old"], f"{name}: same result as 0.8.0 ({results['new'][0]})")
        check(results["new-stream"] == results["old"], f"{name}: same result streamed ({results['new-stream'][0]})")

    for name, (archive, old, new) in UNSAFE.items():
        area = surroundings(work, name)
        (area / "x.zip").write_bytes(archive)
        for reader, tool in READERS.items():
            before = tree(area)
            target = area / "in" / "target"
            result = run(tool, area / "x.zip", target)
            expected = old if reader == "old" else new
            if expected is None:
                check(result.startswith("ok"), f"{name}: 0.8.0 accepted it ({result})")
                shutil.rmtree(target, ignore_errors=True)
            else:
                check(result == f"refused {expected}", f"{name}: {reader} refuses with {expected} ({result})")
            check(tree(area) == before, f"{name}: {reader} changes nothing")


def compare_legacy_names(work):
    archive = work / "cp437.zip"
    archive.write_bytes(raw(header(b"K\x81che \x9cber.txt", b"x"), header(b"a.txt", b"y")))
    names = {}
    for reader, tool in READERS.items():
        target = work / f"cp437-{reader}"
        check(run(tool, archive, target) == "ok -", f"code page 437: {reader} opens it")
        names[reader] = set(tree(target))
    check(names["new"] == names["new-stream"] == {"K\u00fcche \u00a3ber.txt", "a.txt"}, f"code page 437 names: {names}")
    check(names["old"] == {"K\x81che \x9cber.txt", "a.txt"}, "0.8.0 read them as Latin-1")


def check_links(work):
    area = surroundings(work, "links")
    entry = header(b"link", b"../../outside", **LINK)
    archives = {"link": raw(entry, header(b"a.txt", b"x")),
                "file below a link": raw(entry, header(b"link/original.txt", b"changed"), header(b"a.txt", b"x"))}
    for name, archive in archives.items():
        for reader, tool in READERS.items():
            (area / "x.zip").write_bytes(archive)
            before = tree(area)
            target = area / "in" / "target"
            result = run(tool, area / "x.zip", target)
            made = tree(target) if target.exists() else {}
            check(not any(item[0] == "link" for item in made.values()), f"{name}: {reader} creates no link")
            check(result.startswith("ok") == target.exists(), f"{name}: {reader} is complete or absent ({result})")
            shutil.rmtree(target, ignore_errors=True)
            check(tree(area) == before, f"{name}: {reader} changes nothing outside")

    # Destinations that are taken, also by a link.
    (area / "x.zip").write_bytes(python_zip([("original.txt", b"changed")]))
    (area / "in/taken").mkdir()
    (area / "in/taken/original.txt").write_bytes(b"mine")
    os.symlink("../outside", area / "in/link")
    os.symlink("../nowhere", area / "in/dangling")
    before = tree(area)
    for target in ["taken", "link", "dangling"]:
        for reader, tool in READERS.items():
            check(run(tool, area / "x.zip", area / "in" / target) == "refused file", f"{reader} refuses {target}")
            check(tree(area) == before, f"{reader} changes nothing at {target}")
    for target in ["taken/original.txt", "dangling"]:
        check(run(WRITERS["new-stream"], area / "outside", area / "in" / target) == "refused file",
              f"streamed packing refuses {target}")
        check(tree(area) == before, f"streamed packing changes nothing at {target}")


def check_memory(work):
    """A file of 512 MiB must not pass through memory whole."""
    project = work / "large"
    project.mkdir()
    size, block = 512 << 20, random.Random(5).randbytes(1 << 20)
    with open(project / "video.bin", "wb") as file:
        for _ in range(size >> 20):
            file.write(block)
    steps = [("pack-stream", project, work / "large.zip"), ("unpack-stream", work / "large.zip", work / "copy")]
    for command, source, target in steps:
        process = subprocess.Popen([NEW, command, str(source), str(target)], stdout=subprocess.PIPE)
        output = process.stdout.read().decode().strip()
        _, status, usage = os.wait4(process.pid, 0)
        process.returncode = status
        peak = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
        print(f"{command}: 512 MiB with a peak of {peak >> 20} MiB")
        check(status == 0 and output == "ok -", f"{command} of a large file ({output})")
        check(peak < 128 << 20, f"{command} stays below 128 MiB")
    check((work / "copy/video.bin").stat().st_size == size, "the large file is complete")
    with open(work / "copy/video.bin", "rb") as file:
        check(all(file.read(1 << 20) == block for _ in range(size >> 20)), "the large file is unchanged")


# Swift's TemporaryDirectory may be a link on macOS; compare in the real folder.
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder).resolve()
    for step in [compare_projects, compare_archives, compare_legacy_names, check_links, check_memory]:
        area = root / step.__name__
        area.mkdir()
        step(area)
        shutil.rmtree(area)

print(f"{count - len(failures)} of {count} checks passed")
sys.exit(1 if failures else 0)
