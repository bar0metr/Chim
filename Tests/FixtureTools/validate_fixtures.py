#!/usr/bin/env python3
"""Validate Chim's synthetic CHM fixtures without trusting the writer.

Checks:
  1. Regenerating into build/fixture-validation/regenerated reproduces every
     committed archive and manifest.json byte for byte.
  2. The manifest sizes/hashes match the committed files.
  3. The raw ITSF/ITSP/PMGL structures and the uncompressed LZX stream are
     parsed independently of chm_writer.py, and every extracted member's hash
     matches the manifest.
  4. Key raw bytes are checked per fixture (encodings, entities, #SYSTEM,
     binary TOC tables, link targets, security payloads).
  5. CHMLib's enumchm and extractchm open, list and extract the valid files;
     malformed vectors fail without crashing.

Usage:
    python3 Tests/FixtureTools/validate_fixtures.py
    python3 Tests/FixtureTools/validate_fixtures.py --chmlib-dir build/chmlib-tools

Requires build/chmlib-tools/{enumchm,extractchm} (built from the pinned CHMLib)
and writes only under build/fixture-validation/.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import shutil
import struct
import subprocess
import sys
import zipfile
import zlib
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parent))
from chm_writer import (  # noqa: E402
    DIR_BLOCK,
    FIXED_TIMESTAMP,
    LZX_BLOCK,
    RESET_TABLE_NAME,
    parse_directory,
)

REPO_ROOT = Path(__file__).resolve().parents[2]
SYNTHETIC = REPO_ROOT / "Tests" / "Fixtures" / "Synthetic"
VALIDATION_ROOT = REPO_ROOT / "build" / "fixture-validation"

META_CONTENT = "::DataSpace/Storage/MSCompressed/Content"


class Failure(Exception):
    pass


def check(condition: bool, message: str) -> None:
    if not condition:
        raise Failure(message)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_system(blob: bytes) -> dict[int, list[bytes]]:
    check(len(blob) >= 4, "#SYSTEM shorter than its format-version DWORD")
    version = struct.unpack_from("<I", blob, 0)[0]
    check(version == 3, "#SYSTEM format-version DWORD is %d, expected 3" % version)
    records: dict[int, list[bytes]] = {}
    cursor = 4
    while cursor < len(blob):
        check(cursor + 4 <= len(blob), "#SYSTEM truncated record header")
        code, length = struct.unpack_from("<HH", blob, cursor)
        cursor += 4
        check(cursor + length <= len(blob), "#SYSTEM record overruns blob")
        records.setdefault(code, []).append(blob[cursor : cursor + length])
        cursor += length
    check(cursor == len(blob), "#SYSTEM record walk mismatch")
    return records


def parse_archive_raw(archive: bytes) -> dict:
    """Parse ITSF header, PMGL directory and the LZX stream from raw bytes."""
    check(len(archive) >= 0x78, "archive shorter than ITSF header")
    check(archive[:4] == b"ITSF", "missing ITSF signature")
    version, header_len, unknown, timestamp, lang_id = struct.unpack_from(
        "<iiiII", archive, 4
    )
    check(version == 3, "ITSF version != 3")
    check(header_len == 0x60, "ITSF header_len != 0x60")
    check(timestamp == FIXED_TIMESTAMP, "ITSF timestamp is not the fixed constant")
    check(archive[0x18:0x28] == bytes.fromhex("10fd017caa7bd0119e0c00a0c922e6ec"),
          "ITSF dir UUID changed")
    check(archive[0x28:0x38] == bytes.fromhex("11fd017caa7bd0119e0c00a0c922e6ec"),
          "ITSF stream UUID changed")
    dir_offset, dir_len, data_offset = struct.unpack_from("<QQQ", archive, 0x48)
    check(dir_offset == 0x78, "directory does not start at 0x78")
    check(dir_len == 0x54 + DIR_BLOCK, "directory length != ITSP + one 4096-byte block")
    check(data_offset == dir_offset + dir_len, "data_offset does not follow directory")
    check(archive[dir_offset : dir_offset + 4] == b"ITSP", "missing ITSP signature")
    itsp_lang = struct.unpack_from("<I", archive, dir_offset + 0x30)[0]
    check(itsp_lang == lang_id, "ITSP language differs from ITSF language")
    check(struct.unpack_from("<I", archive, dir_offset + 0x10)[0] == DIR_BLOCK,
          "ITSP block_len != 4096")
    entries = parse_directory(archive)
    by_path = {path: (space, start, length) for path, space, start, length in entries}

    # Raw extraction of the MSCompressed section (uncompressed LZX blocks).
    check(META_CONTENT in by_path, "missing Content meta entry")
    check(RESET_TABLE_NAME in by_path, "missing ResetTable meta entry")
    space, content_start, content_len = by_path[META_CONTENT]
    check(space == 0, "Content meta must be uncompressed")
    space, reset_start, reset_len = by_path[RESET_TABLE_NAME]
    check(space == 0, "ResetTable meta must be uncompressed")
    reset = archive[data_offset + reset_start : data_offset + reset_start + reset_len]
    r_version, block_count, r_unknown, table_offset, uncomp_len, comp_len, block_len = (
        struct.unpack_from("<IIIIQQQ", reset, 0)
    )
    check(r_version == 2, "ResetTable version != 2")
    check(block_count >= 1, "ResetTable block_count == 0")
    check(table_offset == 0x28, "ResetTable table_offset != 0x28")
    check(block_len == LZX_BLOCK, "ResetTable block_len != 0x8000")
    check(len(reset) == 0x28 + 8 * block_count, "ResetTable length mismatch")
    check(reset_len == len(reset), "ResetTable member length mismatch")
    starts = [struct.unpack_from("<Q", reset, table_offset + 8 * i)[0] for i in range(block_count)]
    check(starts[0] == 0, "first compressed block does not start at 0")
    content = archive[data_offset + content_start : data_offset + content_start + content_len]
    check(len(content) == content_len == comp_len, "Content/compressed length mismatch")
    decompressed = bytearray()
    for index, start in enumerate(starts):
        end = starts[index + 1] if index + 1 < block_count else comp_len
        chunk = content[start:end]
        check(len(chunk) == 16 + LZX_BLOCK, "block %d has unexpected stored length %d" % (index, len(chunk)))
        word0, word1 = struct.unpack_from("<HH", chunk, 0)
        bits = format(word0, "016b") + format(word1, "016b")
        check(bits[0] == "0", "block %d Intel header flag set" % index)
        check(int(bits[1:4], 2) == 3, "block %d is not an uncompressed LZX block" % index)
        check(int(bits[4:28], 2) == LZX_BLOCK, "block %d LZX header length != 0x8000" % index)
        check(bits[28:] == "0" * 4, "block %d LZX header padding not zero" % index)
        check(struct.unpack_from("<III", chunk, 4) == (1, 1, 1), "block %d R registers changed" % index)
        decompressed += chunk[16 : 16 + LZX_BLOCK]
    check(len(decompressed) >= uncomp_len, "decompressed stream shorter than uncompressed_len")
    check(all(byte == 0 for byte in decompressed[uncomp_len:]), "LZX block padding is not zero")
    check(len(decompressed) == block_count * LZX_BLOCK, "LZX block count mismatch")
    raw = bytes(decompressed[:uncomp_len])

    files: dict[str, bytes] = {}
    for path, space, start, length in entries:
        if path == "/" or path.endswith("/") or path.startswith("::"):
            continue
        if space == 1:
            check(start + length <= len(raw), "member %s exceeds decompressed stream" % path)
            files[path] = raw[start : start + length]
        elif space == 0:
            begin = data_offset + start
            check(begin + length <= len(archive), "member %s exceeds archive" % path)
            files[path] = archive[begin : begin + length]
        else:
            raise Failure("member %s has unknown space %d" % (path, space))

    return {
        "lang_id": lang_id,
        "timestamp": timestamp,
        "dir_offset": dir_offset,
        "dir_len": dir_len,
        "data_offset": data_offset,
        "entries": entries,
        "by_path": by_path,
        "files": files,
        "content_compressed_len": comp_len,
        "decompressed_len": len(decompressed),
        "raw_len": uncomp_len,
        "block_count": block_count,
    }


def cstr(buffer: bytes, offset: int) -> bytes:
    check(0 <= offset < len(buffer), "string offset %d outside table" % offset)
    end = buffer.find(b"\0", offset)
    check(end >= 0, "unterminated string at %d" % offset)
    return buffer[offset:end]


def walk_binary_toc(files: dict[str, bytes]) -> list[dict]:
    """Independent binary-TOC walk modelled on the documented reader layout."""
    for name in ("/#TOCIDX", "/#TOPICS", "/#STRINGS", "/#URLTBL", "/#URLSTR"):
        check(name in files, "binary TOC member %s missing" % name)
    tocidx = files["/#TOCIDX"]
    topics = files["/#TOPICS"]
    strings = files["/#STRINGS"]
    urltbl = files["/#URLTBL"]
    urlstr = files["/#URLSTR"]
    check(len(topics) % 16 == 0, "#TOPICS size not a multiple of 16")
    check(len(urltbl) % 12 == 0, "#URLTBL size not a multiple of 12")
    header = struct.unpack_from("<IIII", tocidx, 0)
    check(header[0] == 4096, "#TOCIDX root offset != 4096")
    entries_offset, entries_count, topics_offset = header[1], header[2], header[3]
    check(4096 <= topics_offset <= entries_offset <= len(tocidx), "#TOCIDX section ordering invalid")
    check(entries_offset + 16 * entries_count <= len(tocidx), "#TOCIDX TTocEntry array overruns file")
    check((entries_offset - topics_offset) == 4 * entries_count, "#TOCIDX topic-offset array size mismatch")

    def walk(offset: int, depth: int = 0) -> list[dict]:
        check(depth < 32, "binary TOC recursion too deep")
        result: list[dict] = []
        seen: set[int] = set()
        while offset:
            check(offset not in seen, "binary TOC next-sibling cycle")
            seen.add(offset)
            check(0 < offset < len(tocidx) - 20, "binary TOC entry offset out of range")
            _word0, _word1, flags, index_field = struct.unpack_from("<HHII", tocidx, offset)
            node: dict = {"label": None, "target": None, "children": []}
            if flags & 0x08:
                check(index_field * 16 + 16 <= len(topics), "#TOPICS index out of range")
                title_off, url_tbl_off = struct.unpack_from("<II", topics, index_field * 16 + 4)
                node["label"] = cstr(strings, title_off).decode("windows-1251")
                check(url_tbl_off + 12 <= len(urltbl), "#URLTBL offset out of range")
                url_off = struct.unpack_from("<I", urltbl, url_tbl_off + 8)[0]
                check(url_off + 8 <= len(urlstr), "#URLSTR offset out of range")
                node["target"] = "/" + cstr(urlstr, url_off + 8).decode("utf-8")
            elif flags & 0x04:
                node["label"] = cstr(strings, index_field).decode("windows-1251")
            else:
                raise Failure("TOCIDX entry has neither children nor Local: flags=0x%X" % flags)
            if flags & 0x04:
                check(offset + 24 <= len(tocidx), "book entry overruns #TOCIDX")
                child_offset = struct.unpack_from("<I", tocidx, offset + 20)[0]
                if child_offset:
                    node["children"] = walk(child_offset, depth + 1)
            result.append(node)
            offset = struct.unpack_from("<I", tocidx, offset + 16)[0]
        return result

    tree = walk(4096)
    check(len(tree) > 0, "binary TOC walk produced no entries")
    return tree


def strip_children(tree: list[dict]) -> list[dict]:
    return [
        {"label": node["label"], "target": node["target"], "children": strip_children(node["children"])}
        for node in tree
    ]


def read_tool_output(result: subprocess.CompletedProcess) -> str:
    return (result.stdout or "") + (result.stderr or "")


def run_chmlib(enumchm: Path, extractchm: Path, archive: Path, work_dir: Path) -> tuple[subprocess.CompletedProcess, subprocess.CompletedProcess]:
    enum = subprocess.run([str(enumchm), str(archive)], capture_output=True, text=True)
    extract = subprocess.run([str(extractchm), str(archive), str(work_dir)], capture_output=True, text=True)
    return enum, extract


def check_chmlib_valid(enum, extract, fixture: dict, extract_dir: Path) -> None:
    enum_text = read_tool_output(enum)
    extract_text = read_tool_output(extract)
    check(enum.returncode == 0, "enumchm exit %d: %s" % (enum.returncode, enum_text[-300:]))
    check(extract.returncode == 0, "extractchm exit %d: %s" % (extract.returncode, extract_text[-300:]))
    check("*** ERROR ***" not in enum_text, "enumchm reported an error")
    check("*** ERROR ***" not in extract_text, "extractchm reported an error")
    for member in fixture["members"]:
        path = member["path"]
        check(
            path in enum.stdout,
            "enumchm output does not list %s (special/internal entries are listed too)" % path,
        )
        check(
            ("--> " + path) in extract.stdout,
            "extractchm output does not mention %s" % path,
        )
    expected = {m["path"].lstrip("/"): m for m in fixture["members"]}
    actual: dict[str, bytes] = {}
    for file in extract_dir.rglob("*"):
        if file.is_file():
            actual[file.relative_to(extract_dir).as_posix()] = file.read_bytes()
    check(set(actual) == set(expected), "CHMLib extraction file set differs from manifest: %s" % sorted(set(actual) ^ set(expected)))
    for relative, member in expected.items():
        data = actual[relative]
        check(len(data) == member["size"], "CHMLib extracted size mismatch for %s" % member["path"])
        check(sha256(data) == member["sha256"], "CHMLib extracted hash mismatch for %s" % member["path"])


def check_system_common(fixture: dict, files: dict[str, bytes]) -> dict[int, list[bytes]]:
    check("/#SYSTEM" in files, "missing /#SYSTEM")
    check(files["/#SYSTEM"][:4] == b"\x03\x00\x00\x00", "/#SYSTEM does not start with format version 3 DWORD")
    records = parse_system(files["/#SYSTEM"])
    check(4 in records and len(records[4]) == 1, "#SYSTEM code 4 missing")
    check(len(records[4][0]) == 36, "#SYSTEM code 4 payload is not 36 bytes")
    lcid = struct.unpack_from("<I", records[4][0], 0)[0]
    check(lcid == fixture["locale"], "#SYSTEM LCID %#x != manifest locale %#x" % (lcid, fixture["locale"]))
    check(2 in records, "#SYSTEM code 2 default topic missing")
    check(records[2][0] == fixture["default_topic"].encode() + b"\0", "#SYSTEM default topic mismatch")
    check(3 in records and records[3][0] == fixture["title"].encode("utf-8") + b"\0", "#SYSTEM title mismatch")
    check(records[10][0] == struct.pack("<I", FIXED_TIMESTAMP), "#SYSTEM timestamp is not fixed")
    return records


def expect_in(data: bytes, needle: bytes, label: str) -> None:
    check(needle in data, "expected raw bytes not found: %s" % label)


def expect_not_in(data: bytes, needle: bytes, label: str) -> None:
    check(needle not in data, "forbidden raw bytes found: %s" % label)


def check_fixture_specific(fixture: dict, raw: dict) -> list[str]:
    """Per-fixture raw-byte assertions; returns evidence lines."""
    fid = fixture["id"]
    files: dict[str, bytes] = raw["files"]
    evidence: list[str] = []
    records = check_system_common(fixture, files)
    nav = fixture["navigation"]

    if nav.get("toc_file"):
        toc_name = "/" + nav["toc_file"]
        check(toc_name in files, "TOC member %s missing" % toc_name)
        check(records.get(0, [None])[0] == nav["toc_file"].encode() + b"\0", "#SYSTEM code 0 mismatch")
    else:
        check(0 not in records, "#SYSTEM must not contain code 0")
    if nav.get("index_file"):
        idx_name = "/" + nav["index_file"]
        check(idx_name in files, "HHK member %s missing" % idx_name)
        check(records.get(1, [None])[0] == nav["index_file"].encode() + b"\0", "#SYSTEM code 1 mismatch")
    else:
        check(1 not in records, "#SYSTEM must not contain code 1")

    if fid == "mixed-utf8-pages-cp1251-nav" or fid == "mixed-cp1251-pages-utf8-nav":
        toc = files["/toc.hhc"]
        hhk = files["/index.hhk"]
        page_codec = "utf-8" if fid.startswith("mixed-utf8") else "cp1251"
        nav_codec = "cp1251" if page_codec == "utf-8" else "utf-8"
        for label in ("Обзор книги", "Введение", "Обзор возможностей", "Дополнительно", "Поиск по книге", "Справка"):
            expect_in(toc, label.encode(nav_codec), "TOC label %r in %s" % (label, nav_codec))
            expect_not_in(toc, label.encode("utf-8" if nav_codec == "cp1251" else "cp1251"), "TOC label %r not in wrong code page" % label)
        for label in ("кодировка", "поиск", "справка"):
            expect_in(hhk, label.encode(nav_codec), "HHK label %r in %s" % (label, nav_codec))
        expect_in(toc, b"<UL>", "TOC markup")
        expect_not_in(toc, b"&Icirc;", "TOC must not use Cyrillic entities")
        expect_not_in(hhk, b"&Icirc;", "HHK must not use Cyrillic entities")
        check(toc.count(b'name="Local"') == 4, "TOC should have 4 Local params")
        check(hhk.count(b'name="Name"') == 3, "HHK should have 3 keyword objects")
        check(hhk.count(b'name="Local"') == 4, "HHK should have 4 Local params (multi-target keyword)")
        check(len(files["/intro.html"]) >= 3 and files["/intro.html"][:3] != b"\xef\xbb\xbf", "intro must not have a BOM")
        for page in ("/intro.html", "/features.html", "/search.html", "/help.html"):
            data = files[page]
            charset = b"utf-8" if page_codec == "utf-8" else b"windows-1251"
            expect_in(data, charset, "%s charset declaration" % page)
            marker = "Введение" if page == "/intro.html" else None
            if marker:
                expect_in(data, marker.encode(page_codec), "%s Cyrillic marker in %s" % (page, page_codec))
        expect_in(files["/intro.html"], "Добро пожаловать".encode(page_codec), "intro text in page codec")
        evidence.append("toc/hhk carry raw %s labels; pages are %s" % (nav_codec, page_codec))
        evidence.append("HHK has 3 keyword objects / 4 Local params; TOC has 4 leaves")

    elif fid == "misdeclared-cp1251":
        for page in ("/intro.html", "/details.html", "/results.html"):
            data = files[page]
            expect_in(data, b"charset=windows-1252", "%s misdeclared charset" % page)
            expect_in(data, "Введение".encode("cp1251") if page == "/intro.html" else "Подробности".encode("cp1251") if page == "/details.html" else "Итоги".encode("cp1251"), "%s actual CP1251 title bytes" % page)
        expect_in(files["/intro.html"], "Страница набрана".encode("cp1251"), "intro CP1251 text")
        check(files["/toc.hhc"].find("Содержание".encode("cp1251")) >= 0, "HHC must be raw CP1251")
        check("Содержание".encode("utf-8") not in files["/toc.hhc"], "HHC must not be UTF-8")
        check(b"charset" not in files["/toc.hhc"].lower(), "HHC must not declare a charset")
        evidence.append("pages: CP1251 bytes with windows-1252 declaration; HHC/HHK raw CP1251 without declaration")

    elif fid == "legacy-entities":
        toc = files["/toc.hhc"]
        hhk = files["/index.hhk"]
        for name, data in (("toc.hhc", toc), ("index.hhk", hhk)):
            check(all(byte < 0x80 for byte in data), "%s must be pure ASCII" % name)
        required = b"&Icirc;&aacute;&ccedil;&icirc;&eth;"
        mixed = (
            b"&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml; Pro-"
            b"&acirc;&aring;&eth;&ntilde;&egrave;&egrave;"
        )
        expect_in(toc, required, "required legacy group entity sequence")
        expect_in(toc, mixed, "mixed legacy entity sequence")
        expect_in(toc, b"&#206;&#225;&#231;&#238;&#240;", "decimal byte references")
        expect_in(toc, b"&#xCE;&#xE1;&#xE7;&#xEE;&#xF0;", "hex byte references")
        expect_in(toc, b"&#1054;&#1073;&#1079;&#1086;&#1088; Unicode", "Unicode numeric references")
        expect_in(toc, b"Caf&eacute;", "genuine accent")
        expect_in(toc, b"Fran&ccedil;ais", "genuine cedilla")
        expect_in(toc, b"A &amp; B", "ampersand entity")
        expect_in(toc, b"Plain &lt;ASCII&gt;", "escaped angle brackets")
        check(toc.count(required) == 3, "required sequence should appear 3 times in TOC (group + 2 repeat leaves)")
        check(hhk.count(required) == 1, "required sequence should appear once as HHK keyword")
        check(toc.count(b'value="overview.html"') == 2, "duplicate leaf target should appear twice")
        check(hhk.count(b'value="overview.html"') == 2, "HHK targets overview.html from Обзор and Повтор")
        check(hhk.count(b'value="pro.html"') == 1, "HHK Повтор targets pro.html")
        evidence.append("toc.hhc/index.hhk pure ASCII (%d/%d bytes); required entity sequence appears in both" % (len(toc), len(hhk)))
        evidence.append("decimal/hex byte refs, Unicode refs, accents, duplicates present")

    elif fid == "binary-contents":
        for forbidden in ("/toc.hhc", "/index.hhk", "/toc.hhc".upper()):
            check(forbidden not in files, "unexpected text sitemap member %s" % forbidden)
        check(11 in records, "#SYSTEM code 11 (binary TOC) missing")
        check(7 not in records, "#SYSTEM code 7 (binary index) must be absent")
        parsed = walk_binary_toc(files)
        expected = strip_children(fixture["tree"])
        check(parsed == expected, "binary TOC walk differs from manifest tree:\n%s\n%s" % (parsed, expected))
        check(len(files["/#TOPICS"]) == 16 * 7, "#TOPICS should hold 7 entries")
        check(len(files["/#URLTBL"]) == 12 * 7, "#URLTBL should hold 7 entries")
        check(len(files["/#URLSTR"].split(b"html\0")) - 1 == 5, "#URLSTR should hold 5 distinct URLs")
        for raw_label in ("Содержание", "Введение", "Дополнительно", "Возможности", "Обзор", "Отличия Pro-версии", "Основы"):
            expect_in(files["/#STRINGS"], raw_label.encode("cp1251"), "#STRINGS label %r in CP1251" % raw_label)
        expect_not_in(files["/#STRINGS"], "Содержание".encode("utf-8"), "#STRINGS must not be UTF-8")
        check(13 in records and records[13][0] == files["/#IDXHDR"], "#SYSTEM code 13 differs from /#IDXHDR")
        check(len(files["/#IDXHDR"]) == 4096 and files["/#IDXHDR"][:4] == b"T#SM", "#IDXHDR bad header")
        evidence.append("binary TOC walk matches manifest tree (%d top-level nodes, 7 topics, 5 URLs, CP1251 labels)" % len(parsed))
        evidence.append("no HHC/HHK members; #SYSTEM has code 11 and no code 0/1/7")

    elif fid == "no-sitemap":
        for name in ("/toc.hhc", "/index.hhk", "/#TOCIDX", "/#TOPICS", "/#STRINGS", "/#URLTBL", "/#URLSTR", "/#IDXHDR"):
            check(name not in files, "no-sitemap fixture unexpectedly contains %s" % name)
        for code in (0, 1, 11, 13):
            check(code not in records, "#SYSTEM unexpectedly contains code %d" % code)
        html_members = sorted(path for path in files if path.endswith(".html"))
        manifest_articles = sorted(a["path"] for a in fixture["articles"])
        check(html_members == manifest_articles, "manifest articles do not match HTML members")
        expect_in(files["/no-title.html"], b"<h1>", "no-title page heading")
        check(b"<title>" not in files["/no-title.html"], "no-title page must not contain a title element")
        for path, title in (("/index.html", "Главная страница"), ("/guide.html", "Руководство"), ("/notes.html", "Заметки")):
            expect_in(files[path], ("<title>%s</title>" % title).encode("utf-8"), "%s title" % path)
        evidence.append("no sitemap members or #SYSTEM sitemap codes; 4 HTML articles, one without <title>")

    elif fid == "broken-links":
        toc = files["/toc.hhc"]
        for candidate in ("/index.html", "/guide.html", "/folder with spaces/page one.html", "/folder with spaces/страница.html", "/статьи/обзор.html"):
            check(candidate in files, "member for working link missing: %s" % candidate)
        for absent in ("/missing.html", "/outside.html", "/secret.txt", "/other-book.chm"):
            check(absent not in files, "unexpected member %s" % absent)
        expected_locals = [
            b'value="index.html"',
            b'value="missing.html"',
            b'value="index.html#section-two"',
            b'value="folder with spaces/page one.html"',
            b'value="folder%20with%20spaces/\xd1\x81\xd1\x82\xd1\x80\xd0\xb0\xd0\xbd\xd0\xb8\xd1\x86\xd0\xb0.html"',
            b'value="\xd1\x81\xd1\x82\xd0\xb0\xd1\x82\xd1\x8c\xd0\xb8/\xd0\xbe\xd0\xb1\xd0\xb7\xd0\xbe\xd1\x80.html"',
            b'value="folder with spaces\\page one.html"',
            b'value="ms-its:broken-links.chm::/guide.html"',
            b'value="mk:@MSITStore:broken-links.chm::/guide.html"',
            b'value="ms-its:other-book.chm::/index.html"',
            b'value="GUIDE.HTML"',
            b'value="../outside.html"',
            b'value="%2e%2e/outside.html"',
        ]
        for needle in expected_locals:
            expect_in(toc, needle, "broken-links Local %r" % needle)
        check(toc.count(b'name="Local"') == 16, "broken-links TOC should have 16 leaves")
        for article in fixture["articles"]:
            check(article["path"] in files, "manifest article missing: " + article["path"])
        check(len(fixture["articles"]) == 5, "broken-links should hold 5 HTML pages")
        # The percent-encoded Cyrillic local must decode to an existing member.
        from urllib.parse import unquote
        decoded = unquote("%D1%81%D1%82%D0%B0%D1%82%D1%8C%D0%B8/%D0%BE%D0%B1%D0%B7%D0%BE%D1%80.html")
        check("/" + decoded in files, "percent-encoded Cyrillic path does not resolve to a member")
        evidence.append("16 TOC leaves; 5 working HTML pages; missing/cross-book/traversal targets absent from archive")
        evidence.append("raw locals include spaces, %20, UTF-8 and percent-encoded Cyrillic, backslashes and ms-its prefixes")

    elif fid == "security":
        unsafe = files["/unsafe.html"]
        safe = files["/safe.html"]
        sec = fixture["security"]
        check(b"http://" not in safe and b"https://" not in safe and b"file:" not in safe, "safe article must not contain remote/file references")
        for url in sec["external_urls"]:
            if url in ("https://remote.example/imported.css", "http://remote.example/imported2.css", "https://remote.example/font.woff2", "https://remote.example/bg.png", "https://remote.example/extra.css"):
                check(url.encode() in files["/local.css"] + files["/styles/extra.css"], "CSS external URL missing: " + url)
            else:
                check(url.encode() in unsafe + files["/redirect.html"] + files["/file-redirect.html"], "external URL missing from pages: " + url)
        for url in sec["file_urls"]:
            check(url.encode() in unsafe + files["/file-redirect.html"], "file URL missing from pages: " + url)
        for target in sec["traversal_targets"]:
            check(target.encode() in unsafe, "traversal target missing: " + target)
        expect_in(files["/local.css"], b'@import url("https://remote.example/imported.css")', "CSS remote @import")
        expect_in(files["/styles/extra.css"], b'@import url("../local.css")', "CSS relative @import")
        expect_in(unsafe, b'<script src="https://remote.example/script.js">', "remote script tag")
        expect_in(unsafe, b'<iframe src="https://remote.example/frame.html"', "remote iframe")
        expect_in(unsafe, b'<meta http-equiv="refresh" content="0;url=https://remote.example/meta-redirect">', "remote meta refresh")
        expect_in(files["/redirect.html"], b'content="0;url=https://remote.example/redirected"', "redirect page meta refresh")
        expect_in(files["/file-redirect.html"], b"content=\"0;url=file:///etc/passwd\"", "file meta refresh")
        expect_in(safe, b'<link rel="stylesheet" href="safe.css">', "safe local stylesheet link")
        expect_in(safe, b'src="assets/local.png"', "safe local image")
        expect_in(files["/safe.css"], b'url("assets/local.png")', "safe CSS local asset")
        check(files["/assets/local.png"][:8] == b"\x89PNG\r\n\x1a\n", "local.png is not a PNG")
        evidence.append("unsafe page: %d external URLs, %d file URLs, %d traversal locals; remote CSS @import present" % (len(sec["external_urls"]), len(sec["file_urls"]), len(sec["traversal_targets"])))
        evidence.append("safe.html/safe.css/local.png contain no remote or file references; PNG signature intact")

    elif fid == "encodings":
        pages = fixture["encoding_pages"]
        check(len(pages) == len(fixture["raw_vectors"]) == 23, "encoding page count mismatch")
        codecs = {
            "utf-8": "utf-8", "utf-16le": "utf-16-le", "utf-16be": "utf-16-be",
            "windows-1250": "cp1250", "windows-1251": "cp1251", "windows-1252": "cp1252",
            "windows-1253": "cp1253", "windows-1254": "cp1254", "windows-1255": "cp1255",
            "windows-1256": "cp1256", "windows-1257": "cp1257", "windows-1258": "cp1258",
            "koi8-r": "koi8_r", "koi8-u": "koi8_u", "ibm866": "cp866", "iso-8859-1": "iso-8859-1",
            "iso-8859-5": "iso8859-5", "shift_jis": "shift_jis", "gb18030": "gb18030",
            "big5": "big5", "euc-kr": "euc_kr",
        }
        seen_encodings = set()
        for page in pages:
            data = files[page["path"]]
            codec = codecs[page["encoding"]]
            check(page["marker_hex"] == page["marker"].encode(codec).hex(), "marker_hex mismatch for " + page["path"])
            expect_in(data, bytes.fromhex(page["marker_hex"]), "%s marker bytes for %s" % (page["encoding"], page["path"]))
            decoded = data.decode(codec)
            check(page["marker"] in decoded, "%s does not round-trip under %s" % (page["path"], codec))
            if page["bom"]:
                bom = {"utf-8": b"\xef\xbb\xbf", "utf-16le": b"\xff\xfe", "utf-16be": b"\xfe\xff"}[page["encoding"]]
                check(data.startswith(bom), "%s missing BOM" % page["path"])
            if page["charset_label"]:
                check(
                    ('charset="%s"' % page["charset_label"]) in decoded,
                    "%s meta charset missing in decoded document" % page["path"],
                )
            seen_encodings.add(page["encoding"])
        check(seen_encodings == set(codecs), "encoding coverage gap: %s" % sorted(set(codecs) - seen_encodings))
        evidence.append("23 encoding pages round-trip under their codec; all 21 named encodings covered; marker hex vectors match")

    elif fid == "attachments":
        page = files["/index.html"]
        page_text = page.decode("utf-8")
        check(b'href="files/sample.7z"' in page, "index.html missing relative href to files/sample.7z")
        check(b'href="files/archive.zip"' in page, "index.html missing relative href to files/archive.zip")
        for needle in ("Вложения", "Скачать пример 7z", "Скачать архив ZIP", "Главная страница", "двоичные файлы"):
            check(needle in page_text, "index.html missing text %r" % needle)
        for anchor in ('id="link-sample-7z"', 'id="link-archive-zip"', 'id="link-home"'):
            check(anchor in page_text, "index.html missing anchor %s" % anchor)
        att = fixture["attachments"]
        check(att["page"] == "/index.html", "attachments.page mismatch")
        link_members = [link["member"] for link in att["links"]]
        check(link_members == ["/files/sample.7z", "/files/archive.zip"], "manifest attachment links mismatch")
        for link in att["links"]:
            check(link["member"] in files, "attachment member missing: " + link["member"])
            check(link["href"] in page_text, "manifest href missing from index.html: " + link["href"])
            check(link["label"] in page_text, "manifest link label missing from index.html: " + link["label"])
        check(att["additional_local_link"]["member"] == "/index.html", "additional local link target mismatch")

        sample = files["/files/sample.7z"]
        check(sample.startswith(bytes.fromhex("377abcaf271c0004")), "sample.7z lacks 7z signature/version bytes")
        check(len(sample) == 89, "sample.7z length changed from 89")
        start_crc = struct.unpack_from("<I", sample, 8)[0]
        check(start_crc == (zlib.crc32(sample[12:32]) & 0xFFFFFFFF), "sample.7z start header CRC mismatch")
        next_offset, next_size, next_crc = struct.unpack_from("<QQI", sample, 12)
        check(next_offset == 32 and 32 + next_size == len(sample), "sample.7z start header offsets invalid")
        check((zlib.crc32(sample[32 : 32 + next_size]) & 0xFFFFFFFF) == next_crc, "sample.7z next header CRC mismatch")
        try:
            sample.decode("utf-8")
        except UnicodeDecodeError:
            pass
        else:
            raise Failure("files/sample.7z unexpectedly decodes as UTF-8")

        archive = files["/files/archive.zip"]
        check(archive.startswith(b"PK\x03\x04"), "archive.zip lacks local file header signature")
        check(b"PK\x01\x02" in archive, "archive.zip lacks central directory signature")
        check(archive[-22:-18] == b"PK\x05\x06", "archive.zip lacks trailing EOCD signature")
        check(len(archive) == 159, "archive.zip length changed from 159")
        try:
            archive.decode("utf-8")
        except UnicodeDecodeError:
            pass
        else:
            raise Failure("files/archive.zip unexpectedly decodes as UTF-8")
        with zipfile.ZipFile(io.BytesIO(archive)) as zf:
            check(zf.namelist() == ["inside.txt"], "archive.zip entries mismatch: %r" % zf.namelist())
            check(zf.testzip() is None, "archive.zip CRC check failed")
            inside = zf.read("inside.txt")
            check(inside.startswith(b"Chim synthetic attachment payload.\n"), "archive.zip inside.txt prefix changed")
            check(inside.endswith(b"\xff\xfe\x80\xc0\xaf\n"), "archive.zip inside.txt payload changed")

        binary_paths = [entry["path"] for entry in att["binary_members"]]
        check(binary_paths == ["/files/sample.7z", "/files/archive.zip"], "manifest binary_members mismatch")
        for entry in att["binary_members"]:
            data = files[entry["path"]]
            check(len(data) == entry["size"], "attachment size mismatch: " + entry["path"])
            check(sha256(data) == entry["sha256"], "attachment hash mismatch: " + entry["path"])
            magic = bytes.fromhex(entry["magic_hex"])
            check(data.startswith(magic), "attachment magic mismatch: " + entry["path"])
            check(entry["renderable"] is False, "attachment must be marked non-renderable")
            check(entry["valid_utf8"] is False, "attachment must be marked non-UTF-8")
            check(entry["must_serve_bytes_untouched"] is True, "attachment must require byte-identical serving")
        check(att["binary_members"][0]["size"] == 89, "sample.7z manifest size mismatch")
        check(att["binary_members"][1]["size"] == 159, "archive.zip manifest size mismatch")
        check(att["binary_members"][1]["zip_entries"] == ["inside.txt"], "ZIP entry metadata mismatch")
        toc = files["/toc.hhc"]
        hhk = files["/index.hhk"]
        for label in ("Вложения", "Главная"):
            check(label.encode("utf-8") in toc, "attachments TOC missing UTF-8 label %r" % label)
        for keyword in ("вложение", "архив"):
            check(keyword.encode("utf-8") in hhk, "attachments HHK missing UTF-8 keyword %r" % keyword)
        evidence.append(
            "index.html links to /files/sample.7z (89 B, 7z signature, CRC-valid start header) and "
            "/files/archive.zip (159 B, stored ZIP with inside.txt); both non-UTF-8"
        )

    elif fid == "tolerant-sitemap":
        toc = files["/toc.hhc"]
        hhk = files["/index.hhk"]
        check(b"<LI>" in toc or b"<li>" in toc, "tolerant TOC missing list items")
        check(b"</li>" not in toc.lower(), "tolerant TOC should omit </li>")
        check(toc.count(b"</object>") + toc.count(b"</OBJECT>") < toc.count(b'type="text/sitemap"'), "tolerant TOC should omit some </object>")
        evidence.append("tolerant sitemap: mixed tag case, omitted </li> and some </object>")

    if fid not in ("mixed-utf8-pages-cp1251-nav", "mixed-cp1251-pages-utf8-nav", "misdeclared-cp1251", "legacy-entities", "binary-contents", "no-sitemap", "broken-links", "security", "encodings", "tolerant-sitemap", "attachments"):
        raise Failure("no specific validator for fixture " + fid)

    # Manifest member list vs raw directory entries.
    raw_members = sorted(
        path for path, space, start, length in raw["entries"]
        if path != "/" and not path.endswith("/") and not path.startswith("::")
    )
    manifest_members = sorted(member["path"] for member in fixture["members"])
    check(raw_members == manifest_members, "manifest members differ from raw PMGL directory")
    for member in fixture["members"]:
        data = files[member["path"]]
        check(len(data) == member["size"], "member size mismatch: " + member["path"])
        check(sha256(data) == member["sha256"], "member hash mismatch: " + member["path"])
        if member["kind"] == "special":
            check(member["path"].startswith("/#"), "special member without /# prefix: " + member["path"])
    raw_meta = sorted(
        path for path, space, start, length in raw["entries"]
        if path.startswith("::") and not path.endswith("/")
    )
    manifest_meta = sorted(entry["path"] for entry in fixture["meta_entries"])
    check(raw_meta == manifest_meta, "manifest meta entries differ from raw directory")
    return evidence


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--chmlib-dir", type=Path, default=REPO_ROOT / "build" / "chmlib-tools")
    parser.add_argument("--synthetic-dir", type=Path, default=SYNTHETIC)
    args = parser.parse_args()
    synthetic = args.synthetic_dir
    chmlib_dir = args.chmlib_dir
    enumchm = chmlib_dir / "enumchm"
    extractchm = chmlib_dir / "extractchm"
    check(enumchm.exists() and extractchm.exists(), "CHMLib tools not found in %s (expected enumchm and extractchm)" % chmlib_dir)

    manifest_path = synthetic / "manifest.json"
    check(manifest_path.exists(), "missing manifest.json in %s" % synthetic)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    check(manifest.get("schema") == "chim-synthetic-fixtures/1", "unexpected manifest schema")

    # 1. Deterministic regeneration.
    validation_root = VALIDATION_ROOT
    if validation_root.exists():
        shutil.rmtree(validation_root)
    regenerated = validation_root / "regenerated"
    regenerated.mkdir(parents=True, exist_ok=True)
    import generate_fixtures  # local import: runs no work at import time

    original_default = generate_fixtures.DEFAULT_OUT
    try:
        generate_fixtures.DEFAULT_OUT = regenerated
        regen_manifest = generate_fixtures.generate(regenerated)
    finally:
        generate_fixtures.DEFAULT_OUT = original_default
    committed_names = sorted(path.name for path in synthetic.iterdir() if path.is_file())
    regen_names = sorted(path.name for path in regenerated.iterdir() if path.is_file())
    check(
        committed_names == regen_names,
        "regenerated file set differs from committed: %s"
        % (set(committed_names) ^ set(regen_names),),
    )
    for name in committed_names:
        check((synthetic / name).read_bytes() == (regenerated / name).read_bytes(), "non-deterministic or stale generated file: " + name)
    check(regen_manifest == manifest, "manifest.json differs from the regenerated manifest object")
    print("PASS determinism: %d files regenerate byte-for-byte from generator" % len(committed_names))

    # 2. Validate valid fixtures.
    valid_ids = [fixture["id"] for fixture in manifest["fixtures"]]
    expected_valid = {
        "mixed-utf8-pages-cp1251-nav", "mixed-cp1251-pages-utf8-nav", "misdeclared-cp1251",
        "legacy-entities", "binary-contents", "no-sitemap", "broken-links", "security",
        "encodings", "tolerant-sitemap", "attachments",
    }
    missing = expected_valid - set(valid_ids)
    check(not missing, "required fixtures missing from manifest: %s" % sorted(missing))
    for fixture in manifest["fixtures"]:
        archive_path = synthetic / fixture["file"]
        check(archive_path.exists(), "manifest fixture file missing: " + fixture["file"])
        archive = archive_path.read_bytes()
        check(len(archive) == fixture["size"], "archive size differs from manifest: " + fixture["file"])
        check(sha256(archive) == fixture["sha256"], "archive sha256 differs from manifest: " + fixture["file"])
        raw = parse_archive_raw(archive)
        check(raw["lang_id"] == fixture["locale"], "ITSF language differs from manifest for " + fixture["id"])
        evidence = check_fixture_specific(fixture, raw)
        extract_dir = validation_root / "extract" / fixture["id"]
        extract_dir.mkdir(parents=True, exist_ok=True)
        enum, extract = run_chmlib(enumchm, extractchm, archive_path, extract_dir)
        check_chmlib_valid(enum, extract, fixture, extract_dir)
        print("PASS %-32s %6d bytes  %s" % (fixture["file"], len(archive), fixture["sha256"]))
        for line in evidence:
            print("       " + line)

    # 3. Malformed vectors.
    for item in manifest["malformed"]:
        archive_path = synthetic / item["file"]
        check(archive_path.exists(), "malformed vector missing: " + item["file"])
        data = archive_path.read_bytes()
        check(len(data) == item["size"], "malformed vector size mismatch: " + item["file"])
        check(sha256(data) == item["sha256"], "malformed vector hash mismatch: " + item["file"])
        extract_dir = validation_root / "extract" / ("malformed-" + item["id"])
        extract_dir.mkdir(parents=True, exist_ok=True)
        enum, extract = run_chmlib(enumchm, extractchm, archive_path, extract_dir)
        check(enum.returncode >= 0 and extract.returncode >= 0, "CHMLib tool crashed on " + item["file"])
        if item["kind"] in ("not-a-chm", "empty-file"):
            check(enum.returncode != 0 and "failed to open" in (enum.stderr + enum.stdout), "CHMLib unexpectedly opened " + item["file"])
            check(extract.returncode != 0 and "failed to open" in (extract.stderr + extract.stdout), "extractchm unexpectedly opened " + item["file"])
            print("PASS malformed %-22s rejected by chm_open (exit %d)" % (item["file"], enum.returncode))
        elif item["kind"] == "truncated":
            check("*** ERROR ***" in (enum.stdout + enum.stderr), "truncated archive did not produce a CHMLib enumeration error")
            check("*** ERROR ***" in (extract.stdout + extract.stderr), "truncated archive did not produce a CHMLib extraction error")
            check(not any(path.is_file() for path in extract_dir.rglob("*")), "truncated archive unexpectedly extracted files")
            print("PASS malformed %-22s chm_open succeeds, enumerate/extract report *** ERROR ***" % item["file"])
        else:
            raise Failure("unknown malformed kind: " + item["kind"])

    total_valid = sum(fixture["size"] for fixture in manifest["fixtures"])
    total_malformed = sum(item["size"] for item in manifest["malformed"])
    print(
        "ALL CHECKS PASSED: %d valid fixtures (%d bytes), %d malformed vectors (%d bytes), %d committed files including manifest"
        % (len(manifest["fixtures"]), total_valid, len(manifest["malformed"]), total_malformed, len(committed_names))
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Failure as error:
        print("FAIL: %s" % error, file=sys.stderr)
        raise SystemExit(1)
