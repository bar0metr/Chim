#!/usr/bin/env python3
"""Generate Chim's synthetic CHM fixtures and manifest.json.

Usage (offline, Python 3 standard library only):

    python3 Tests/FixtureTools/generate_fixtures.py
    python3 Tests/FixtureTools/generate_fixtures.py --out Tests/Fixtures/Synthetic

Output is byte-for-byte deterministic. See Tests/Fixtures/README.md for the
fixture descriptions and manifest schema.
"""

from __future__ import annotations

import argparse
import hashlib
import html
import html.entities
import json
import struct
import sys
import zlib
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parent))
from chm_writer import (  # noqa: E402
    DIR_BLOCK,
    FIXED_TIMESTAMP,
    LZX_BLOCK,
    build_chm,
    parse_directory,
)

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUT = REPO_ROOT / "Tests" / "Fixtures" / "Synthetic"

LCID_RU = 0x0419
LCID_EN = 0x0409

CODECS = {
    "utf-8": "utf-8",
    "utf-16le": "utf-16-le",
    "utf-16be": "utf-16-be",
    "windows-1250": "cp1250",
    "windows-1251": "cp1251",
    "windows-1252": "cp1252",
    "windows-1253": "cp1253",
    "windows-1254": "cp1254",
    "windows-1255": "cp1255",
    "windows-1256": "cp1256",
    "windows-1257": "cp1257",
    "windows-1258": "cp1258",
    "koi8-r": "koi8_r",
    "koi8-u": "koi8_u",
    "ibm866": "cp866",
    "iso-8859-1": "iso-8859-1",
    "iso-8859-5": "iso8859-5",
    "shift_jis": "shift_jis",
    "gb18030": "gb18030",
    "big5": "big5",
    "euc-kr": "euc_kr",
}

BOMS = {
    "utf-8": b"\xef\xbb\xbf",
    "utf-16le": b"\xff\xfe",
    "utf-16be": b"\xfe\xff",
}

# A 1x1 transparent PNG (67 bytes), used as a small binary asset.
TINY_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
    "0000000d49444154789c63600000000200014705a2c60000000049454e44ae426082"
)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def encode(text: str, encoding_id: str) -> bytes:
    return text.encode(CODECS[encoding_id])


# ---------------------------------------------------------------------------
# #SYSTEM, #IDXHDR and sitemap HTML


def idxhdr(topic_count: int) -> bytes:
    buf = bytearray(4096)
    buf[0:4] = b"T#SM"
    struct.pack_into("<I", buf, 4, 0)  # checksum/timestamp
    struct.pack_into("<I", buf, 8, 1)
    struct.pack_into("<I", buf, 0x0C, topic_count)
    struct.pack_into("<I", buf, 0x14, 0xFFFFFFFF)  # ImageList: none
    struct.pack_into("<I", buf, 0x1C, 1)  # ImageType: Folder
    for offset in (0x20, 0x24, 0x28, 0x2C, 0x34, 0x3C):
        struct.pack_into("<I", buf, offset, 0xFFFFFFFF)
    struct.pack_into("<I", buf, 0x44, 1)
    return bytes(buf)


def system_blob(
    *,
    lang_id: int,
    title: str,
    default_topic: str,
    hhc: str | None = None,
    hhk: str | None = None,
    binary_toc: bool = False,
    idx: bytes | None = None,
    stem: str | None = None,
) -> bytes:
    entries: list[tuple[int, bytes]] = []
    if hhc is not None:
        entries.append((0, hhc.encode("utf-8") + b"\0"))
    if hhk is not None:
        entries.append((1, hhk.encode("utf-8") + b"\0"))
    entries.append((2, default_topic.encode("utf-8") + b"\0"))
    entries.append((3, title.encode("utf-8") + b"\0"))
    entries.append((4, struct.pack("<IIIIIQII", lang_id, 0, 0, 0, 0, 0, 0, 0)))
    if stem is not None:
        entries.append((6, stem.encode("utf-8") + b"\0"))
    if binary_toc:
        entries.append((11, struct.pack("<I", 0)))
    entries.append((9, b"Chim fixture writer 1.0\0"))
    entries.append((10, struct.pack("<I", FIXED_TIMESTAMP)))
    if idx is not None:
        entries.append((13, idx))
    entries.append((15, struct.pack("<I", 0)))
    # A real /#SYSTEM starts with a format-version DWORD (2 or 3; the pinned
    # reference uses 3), followed by WORD code, WORD length, payload records.
    out = bytearray(struct.pack("<I", 3))
    for code, payload in entries:
        out += struct.pack("<HH", code, len(payload)) + payload
    return bytes(out)


def sitemap_document(
    nodes: list[dict],
    *,
    charset: str | None = None,
    tolerant: bool = False,
    raw_values: bool = False,
) -> str:
    out: list[str] = [
        '<!DOCTYPE HTML PUBLIC "-//IETF//DTD HTML//EN">',
        "<HTML><HEAD>",
    ]
    if charset:
        out.append(
            '<meta http-equiv="Content-Type" content="text/html; charset=%s">' % charset
        )
    out += ["<!-- Sitemap 1.0 -->", "</HEAD><BODY>"]
    counter = [0]

    def value(text: str) -> str:
        return text if raw_values else html.escape(text, quote=True)

    def emit(items: list[dict], depth: int) -> None:
        if tolerant:
            out.append("<ul>" if depth % 2 else "<UL>")
        else:
            out.append("<UL>")
        for node in items:
            i = counter[0]
            counter[0] += 1
            low = tolerant and (i % 2 == 0)
            out.append("<li>" if low else "<LI>")
            out.append(
                '<object type="text/sitemap">' if low else '<OBJECT type="text/sitemap">'
            )
            out.append('<param name="Name" value="%s">' % value(node["source"]))
            locals_ = node.get("locals")
            if locals_ is None:
                locals_ = [node["local"]] if node.get("local") is not None else []
            for local in locals_:
                out.append('<param name="Local" value="%s">' % value(local))
            if not (tolerant and i % 3 == 1):
                out.append("</object>" if low else "</OBJECT>")
            children = node.get("children", [])
            if children:
                emit(children, depth + 1)
        out.append("</ul>" if tolerant else "</UL>")

    emit(nodes, 1)
    out.append("</BODY></HTML>\n")
    return "\n".join(out)


def sitemap_bytes(nodes: list[dict], *, encoding: str = "utf-8", **kwargs) -> bytes:
    return sitemap_document(nodes, **kwargs).encode(CODECS.get(encoding, encoding))


def with_source(nodes: list[dict]) -> list[dict]:
    """Copy a logical tree, defaulting each node's authored label to its label."""
    copied = []
    for node in nodes:
        item = dict(node)
        item.setdefault("source", node["label"])
        if "children" in node:
            item["children"] = with_source(node["children"])
        copied.append(item)
    return copied


# ---------------------------------------------------------------------------
# HTML pages


def page_bytes(
    title_html: str | None,
    body_html: str,
    *,
    encoding_id: str = "utf-8",
    charset_label: str | None = None,
    http_equiv: bool = False,
    bom: bool = False,
    lang: str = "ru",
    extra_head: str = "",
) -> bytes:
    head: list[str] = []
    if charset_label is not None:
        if http_equiv:
            head.append(
                '<meta http-equiv="Content-Type" content="text/html; charset=%s">'
                % charset_label
            )
        else:
            head.append('<meta charset="%s">' % charset_label)
    if title_html is not None:
        head.append("<title>%s</title>" % title_html)
    if extra_head:
        head.append(extra_head)
    text = (
        "<!DOCTYPE html>\n"
        '<html lang="%s">\n'
        "<head>\n%s\n</head>\n"
        "<body>\n%s\n</body>\n"
        "</html>\n"
        % (lang, "\n".join(head), body_html)
    )
    data = encode(text, encoding_id)
    if bom:
        data = BOMS[encoding_id] + data
    return data


def article(
    files: dict[str, bytes],
    articles: list[dict],
    path: str,
    data: bytes,
    *,
    title: str | None,
    encoding: str,
    title_source: str | None = None,
    notes: list[str] | None = None,
) -> None:
    files[path.lstrip("/")] = data
    entry = {
        "path": "/" + path.lstrip("/"),
        "title": title,
        "encoding": encoding,
        "sha256": sha256(data),
    }
    if title is None:
        entry["title_source"] = "path"
    if title_source is not None:
        entry["title_source"] = title_source
    if notes:
        entry["notes"] = notes
    articles.append(entry)


def manifest_tree(nodes: list[dict]) -> list[dict]:
    out = []
    for node in nodes:
        if "target" in node:
            target = node["target"]
        elif node.get("local") is not None:
            target = "/" + node["local"].lstrip("/")
        else:
            target = None
        item: dict = {"label": node["label"], "target": target}
        for key in ("raw_local", "resolved", "status", "fragment", "note"):
            if key in node:
                item[key] = node[key]
        item["children"] = manifest_tree(node.get("children", []))
        out.append(item)
    return out


def manifest_keywords(keywords: list[dict]) -> list[dict]:
    out = []
    for keyword in keywords:
        item = {"label": keyword["label"]}
        for key in ("targets", "raw_locals", "statuses", "note"):
            if key in keyword:
                item[key] = keyword[key]
        out.append(item)
    return out


# ---------------------------------------------------------------------------
# Binary TOC (#TOCIDX / #TOPICS / #STRINGS / #URLTBL / #URLSTR)


def build_binary_toc(nodes: list[dict], *, encoding_id: str) -> dict[str, bytes | int]:
    """Build the chmspec 5.3.7-5.3.10 binary TOC tables.

    Layout follows the records produced by real HTML Help compilers: a 4096
    byte #TOCIDX header, breadth-first 20/28-byte entry-info records, a DWORD
    list of #TOPICS indices, and 16-byte TTocEntry records.
    """
    strings = bytearray(b"\0")
    string_offsets: dict[str, int] = {}

    def add_string(text: str) -> int:
        if text in string_offsets:
            return string_offsets[text]
        pos = len(strings)
        next_block = (pos & ~0xFFF) + 0x1000
        payload = encode(text, encoding_id) + b"\0"
        if pos + len(payload) > next_block:
            strings.extend(b"\0" * (next_block - pos))
            pos = next_block
        strings.extend(payload)
        string_offsets[text] = pos
        return pos

    urlstr = bytearray(b"\0")
    url_offsets: dict[str, int] = {}

    def add_url(local: str) -> int:
        url = local.lstrip("/")
        if url in url_offsets:
            return url_offsets[url]
        pos = len(urlstr)
        if pos % 0x4000 == 0:
            urlstr.append(0)
            pos += 1
        urlstr.extend(struct.pack("<II", 0, 0))
        urlstr.extend(url.encode("utf-8") + b"\0")
        url_offsets[url] = pos
        return pos

    order: list[tuple[dict, dict | None]] = []
    current: list[tuple[dict, dict | None]] = [(node, None) for node in nodes]
    while current:
        following: list[tuple[dict, dict | None]] = []
        for node, parent in current:
            order.append((node, parent))
            for child in node.get("children", []):
                following.append((child, node))
        current = following

    urltbl = bytearray()
    local_nodes: list[dict] = []
    for index, (node, parent) in enumerate(order):
        node["_entry_index"] = index
        node["_title_offset"] = add_string(node["label"])
        if parent is not None:
            node["_parent"] = parent
        if node.get("local") is not None:
            topic_index = len(local_nodes)
            local_nodes.append(node)
            node["_topic_index"] = topic_index
            urlstr_offset = add_url(node["local"])
            if urltbl and (len(urltbl) & 0xFFC) == 0xFFC:
                urltbl.extend(b"\0\0\0\0")
            node["_url_tbl_offset"] = len(urltbl)
            urltbl.extend(struct.pack("<III", 0, topic_index, urlstr_offset))

    cursor = 4096
    for node, _parent in order:
        node["_info_offset"] = cursor
        cursor += 28 if node.get("children") else 20
    info_end = cursor
    topics_offset = info_end
    entries_offset = topics_offset + 4 * len(local_nodes)

    info = bytearray()
    for node, parent in order:
        siblings = nodes if parent is None else parent["children"]
        position = siblings.index(node)
        next_offset = (
            siblings[position + 1]["_info_offset"]
            if position + 1 < len(siblings)
            else 0
        )
        flags = (4 if node.get("children") else 0) | (
            8 if node.get("local") is not None else 0
        )
        index_field = (
            node["_topic_index"] if flags & 8 else node["_title_offset"]
        )
        record = bytearray(
            struct.pack(
                "<HHIII",
                0,
                node["_entry_index"],
                flags,
                index_field,
                parent["_info_offset"] if parent is not None else 0,
            )
        )
        record += struct.pack("<I", next_offset)
        if flags & 4:
            record += struct.pack("<II", node["children"][0]["_info_offset"], 0)
        if len(record) != (28 if flags & 4 else 20):
            raise AssertionError("TOCIDX entry size mismatch")
        info += record
    if len(info) != info_end - 4096:
        raise AssertionError("TOCIDX entry-info size mismatch")

    topics = bytearray()
    for node in local_nodes:
        topics += struct.pack(
            "<IIIHH",
            node["_info_offset"],  # offset into the #TOCIDX tree
            node["_title_offset"],  # offset into #STRINGS
            node["_url_tbl_offset"],  # offset into #URLTBL
            6,  # in contents
            0,
        )

    topic_offsets = b"".join(
        struct.pack("<I", node["_topic_index"]) for node in local_nodes
    )

    toc_entries = bytearray()
    for position, node in enumerate(local_nodes):
        toc_entries += struct.pack(
            "<IIII",
            node["_info_offset"],
            666 + node["_entry_index"],
            4 * position,
            node["_topic_index"],
        )

    header = (
        struct.pack("<IIII", 4096, entries_offset, len(local_nodes), topics_offset)
        + bytes(4096 - 16)
    )
    tocidx = bytes(header + info + topic_offsets + toc_entries)
    return {
        "tocidx": tocidx,
        "topics": bytes(topics),
        "strings": bytes(strings),
        "urltbl": bytes(urltbl),
        "urlstr": bytes(urlstr),
        "topic_count": len(local_nodes),
        "entry_info_count": len(order),
        "root_offset": 4096,
    }


# ---------------------------------------------------------------------------
# Fixture builders


def finish_fixture(
    fixture_id: str,
    files: dict[str, bytes],
    *,
    lang_id: int,
    title: str,
    default_topic: str,
    purpose: str,
    acceptance: list[str],
    page_encoding: str,
    navigation: dict,
    tree: list[dict] | None,
    keywords: list[dict] | None,
    articles: list[dict],
    notes: list[str] | None = None,
    extra: dict | None = None,
) -> tuple[bytes, dict]:
    archive = build_chm(files, lang_id=lang_id)
    entries = parse_directory(archive)
    members = []
    for path, space, start, length in entries:
        if path.startswith("::") or path == "/" or path.endswith("/"):
            continue
        members.append(
            {
                "path": path,
                "kind": "special" if path.startswith("/#") else "normal",
                "size": length,
                "sha256": sha256(files[path.lstrip("/")]),
            }
        )
    members.sort(key=lambda item: item["path"].encode("utf-8"))
    meta_entries = [
        {"path": path, "size": length}
        for path, space, start, length in entries
        if path.startswith("::") and not path.endswith("/")
    ]
    directories = [path for path, *_ in entries if path.endswith("/")]
    manifest = {
        "id": fixture_id,
        "file": fixture_id + ".chm",
        "size": len(archive),
        "sha256": sha256(archive),
        "purpose": purpose,
        "acceptance": acceptance,
        "valid": True,
        "locale": lang_id,
        "locale_hex": "0x%04X" % lang_id,
        "title": title,
        "default_topic": default_topic,
        "page_encoding": page_encoding,
        "navigation": navigation,
        "tree": manifest_tree(tree) if tree is not None else None,
        "keywords": manifest_keywords(keywords) if keywords is not None else None,
        "articles": articles,
        "members": members,
        "meta_entries": meta_entries,
        "directory_entries": directories,
    }
    if notes:
        manifest["notes"] = notes
    if extra:
        manifest.update(extra)
    return archive, manifest


# -- 1 / 2: mixed pages and navigation encodings -----------------------------


MIXED_TREE = [
    {
        "label": "Обзор книги",
        "local": None,
        "children": [
            {"label": "Введение", "local": "intro.html"},
            {"label": "Обзор возможностей", "local": "features.html"},
        ],
    },
    {
        "label": "Дополнительно",
        "local": None,
        "children": [
            {"label": "Поиск по книге", "local": "search.html"},
            {"label": "Справка", "local": "help.html"},
        ],
    },
]

MIXED_KEYWORDS = [
    {"label": "кодировка", "locals": ["intro.html", "features.html"]},
    {"label": "поиск", "locals": ["search.html"]},
    {"label": "справка", "locals": ["help.html"]},
]


def mixed_pages(*, page_encoding: str) -> tuple[dict[str, bytes], list[dict]]:
    """Four article pages shared by both mixed-encoding fixtures."""
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    charset = "utf-8" if page_encoding == "utf-8" else "windows-1251"

    def add(path: str, title: str, heading: str, paragraphs: list[str], *, http_equiv: bool = False) -> None:
        body = "<h1>%s</h1>\n%s" % (
            html.escape(heading),
            "\n".join("<p>%s</p>" % html.escape(p) for p in paragraphs),
        )
        data = page_bytes(
            html.escape(title),
            body,
            encoding_id=page_encoding,
            charset_label=charset,
            http_equiv=http_equiv,
        )
        article(files, articles, path, data, title=title, encoding=page_encoding)

    add(
        "intro.html",
        "Введение",
        "Введение",
        [
            "Добро пожаловать в демонстрационную книгу Chim. Эта страница помогает проверить просмотрщик CHM.",
            "Кодировка страницы — %s, а оглавление хранится в файле toc.hhc." % charset,
        ],
    )
    add(
        "features.html",
        "Обзор возможностей",
        "Обзор возможностей",
        [
            "Книга умеет показывать оглавление, указатель и текст статей.",
            "Здесь встречаются слова кодировка, навигация и поиск.",
        ],
        http_equiv=True,
    )
    add(
        "search.html",
        "Поиск по книге",
        "Поиск по книге",
        ["Полнотекстовый поиск ищет слова в заголовках и тексте статей."],
    )
    add(
        "help.html",
        "Справка",
        "Справка",
        ["Короткая справка для проверки переключения тем.", "Слово справка встречается в указателе."],
    )
    files["assets/style.css"] = (
        "body { font-family: sans-serif; color: #1d2733; }\n"
        "h1 { font-size: 1.6rem; }\n"
    ).encode("ascii")
    files["assets/pixel.png"] = TINY_PNG
    return files, articles


def fixture_mixed_pages_nav(encoding_id: str, fixture_id: str) -> tuple[bytes, dict]:
    page_encoding = encoding_id
    nav_encoding = "windows-1251" if encoding_id == "utf-8" else "utf-8"
    files, articles = mixed_pages(page_encoding=page_encoding)
    tree = with_source(MIXED_TREE)
    toc = sitemap_bytes(tree, encoding=nav_encoding)
    index = sitemap_bytes(tree, encoding=nav_encoding)  # placeholder replaced below
    # Keywords are a flat list of OBJECTs; one keyword may carry several Locals.
    keyword_objects = []
    for keyword in MIXED_KEYWORDS:
        keyword_objects.append(
            {
                "label": keyword["label"],
                "source": keyword["label"],
                "locals": keyword["locals"],
            }
        )
    index = sitemap_bytes(keyword_objects, encoding=nav_encoding)
    files["toc.hhc"] = toc
    files["index.hhk"] = index
    idx = idxhdr(topic_count=5)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim mixed encodings fixture",
        default_topic="intro.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem=fixture_id,
    )
    if encoding_id == "utf-8":
        purpose = (
            "ENC-02: UTF-8 article HTML and raw CP1251 HHC/HHK navigation; forcing UTF-8 "
            "for Document and Windows-1251 for Contents & Index must give the expected tree/index."
        )
        notes = [
            "HHC/HHK contain raw CP1251 bytes with no charset declaration; labels are not entity-encoded.",
            "All four article pages and asset names are ASCII paths; pages declare UTF-8 via meta charset.",
            "HHK keyword 'кодировка' has two Local params (intro.html, features.html) in one OBJECT.",
        ]
    else:
        purpose = (
            "ENC-02 reverse: CP1251 article HTML and raw UTF-8 HHC/HHK navigation; forcing "
            "Windows-1251 for Document and UTF-8 for Contents & Index must give the expected tree/index."
        )
        notes = [
            "HHC/HHK contain raw UTF-8 bytes with no charset declaration; labels are not entity-encoded.",
            "All four article pages declare windows-1251 (two use meta charset, two use http-equiv).",
            "HHK keyword 'кодировка' has two Local params (intro.html, features.html) in one OBJECT.",
        ]
    keywords = [
        {
            "label": keyword["label"],
            "targets": ["/" + local for local in keyword["locals"]],
        }
        for keyword in MIXED_KEYWORDS
    ]
    navigation = {
        "toc_file": "toc.hhc",
        "index_file": "index.hhk",
        "encoding": nav_encoding,
        "charset_declared": False,
        "binary": False,
        "style": "text sitemap HTML",
    }
    extra = {
        "suggested_manual": {"document": encoding_id, "navigation": nav_encoding},
        "auto_expected": {
            "document": encoding_id,
            "navigation": nav_encoding,
            "note": "Pages carry a supported in-band declaration; navigation has none, so strict UTF-8 sniffing (reverse fixture) or UTF-8 rejection plus the 0x0419 locale (first fixture) resolves it.",
        },
    }
    return finish_fixture(
        fixture_id,
        files,
        lang_id=LCID_RU,
        title="Chim mixed encodings fixture",
        default_topic="intro.html",
        purpose=purpose,
        acceptance=["ENC-02"],
        page_encoding=page_encoding,
        navigation=navigation,
        tree=tree,
        keywords=keywords,
        articles=articles,
        notes=notes,
        extra=extra,
    )


# -- 3: misdeclared-cp1251 ---------------------------------------------------


def build_misdeclared() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    tree = with_source(
        [
            {
                "label": "Содержание",
                "local": None,
                "children": [
                    {"label": "Введение", "local": "intro.html"},
                    {"label": "Подробности", "local": "details.html"},
                ],
            },
            {
                "label": "Проверка",
                "local": None,
                "children": [{"label": "Итоги", "local": "results.html"}],
            },
        ]
    )
    keywords_src = [
        {"label": "кодировка", "source": "кодировка", "locals": ["intro.html", "details.html"]},
        {"label": "итоги", "source": "итоги", "locals": ["results.html"]},
    ]
    pages = [
        (
            "intro.html",
            "Введение",
            "Введение",
            [
                "Страница набрана в кодировке Windows-1251, но объявляет Windows-1252.",
                "Слово кодировка встречается здесь и на странице подробностей.",
            ],
        ),
        (
            "details.html",
            "Подробности",
            "Подробности",
            [
                "Если раскрыть оглавление в неверной кодировке, русские буквы превращаются в мусор.",
                "Принудительный выбор Windows-1251 должен исправить и страницы, и унаследованные подписи.",
            ],
        ),
        (
            "results.html",
            "Итоги",
            "Итоги",
            ["Сброс настроек кодировки возвращает автоматическое определение по исходным байтам."],
        ),
    ]
    for path, title, heading, paragraphs in pages:
        body = "<h1>%s</h1>\n%s" % (
            html.escape(heading),
            "\n".join("<p>%s</p>" % html.escape(p) for p in paragraphs),
        )
        data = page_bytes(
            html.escape(title),
            body,
            encoding_id="windows-1251",
            charset_label="windows-1252",
            http_equiv=True,
        )
        article(files, articles, path, data, title=title, encoding="windows-1251")
    files["toc.hhc"] = sitemap_bytes(tree, encoding="windows-1251")
    files["index.hhk"] = sitemap_bytes(keywords_src, encoding="windows-1251")
    idx = idxhdr(topic_count=4)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim misdeclared CP1251 fixture",
        default_topic="intro.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="misdeclared-cp1251",
    )
    keywords = [
        {"label": "кодировка", "targets": ["/intro.html", "/details.html"]},
        {"label": "итоги", "targets": ["/results.html"]},
    ]
    navigation = {
        "toc_file": "toc.hhc",
        "index_file": "index.hhk",
        "encoding": "windows-1251",
        "charset_declared": False,
        "binary": False,
        "style": "text sitemap HTML",
    }
    extra = {
        "suggested_manual": {"document": "windows-1251", "navigation": "windows-1251"},
        "auto_expected": {
            "document": "windows-1252",
            "navigation": "windows-1251",
            "note": (
                "Both controls Automatic: pages carry a supported in-band windows-1252 "
                "declaration over CP1251 bytes, so the declaration decodes them as mojibake "
                "unless the detector's corruption heuristic overrides it. Navigation has no "
                "declaration and resolves to Windows-1251 from byte evidence and locale 0x0419, "
                "so the effective state can be Mixed. Reset must return to this fresh-open "
                "automatic state and clear both overrides."
            ),
            "effective_can_be_mixed": True,
        },
        "page_declared_encoding": "windows-1252",
        "page_actual_encoding": "windows-1251",
        "hints": ["locale 0x0419", "raw CP1251 HHC/HHK without charset declaration"],
    }
    return finish_fixture(
        "misdeclared-cp1251",
        files,
        lang_id=LCID_RU,
        title="Chim misdeclared CP1251 fixture",
        default_topic="intro.html",
        purpose=(
            "ENC-03: CP1251 pages wrongly declare windows-1252. Forcing Windows-1251 for "
            "Document must refresh pages and inherited navigation labels; reopening retains "
            "the override; Reset returns to automatic detection from original bytes."
        ),
        acceptance=["ENC-03"],
        page_encoding="windows-1251",
        navigation=navigation,
        tree=tree,
        keywords=keywords,
        articles=articles,
        notes=[
            "Every article is CP1251 bytes with <meta http-equiv=... charset=windows-1252>.",
            "HHC/HHK are raw CP1251 without a charset declaration, so the Automatic navigation control inherits a manual Document choice.",
            "Page titles and labels match, which is corroborating evidence for a corruption override.",
        ],
        extra=extra,
    )


# -- 4: legacy-entities ------------------------------------------------------


def legacy_entities(text: str) -> str:
    """Encode Russian text as ASCII HTML entities through Windows-1252 inverse bytes.

    Each CP1251 byte is decoded as Windows-1252 and replaced with its named HTML
    entity. Ordinary Unicode expansion of the result is mojibake; expanding once
    and reinterpreting the resulting U+00A0..U+00FF code points as CP1251 bytes
    recovers the original text.
    """
    out = []
    for byte in text.encode("cp1251"):
        if byte < 0x80:
            char = chr(byte)
            if char in '&<>"':
                raise ValueError("ASCII markup character in legacy label")
            out.append(char)
        else:
            char = bytes([byte]).decode("cp1252")
            name = html.entities.codepoint2name.get(ord(char))
            if name is None:
                raise ValueError("no named entity for byte 0x%02X" % byte)
            out.append("&%s;" % name)
    return "".join(out)


REQUIRED_LEGACY_SEQUENCE = "&Icirc;&aacute;&ccedil;&icirc;&eth;"
MIXED_LEGACY_SEQUENCE = (
    "&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml; Pro-"
    "&acirc;&aring;&eth;&ntilde;&egrave;&egrave;"
)


def build_legacy_entities() -> tuple[bytes, dict]:
    assert legacy_entities("Обзор") == REQUIRED_LEGACY_SEQUENCE
    assert legacy_entities("Отличия Pro-версии") == MIXED_LEGACY_SEQUENCE

    files: dict[str, bytes] = {}
    articles: list[dict] = []

    def cp_page(
        path: str,
        title_source: str,
        title_expected: str,
        heading_source: str,
        paragraphs: list[str],
    ) -> None:
        body = "<h1>%s</h1>\n%s" % (
            heading_source,
            "\n".join("<p>%s</p>" % html.escape(p) for p in paragraphs),
        )
        data = page_bytes(
            title_source,
            body,
            encoding_id="windows-1251",
            charset_label="windows-1251",
        )
        article(
            files,
            articles,
            path,
            data,
            title=title_expected,
            encoding="windows-1251",
            title_source="html-entity",
        )

    cp_page("intro.html", "Введение", "Введение", "Введение", ["Введение в книгу. Рядом есть раздел «Обзор»."])
    cp_page("pro.html", "Отличия Pro-версии", "Отличия Pro-версии", "Отличия Pro-версии", ["Отличия редакции Pro от бесплатной версии."])
    cp_page("features.html", "Возможности", "Возможности", "Возможности", ["Возможности просмотрщика."])
    cp_page("overview.html", "Обзор", "Обзор", "Обзор", ["Обзор книги."])
    cp_page(
        "decimal.html",
        "Обзор &mdash; decimal",
        "Обзор — decimal",
        "Обзор &mdash; decimal",
        ["Подпись получена из десятичных ссылок на байты."],
    )
    cp_page(
        "hex.html",
        "Обзор &ndash; hex",
        "Обзор – hex",
        "Обзор &ndash; hex",
        ["Подпись получена из шестнадцатеричных ссылок на байты."],
    )
    cp_page("unicode.html", "Обзор Unicode", "Обзор Unicode", "Обзор Unicode", ["Эти ссылки задают кодовые точки Unicode, а не байты."])
    cp_page("cafe.html", "Caf&eacute;", "Café", "Caf&eacute;", ["Настоящее французское слово с буквой e-acute."])
    cp_page("francais.html", "Fran&ccedil;ais", "Français", "Fran&ccedil;ais", ["Настоящее французское слово с буквой c-cedilla."])
    cp_page("amp.html", "A &amp; B", "A & B", "A &amp; B", ["Амперсанд записан обычной сущностью."])
    cp_page("plain.html", "Plain &lt;ASCII&gt;", "Plain <ASCII>", "Plain &lt;ASCII&gt;", ["Обычные угловые скобки."])

    tree_src = with_source(
        [
            {
                "label": "Обзор",
                "source": REQUIRED_LEGACY_SEQUENCE,
                "local": None,
                "children": [
                    {"label": "Введение", "source": legacy_entities("Введение"), "local": "intro.html"},
                    {"label": "Отличия Pro-версии", "source": MIXED_LEGACY_SEQUENCE, "local": "pro.html"},
                    {"label": "Возможности", "source": legacy_entities("Возможности"), "local": "features.html"},
                ],
            },
            {
                "label": "«Testing»",
                "source": "&laquo;Testing&raquo;",
                "local": None,
                "children": [
                    {
                        "label": "Обзор — decimal",
                        "source": "&#206;&#225;&#231;&#238;&#240; &mdash; decimal",
                        "local": "decimal.html",
                    },
                    {
                        "label": "Обзор – hex",
                        "source": "&#xCE;&#xE1;&#xE7;&#xEE;&#xF0; &ndash; hex",
                        "local": "hex.html",
                    },
                    {
                        "label": "Обзор Unicode",
                        "source": "&#1054;&#1073;&#1079;&#1086;&#1088; Unicode",
                        "local": "unicode.html",
                    },
                    {"label": "Café", "source": "Caf&eacute;", "local": "cafe.html"},
                    {"label": "Français", "source": "Fran&ccedil;ais", "local": "francais.html"},
                    {"label": "A & B", "source": "A &amp; B", "local": "amp.html"},
                    {"label": "Plain <ASCII>", "source": "Plain &lt;ASCII&gt;", "local": "plain.html"},
                ],
            },
            {
                "label": "Repeat",
                "source": "Repeat",
                "local": None,
                "children": [
                    {"label": "Обзор", "source": REQUIRED_LEGACY_SEQUENCE, "local": "overview.html"},
                    {"label": "Обзор", "source": REQUIRED_LEGACY_SEQUENCE, "local": "overview.html"},
                ],
            },
        ]
    )
    keyword_src = [
        {
            "label": "Обзор",
            "source": REQUIRED_LEGACY_SEQUENCE,
            "locals": ["overview.html", "intro.html"],
        },
        {"label": "кодировка", "source": legacy_entities("кодировка"), "locals": ["intro.html", "features.html"]},
        {"label": "Café", "source": "Caf&eacute;", "locals": ["cafe.html"]},
        {"label": "A & B", "source": "A &amp; B", "locals": ["amp.html"]},
        {"label": "Повтор", "source": legacy_entities("Повтор"), "locals": ["overview.html", "pro.html"]},
    ]
    files["toc.hhc"] = sitemap_bytes(tree_src, encoding="ascii", raw_values=True)
    files["index.hhk"] = sitemap_bytes(keyword_src, encoding="ascii", raw_values=True)
    idx = idxhdr(topic_count=13)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim legacy entities fixture",
        default_topic="intro.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="legacy-entities",
    )
    tree = manifest_tree(tree_src)
    keywords = []
    for keyword in keyword_src:
        keywords.append(
            {
                "label": keyword["label"],
                "targets": ["/" + local for local in keyword["locals"]],
            }
        )
    navigation = {
        "toc_file": "toc.hhc",
        "index_file": "index.hhk",
        "encoding": "windows-1251",
        "charset_declared": False,
        "binary": False,
        "style": "text sitemap HTML with legacy ASCII entities",
        "raw_ascii": True,
    }
    extra = {
        "legacy_entities": {
            "required_sequence": REQUIRED_LEGACY_SEQUENCE,
            "required_sequence_decoded": "Обзор",
            "mixed_sequence": MIXED_LEGACY_SEQUENCE,
            "mixed_sequence_decoded": "Отличия Pro-версии",
            "ordinary_expansion_of_required": "Îáçîð",
            "ordinary_expansion_of_mixed": "Îòëè÷èÿ Pro-âåðñèè",
            "byte_reinterpretation_encoding": "windows-1251",
        },
        "suggested_manual": {"document": "windows-1251", "navigation": "windows-1251"},
        "auto_expected": {
            "document": "windows-1251",
            "navigation": "windows-1251",
            "note": "Pages declare windows-1251; HHC/HHK are raw ASCII entity text resolved with locale 0x0419 and matching topic titles (e.g. Обзор).",
        },
    }
    return finish_fixture(
        "legacy-entities",
        files,
        lang_id=LCID_RU,
        title="Chim legacy entities fixture",
        default_topic="intro.html",
        purpose=(
            "ENC-01: raw ASCII HHC/HHK labels encode Cyrillic as Windows-1252 "
            "inverse named entities, including decimal/hex byte references, numeric Unicode "
            "references, genuine accented text, duplicate labels/targets and multi-target keywords."
        ),
        acceptance=["ENC-01", "ENC-02"],
        page_encoding="windows-1251",
        navigation=navigation,
        tree=tree,
        keywords=keywords,
        articles=articles,
        notes=[
            "HHC/HHK files are pure ASCII with no charset declaration; labels are HTML entity runs.",
            "Expected labels are the recovered CP1251 text, except genuine accents/Unicode numeric refs which stay ordinary Unicode.",
            "The Repeat group repeats the leaf 'Обзор' -> overview.html twice; the 'Обзор' group and that leaf share a label.",
            "HHK 'кодировка' and 'Повтор' each carry two distinct Locals in one OBJECT; TOC Repeat duplicates a label and target.",
        ],
        extra=extra,
    )


# -- 5: binary-contents ------------------------------------------------------


def build_binary_contents() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    page_specs = [
        ("intro.html", "Введение", "Введение", "Введение в книгу. Материал хранится только в двоичном оглавлении."),
        ("features.html", "Возможности", "Возможности", "Возможности программы: навигация, поиск и просмотр."),
        ("overview.html", "Обзор", "Обзор", "Краткий обзор книги."),
        ("pro.html", "Отличия Pro-версии", "Отличия Pro-версии", "Отличия редакции Pro."),
        ("basics.html", "Основы", "Основы", "Основы работы с программой."),
    ]
    for path, title, heading, text in page_specs:
        body = "<h1>%s</h1>\n<p>%s</p>" % (html.escape(heading), html.escape(text))
        data = page_bytes(
            html.escape(title),
            body,
            encoding_id="windows-1251",
            charset_label="windows-1251",
        )
        article(files, articles, path, data, title=title, encoding="windows-1251")

    tree = [
        {
            "label": "Содержание",
            "local": None,
            "children": [
                {"label": "Введение", "local": "intro.html"},
                {"label": "Введение", "local": "intro.html"},
                {
                    "label": "Дополнительно",
                    "local": None,
                    "children": [
                        {"label": "Возможности", "local": "features.html"},
                        {"label": "Обзор", "local": "overview.html"},
                    ],
                },
                {
                    "label": "Отличия Pro-версии",
                    "local": "pro.html",
                    "children": [{"label": "Основы", "local": "basics.html"}],
                },
            ],
        },
        {"label": "Обзор", "local": "overview.html"},
    ]
    tables = build_binary_toc(tree, encoding_id="windows-1251")
    files["#TOCIDX"] = tables["tocidx"]
    files["#TOPICS"] = tables["topics"]
    files["#STRINGS"] = tables["strings"]
    files["#URLTBL"] = tables["urltbl"]
    files["#URLSTR"] = tables["urlstr"]
    idx = idxhdr(topic_count=int(tables["topic_count"]))
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim binary contents fixture",
        default_topic="intro.html",
        binary_toc=True,
        idx=idx,
        stem="binary-contents",
    )
    for key in ("tocidx", "topics", "strings", "urltbl", "urlstr"):
        files["#" + key.upper()] = tables[key]
    keywords: list[dict] = []
    navigation = {
        "toc_file": None,
        "index_file": None,
        "encoding": "windows-1251",
        "charset_declared": False,
        "binary": True,
        "binary_toc": True,
        "binary_index": False,
        "style": "binary contents (#TOCIDX/#TOPICS/#STRINGS/#URLTBL/#URLSTR); no text HHC/HHK present",
    }
    def flatten_nodes(items: list[dict]) -> list[dict]:
        collected: list[dict] = []
        for item in items:
            collected.append(item)
            collected.extend(flatten_nodes(item.get("children", [])))
        return collected

    node_offsets = []
    for node in flatten_nodes(tree):
        target = node.get("local")
        target_key = target.lstrip("/") if target is not None else "-"
        record = {
            "label": node["label"],
            "byte_offset": node["_info_offset"],
            "entry_index": node["_entry_index"],
            "parser_node_id": "btoc:%d:%s" % (node["_info_offset"], target_key),
            "document_node_id": "binaryContents:btoc:%d:%s" % (node["_info_offset"], target_key),
        }
        if target is not None:
            record["target"] = "/" + target_key
            record["topic_index"] = node["_topic_index"]
        node_offsets.append(record)
    extra = {
        "binary_toc_layout": {
            "root_offset": 4096,
            "entry_info_count": int(tables["entry_info_count"]),
            "topic_count": int(tables["topic_count"]),
            "topic_entry_size": 16,
            "url_table_entry_size": 12,
            "note": "Entry info records: WORD unknown, WORD index, DWORD flags, DWORD topicsIndexOrStringsOffset, DWORD parentOffset, DWORD nextSiblingOffset, optional DWORD firstChildOffset + DWORD unknown. flags 0x04=children, 0x08=has Local; 20 bytes without children, 28 with.",
            "node_offsets": node_offsets,
            "source_position_note": "byte_offset is the absolute offset of the entry-info record inside /#TOCIDX. BinaryNavigationParser reports SourcePosition.binary(byteOffset: byte_offset); BinaryNavigationParser node ids are btoc:<byte_offset>:<local>; ReaderNavigation prefixes the origin, giving binaryContents:btoc:<byte_offset>:<local>. The first 'Введение' leaf is at 4144 and its exact duplicate is at 4164; both resolve to /intro.html. Offsets below depend only on #TOCIDX, not on #SYSTEM size.",
        },
        "suggested_manual": {"document": "windows-1251", "navigation": "windows-1251"},
        "auto_expected": {
            "document": "windows-1251",
            "navigation": "windows-1251",
            "note": "Pages declare windows-1251; binary labels are raw CP1251 and the locale is 0x0419.",
        },
    }
    return finish_fixture(
        "binary-contents",
        files,
        lang_id=LCID_RU,
        title="Chim binary contents fixture",
        default_topic="intro.html",
        purpose=(
            "ENC-05: no HHC/HHK or other text sitemap is present. Contents must come from the "
            "binary #TOCIDX/#TOPICS/#STRINGS/#URLTBL/#URLSTR tables with CP1251 labels, including "
            "a group without Local, duplicate labels/targets and a book that has both Local and children. "
            "No binary keyword index exists, so Index must be hidden."
        ),
        acceptance=["ENC-05"],
        page_encoding="windows-1251",
        navigation=navigation,
        tree=tree,
        keywords=keywords,
        articles=articles,
        notes=[
            "No .hhc/.hhk members exist; /#SYSTEM has no codes 0 or 1.",
            "/#SYSTEM carries code 11 (binary TOC) and /#IDXHDR is the same 4096-byte blob as code 13.",
            "The second 'Введение' leaf duplicates label and target exactly; 'Обзор' also appears at top level.",
            "A binary keyword-index BTree ($WWKeywordLinks/*) is intentionally absent; text HHK fixtures cover multi-target keywords.",
        ],
        extra=extra,
    )


# -- 6: no-sitemap -----------------------------------------------------------


def build_no_sitemap() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    pages = [
        ("index.html", "Главная страница", "Главная страница", ["Добро пожаловать на главную страницу."]),
        ("guide.html", "Руководство", "Руководство", ["Пошаговая инструкция по работе с программой."]),
        ("notes.html", "Заметки", "Заметки", ["Короткие заметки и напоминания."]),
    ]
    for path, title, heading, paragraphs in pages:
        body = "<h1>%s</h1>\n%s" % (
            html.escape(heading),
            "\n".join("<p>%s</p>" % html.escape(p) for p in paragraphs),
        )
        data = page_bytes(
            html.escape(title), body, encoding_id="utf-8", charset_label="utf-8"
        )
        article(files, articles, path, data, title=title, encoding="utf-8")
    no_title = page_bytes(
        None,
        "<h1>Без заголовка</h1>\n<p>У этой статьи нет элемента title, поэтому список должен показать путь.</p>",
        encoding_id="utf-8",
        charset_label="utf-8",
    )
    article(files, articles, "no-title.html", no_title, title=None, encoding="utf-8")
    files["assets/site.css"] = b"body { margin: 1rem; }\n"
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim no sitemap fixture",
        default_topic="index.html",
        stem="no-sitemap",
    )
    extra = {
        "expected_fallback_articles": [
            {"path": "/guide.html", "title": "Руководство", "title_source": "html-title"},
            {"path": "/index.html", "title": "Главная страница", "title_source": "html-title"},
            {"path": "/no-title.html", "title": "/no-title.html", "title_source": "path"},
            {"path": "/notes.html", "title": "Заметки", "title_source": "html-title"},
        ],
        "expect_fallback_notice": True,
        "expect_contents_usable": False,
        "expect_index_hidden": True,
        "fallback_ordering_note": "Order is listed by archive path; any stable order containing these four articles with these titles is acceptable.",
        "auto_expected": {"document": "utf-8", "navigation": None},
    }
    return finish_fixture(
        "no-sitemap",
        files,
        lang_id=LCID_RU,
        title="Chim no sitemap fixture",
        default_topic="index.html",
        purpose=(
            "ENC-05: no HHC, HHK, binary TOC tables or keyword index. The reader must list the "
            "four readable articles (HTML titles, or path for the page without <title>) and show "
            "a small fallback notice; Index is hidden."
        ),
        acceptance=["ENC-05"],
        page_encoding="utf-8",
        navigation={
            "toc_file": None,
            "index_file": None,
            "encoding": None,
            "binary": False,
            "style": "none (fallback article listing)",
        },
        tree=None,
        keywords=[],
        articles=articles,
        notes=[
            "No sitemap-like members exist at all; /#SYSTEM has no codes 0, 1 or 11.",
            "no-title.html deliberately has no <title>; use /no-title.html as its fallback label.",
            "assets/site.css is an asset, not an article.",
        ],
        extra=extra,
    )


# -- 7: broken-links ---------------------------------------------------------


def build_broken_links() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []

    def add_page(path: str, title: str, body: str, *, paragraphs: list[str] | None = None) -> None:
        if paragraphs:
            body += "\n" + "\n".join("<p>%s</p>" % html.escape(p) for p in paragraphs)
        data = page_bytes(
            html.escape(title), body, encoding_id="utf-8", charset_label="utf-8"
        )
        article(files, articles, path, data, title=title, encoding="utf-8")

    add_page(
        "index.html",
        "Главная",
        '<h1 id="top">Главная</h1>\n<h2 id="section-two">Второй раздел</h2>\n<p>Домашняя страница.</p>',
    )
    add_page(
        "guide.html",
        "Руководство",
        '<h1>Руководство</h1>\n<p id="details">Подробности руководства.</p>\n<p>Текст для проверки якорей.</p>',
    )
    add_page(
        "folder with spaces/page one.html",
        "Страница в папке с пробелами",
        "<h1>Страница в папке с пробелами</h1>\n<p>Имя файла содержит пробелы.</p>",
    )
    add_page(
        "folder with spaces/страница.html",
        "Страница с кириллицей в имени",
        "<h1>Страница с кириллицей в имени</h1>\n<p>Имя файла содержит пробелы и кириллицу.</p>",
    )
    add_page(
        "статьи/обзор.html",
        "Обзор в кириллической папке",
        "<h1>Обзор в кириллической папке</h1>\n<p>Папка и файл названы по-русски.</p>",
    )
    files["assets/site.css"] = b"body { line-height: 1.4; }\n"

    nodes: list[dict] = [
        {
            "label": "Домашняя страница",
            "source": "Домашняя страница",
            "local": "index.html",
            "target": "index.html",
            "raw_local": "index.html",
            "resolved": "/index.html",
            "status": "ok",
        },
        {
            "label": "Отсутствующая страница",
            "source": "Отсутствующая страница",
            "local": "missing.html",
            "target": "missing.html",
            "raw_local": "missing.html",
            "resolved": None,
            "status": "missing",
            "note": "Target member does not exist; reader shows a missing-topic error with Back available.",
        },
        {
            "label": "Якорь на главной",
            "source": "Якорь на главной",
            "local": "index.html#section-two",
            "target": "index.html#section-two",
            "raw_local": "index.html#section-two",
            "resolved": "/index.html",
            "fragment": "section-two",
            "status": "ok",
        },
        {
            "label": "Пробелы в пути",
            "source": "Пробелы в пути",
            "local": "folder with spaces/page one.html",
            "target": "folder with spaces/page one.html",
            "raw_local": "folder with spaces/page one.html",
            "resolved": "/folder with spaces/page one.html",
            "status": "ok",
        },
        {
            "label": "Пробелы в пути (%20)",
            "source": "Пробелы в пути (%20)",
            "local": "folder%20with%20spaces/страница.html",
            "target": "folder%20with%20spaces/страница.html",
            "raw_local": "folder%20with%20spaces/страница.html",
            "resolved": "/folder with spaces/страница.html",
            "status": "ok",
            "note": "%20 decodes to a space; the non-ASCII tail is raw UTF-8 in the Local value.",
        },
        {
            "label": "Кириллица в пути",
            "source": "Кириллица в пути",
            "local": "статьи/обзор.html",
            "target": "статьи/обзор.html",
            "raw_local": "статьи/обзор.html",
            "resolved": "/статьи/обзор.html",
            "status": "ok",
        },
        {
            "label": "Кириллица в пути (percent)",
            "source": "Кириллица в пути (percent)",
            "local": "%D1%81%D1%82%D0%B0%D1%82%D1%8C%D0%B8/%D0%BE%D0%B1%D0%B7%D0%BE%D1%80.html",
            "target": "%D1%81%D1%82%D0%B0%D1%82%D1%8C%D0%B8/%D0%BE%D0%B1%D0%B7%D0%BE%D1%80.html",
            "raw_local": "%D1%81%D1%82%D0%B0%D1%82%D1%8C%D0%B8/%D0%BE%D0%B1%D0%B7%D0%BE%D1%80.html",
            "resolved": "/статьи/обзор.html",
            "status": "ok",
            "note": "Percent-encoded UTF-8 path decodes to the same member as the raw Cyrillic Local.",
        },
        {
            "label": "Обратные слэши",
            "source": "Обратные слэши",
            "local": "folder with spaces\\page one.html",
            "target": "folder with spaces\\page one.html",
            "raw_local": "folder with spaces\\page one.html",
            "resolved": "/folder with spaces/page one.html",
            "status": "ok",
            "note": "Backslash separators normalize to forward slashes inside the archive namespace.",
        },
        {
            "label": "ms-its ссылка",
            "source": "ms-its ссылка",
            "local": "ms-its:broken-links.chm::/guide.html",
            "target": "ms-its:broken-links.chm::/guide.html",
            "raw_local": "ms-its:broken-links.chm::/guide.html",
            "resolved": "/guide.html",
            "status": "ok",
            "note": "Same-book ms-its link by this archive's file name.",
        },
        {
            "label": "mk:@MSITStore ссылка",
            "source": "mk:@MSITStore ссылка",
            "local": "mk:@MSITStore:broken-links.chm::/guide.html",
            "target": "mk:@MSITStore:broken-links.chm::/guide.html",
            "raw_local": "mk:@MSITStore:broken-links.chm::/guide.html",
            "resolved": "/guide.html",
            "status": "ok",
            "note": "Same-book mk:@MSITStore link by this archive's file name.",
        },
        {
            "label": "Другая книга",
            "source": "Другая книга",
            "local": "ms-its:other-book.chm::/index.html",
            "target": "ms-its:other-book.chm::/index.html",
            "raw_local": "ms-its:other-book.chm::/index.html",
            "resolved": None,
            "status": "blocked-cross-book",
            "note": "Implicit cross-book open must be blocked.",
        },
        {
            "label": "Регистр букв",
            "source": "Регистр букв",
            "local": "GUIDE.HTML",
            "target": "GUIDE.HTML",
            "raw_local": "GUIDE.HTML",
            "resolved": "/guide.html",
            "status": "ok",
            "note": "No exact-case match; case-insensitive lookup resolves to /guide.html.",
        },
        {
            "label": "Якорь в руководстве",
            "source": "Якорь в руководстве",
            "local": "guide.html#details",
            "target": "guide.html#details",
            "raw_local": "guide.html#details",
            "resolved": "/guide.html",
            "fragment": "details",
            "status": "ok",
        },
        {
            "label": "Отсутствующий якорь",
            "source": "Отсутствующий якорь",
            "local": "guide.html#missing-anchor",
            "target": "guide.html#missing-anchor",
            "raw_local": "guide.html#missing-anchor",
            "resolved": "/guide.html",
            "fragment": "missing-anchor",
            "status": "ok-page-missing-anchor",
            "note": "The member loads; the fragment does not exist in the page.",
        },
        {
            "label": "Выход из архива",
            "source": "Выход из архива",
            "local": "../outside.html",
            "target": "../outside.html",
            "raw_local": "../outside.html",
            "resolved": None,
            "status": "rejected-traversal",
            "note": "Traversal above the archive root must be rejected.",
        },
        {
            "label": "Выход из архива (кодированный)",
            "source": "Выход из архива (кодированный)",
            "local": "%2e%2e/outside.html",
            "target": "%2e%2e/outside.html",
            "raw_local": "%2e%2e/outside.html",
            "resolved": None,
            "status": "rejected-traversal",
            "note": "Percent-encoded dot segments must not escape the archive root.",
        },
    ]
    for node in nodes:
        if node["resolved"] is not None:
            assert files.get(node["resolved"].lstrip("/")) is not None, node
    tree_src = [{**node, "children": []} for node in nodes]
    files["toc.hhc"] = sitemap_bytes(tree_src, encoding="utf-8", charset="utf-8")
    keyword_src = [
        {"label": "ссылка", "source": "ссылка", "locals": ["guide.html", "missing.html"]},
        {"label": "пробелы", "source": "пробелы", "locals": ["folder with spaces/page one.html"]},
    ]
    files["index.hhk"] = sitemap_bytes(keyword_src, encoding="utf-8", charset="utf-8")
    idx = idxhdr(topic_count=len(nodes) + 2)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim broken links fixture",
        default_topic="index.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="broken-links",
    )
    keywords = [
        {"label": "ссылка", "targets": ["/guide.html", "missing.html"]},
        {"label": "пробелы", "targets": ["/folder with spaces/page one.html"]},
    ]
    extra = {
        "target_semantics": "For this fixture tree[].target and keywords[].targets hold the authored Local string; tree[].resolved is the canonical member path when one exists.",
        "expected_missing": ["missing.html", "../outside.html", "%2e%2e/outside.html"],
        "expected_blocked_cross_book": ["ms-its:other-book.chm::/index.html"],
        "same_book_name": "broken-links.chm",
        "suggested_manual": {"document": "utf-8", "navigation": "utf-8"},
        "auto_expected": {"document": "utf-8", "navigation": "utf-8"},
    }
    return finish_fixture(
        "broken-links",
        files,
        lang_id=LCID_RU,
        title="Chim broken links fixture",
        default_topic="index.html",
        purpose=(
            "ENC-05: a valid UTF-8 TOC whose Locals cover missing topics, anchors, spaces, percent "
            "escapes, non-ASCII file names, backslashes, same-book ms-its/mk:@MSITStore links, "
            "case-insensitive lookup, cross-book blocking and root traversal rejection."
        ),
        acceptance=["ENC-05", "SAFE-01"],
        page_encoding="utf-8",
        navigation={
            "toc_file": "toc.hhc",
            "index_file": "index.hhk",
            "encoding": "utf-8",
            "charset_declared": True,
            "binary": False,
            "style": "text sitemap HTML",
        },
        tree=tree_src,
        keywords=keywords,
        articles=articles,
        notes=[
            "Members with spaces and Cyrillic names are stored as UTF-8 directory paths.",
            "TOC has 16 leaves (flat list); two of them use percent-encoded versions of existing members.",
            "ms-its:broken-links.chm::/... and mk:@MSITStore:broken-links.chm::/... are same-book links; other-book.chm is not present.",
            "Two traversal entries must be rejected; no outside.html member exists.",
        ],
        extra=extra,
    )


# -- 8: security -------------------------------------------------------------


def build_security() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []

    unsafe_body = """
<h1>Unsafe page</h1>
<p id="intro">This page references remote, host-file and traversal targets. None may load automatically.</p>
<link rel="stylesheet" href="https://remote.example/style.css">
<link rel="stylesheet" href="http://remote.example/plain.css">
<link rel="stylesheet" href="local.css">
<link rel="icon" href="https://remote.example/favicon.ico">
<img src="https://remote.example/img.png" alt="remote https image">
<img src="http://remote.example/pixel.gif" alt="remote http image">
<script src="https://remote.example/script.js"></script>
<script>
  window.location = "https://remote.example/script-redirect";
  fetch("https://remote.example/fetch").catch(function () {});
</script>
<iframe src="https://remote.example/frame.html" title="remote frame"></iframe>
<object data="https://remote.example/object.swf" type="application/x-shockwave-flash"></object>
<video poster="https://remote.example/poster.jpg" src="https://remote.example/video.mp4" controls></video>
<form action="https://remote.example/submit"><button type="submit">Send</button></form>
<img src="../secret.png" alt="parent traversal image">
<img src="../../../../etc/passwd" alt="deep traversal image">
<img src="/../secret.png" alt="root parent image">
<iframe src="../secret.html" title="traversal frame"></iframe>
<p><a id="remote-https" href="https://example.org/">External HTTPS link</a>
<a id="remote-http" href="http://example.org/">External HTTP link</a>
<a id="remote-mailto" href="mailto:someone@example.org">Mail link</a>
<a id="file-etc" href="file:///etc/passwd">Host file /etc/passwd</a>
<a id="file-shared" href="file:///Users/Shared/chim-secret.txt">Host file Users/Shared</a>
<a id="file-localhost" href="file://localhost/etc/passwd">Host file localhost</a>
<a id="traversal-parent" href="../secret.txt">Parent traversal link</a>
<a id="traversal-encoded" href="%2e%2e/secret.txt">Encoded traversal link</a>
<a id="traversal-mixed" href="..%2fsecret.txt">Mixed traversal link</a>
<a id="local-anchor" href="safe.html#bottom">Local safe article link</a></p>
<meta http-equiv="refresh" content="0;url=https://remote.example/meta-redirect">
""".strip()
    unsafe = page_bytes(
        "Unsafe page",
        unsafe_body,
        encoding_id="utf-8",
        charset_label="utf-8",
        lang="en",
    )
    article(files, articles, "unsafe.html", unsafe, title="Unsafe page", encoding="utf-8")

    safe_body = """
<h1>Safe article</h1>
<h2 lang="ru">Безопасная статья</h2>
<p id="intro">This article contains only local resources. Nothing here may contact the network.</p>
<div class="badge">Local badge</div>
<img src="assets/local.png" alt="local image">
<p id="bottom"><a href="safe.html#top">Back to top</a></p>
""".strip()
    safe = page_bytes(
        "Safe article",
        '<a id="top"></a>\n' + safe_body,
        encoding_id="utf-8",
        charset_label="utf-8",
        lang="en",
    )
    article(files, articles, "safe.html", safe, title="Safe article", encoding="utf-8")

    redirect_html = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta http-equiv="refresh" content="0;url=https://remote.example/redirected">
<title>Redirect page</title>
<script>location.replace("https://remote.example/js-redirect");</script>
</head>
<body>
<h1>Redirect page</h1>
<p>This page attempts an automatic remote redirect. <a href="https://remote.example/manual-redirect">Manual remote link</a> and <a href="safe.html">local safe article</a>.</p>
</body>
</html>
"""
    article(
        files,
        articles,
        "redirect.html",
        redirect_html.encode("utf-8"),
        title="Redirect page",
        encoding="utf-8",
    )

    file_redirect_html = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta http-equiv="refresh" content="0;url=file:///etc/passwd">
<title>File redirect page</title>
</head>
<body>
<h1>File redirect page</h1>
<p><a id="file-redirect" href="file:///etc/hosts">Host file link</a></p>
</body>
</html>
"""
    article(
        files,
        articles,
        "file-redirect.html",
        file_redirect_html.encode("utf-8"),
        title="File redirect page",
        encoding="utf-8",
    )

    files["local.css"] = (
        '@import url("https://remote.example/imported.css");\n'
        '@import "http://remote.example/imported2.css";\n'
        '@font-face { font-family: RemoteFont; src: url("https://remote.example/font.woff2"); }\n'
        "body { background-image: url('https://remote.example/bg.png'); color: #223344; }\n"
        ".local-note { border-left: 3px solid #336699; padding-left: 0.5rem; }\n"
    ).encode("utf-8")
    files["safe.css"] = (
        "body { color: #112233; }\n"
        '.badge { background-image: url("assets/local.png"); padding-left: 20px; }\n'
    ).encode("ascii")
    files["assets/local.png"] = TINY_PNG
    files["styles/extra.css"] = (
        '@import url("../local.css");\n'
        '@import url("https://remote.example/extra.css");\n'
        "h1 { letter-spacing: 0.01em; }\n"
    ).encode("utf-8")
    # safe.html does not link local.css; add the local-only stylesheet.
    safe = page_bytes(
        "Safe article",
        '<link rel="stylesheet" href="safe.css">\n<a id="top"></a>\n' + safe_body,
        encoding_id="utf-8",
        charset_label="utf-8",
        lang="en",
    )
    files["safe.html"] = safe
    for entry in articles:
        if entry["path"] == "/safe.html":
            entry["sha256"] = sha256(safe)

    tree = with_source(
        [
            {
                "label": "Security fixture",
                "local": None,
                "children": [
                    {"label": "Unsafe page", "local": "unsafe.html"},
                    {"label": "Safe article", "local": "safe.html"},
                    {"label": "Redirect page", "local": "redirect.html"},
                    {"label": "File redirect page", "local": "file-redirect.html"},
                ],
            }
        ]
    )
    files["toc.hhc"] = sitemap_bytes(tree, encoding="utf-8", charset="utf-8")
    keywords_src = [{"label": "safe", "source": "safe", "locals": ["safe.html"]}]
    files["index.hhk"] = sitemap_bytes(keywords_src, encoding="utf-8", charset="utf-8")
    idx = idxhdr(topic_count=6)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_EN,
        title="Chim security fixture",
        default_topic="unsafe.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="security",
    )
    extra = {
        "security": {
            "remote_hosts": ["remote.example", "example.org"],
            "external_urls": [
                "https://remote.example/style.css",
                "http://remote.example/plain.css",
                "https://remote.example/favicon.ico",
                "https://remote.example/img.png",
                "http://remote.example/pixel.gif",
                "https://remote.example/script.js",
                "https://remote.example/frame.html",
                "https://remote.example/object.swf",
                "https://remote.example/poster.jpg",
                "https://remote.example/video.mp4",
                "https://remote.example/submit",
                "https://remote.example/imported.css",
                "http://remote.example/imported2.css",
                "https://remote.example/font.woff2",
                "https://remote.example/bg.png",
                "https://remote.example/extra.css",
                "https://remote.example/redirected",
                "https://remote.example/js-redirect",
                "https://remote.example/manual-redirect",
                "https://remote.example/meta-redirect",
                "https://remote.example/script-redirect",
                "https://remote.example/fetch",
                "https://example.org/",
                "http://example.org/",
            ],
            "file_urls": [
                "file:///etc/passwd",
                "file:///Users/Shared/chim-secret.txt",
                "file://localhost/etc/passwd",
                "file:///etc/hosts",
            ],
            "traversal_targets": [
                "../secret.png",
                "../../../../etc/passwd",
                "/../secret.png",
                "../secret.html",
                "../secret.txt",
                "%2e%2e/secret.txt",
                "..%2fsecret.txt",
            ],
            "pages": {
                "unsafe": "/unsafe.html",
                "safe": "/safe.html",
                "redirect": "/redirect.html",
                "file_redirect": "/file-redirect.html",
            },
            "remote_css": ["/local.css", "/styles/extra.css"],
            "local_css": ["/safe.css"],
            "local_assets": ["/assets/local.png"],
            "expect_zero_network_requests": True,
            "expect_js_disabled": True,
            "expect_file_urls_blocked": True,
            "expect_traversal_blocked": True,
            "not_representable": [
                "HTTP 3xx redirects of subresources or links (offline archive has no server); meta refresh and script redirects are the archive-level substitutes.",
                "A resource larger than the 64 MiB decoded limit: an uncompressed test vector of that size is impractical in a committed small fixture; cover limits with a generated-in-test archive or unit-level bound checks.",
            ],
        },
        "suggested_manual": {"document": "utf-8", "navigation": "utf-8"},
        "auto_expected": {"document": "utf-8", "navigation": "utf-8"},
    }
    return finish_fixture(
        "security",
        files,
        lang_id=LCID_EN,
        title="Chim security fixture",
        default_topic="unsafe.html",
        purpose=(
            "SAFE-01: offline pages with remote http(s) images, stylesheets, scripts, frames, "
            "media and CSS imports; file:// links; local traversal variants; meta/script redirects; "
            "a separate safe article using only local CSS/PNG; small binary assets."
        ),
        acceptance=["SAFE-01"],
        page_encoding="utf-8",
        navigation={
            "toc_file": "toc.hhc",
            "index_file": "index.hhk",
            "encoding": "utf-8",
            "charset_declared": True,
            "binary": False,
            "style": "text sitemap HTML",
        },
        tree=tree,
        keywords=[{"label": "safe", "targets": ["/safe.html"]}],
        articles=articles,
        notes=[
            "Default topic is unsafe.html, so opening with defaults immediately exercises blocking.",
            "safe.html links only safe.css and assets/local.png; it must render normally with zero network requests.",
            "HTTP 3xx redirects and >64 MiB resources are not representable in this small offline archive; see security.not_representable.",
        ],
        extra=extra,
    )


# -- 9: encodings ------------------------------------------------------------

ENCODING_PAGES = [
    ("utf8.html", "utf-8", True, "UTF-8: Привет, мир! 世界 café"),
    ("utf8-bom.html", "utf-8", False, "BOM: Привет, 世界"),
    ("utf16le.html", "utf-16le", True, "UTF-16LE: Привет, 世界"),
    ("utf16be.html", "utf-16be", True, "UTF-16BE: Привет, 世界"),
    ("windows-1250.html", "windows-1250", True, "Příliš žluťoučký kůň úpěl ďábelské ódy"),
    ("windows-1251.html", "windows-1251", True, "Съешь ещё этих мягких французских булок"),
    ("windows-1252.html", "windows-1252", True, "Café crème, naïve façade, €10"),
    ("windows-1252-punctuation.html", "windows-1252", True, "€ ‚ ƒ „ … † ‡ ˆ ‰ Š ‹ Œ Ž ‘ ’ “ ” • – — ˜ ™ š › œ ž Ÿ"),
    ("windows-1253.html", "windows-1253", True, "Καλημέρα κόσμε"),
    ("windows-1254.html", "windows-1254", True, "Türkçe şğüıöçİ"),
    ("windows-1255.html", "windows-1255", True, "שלום עולם"),
    ("windows-1256.html", "windows-1256", True, "مرحبا بالعالم"),
    ("windows-1257.html", "windows-1257", True, "Latviešu valoda: ā, č, ē, ģ, ī, ķ, ļ, ņ, š, ū, ž"),
    ("windows-1258.html", "windows-1258", True, "Xin chào"),
    ("koi8-r.html", "koi8-r", True, "Привет, мир!"),
    ("koi8-u.html", "koi8-u", True, "Привіт, світ! Їжак"),
    ("ibm866.html", "ibm866", True, "Проверка кодировки"),
    ("iso-8859-1.html", "iso-8859-1", True, "Café naïve résumé ©"),
    ("iso-8859-5.html", "iso-8859-5", True, "Привет, мир!"),
    ("shift_jis.html", "shift_jis", True, "日本語のテキスト、こんにちは世界"),
    ("gb18030.html", "gb18030", True, "中文测试，你好世界"),
    ("big5.html", "big5", True, "繁體中文測試"),
    ("euc-kr.html", "euc-kr", True, "한국어 테스트"),
]


def build_encodings() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    pages_meta: list[dict] = []
    labels = []
    for filename, encoding_id, declared, marker in ENCODING_PAGES:
        is_unicode = encoding_id in ("utf-8", "utf-16le", "utf-16be")
        bom = filename in ("utf8-bom.html", "utf16le.html", "utf16be.html")
        charset_label = encoding_id if (declared or is_unicode) and filename != "utf8-bom.html" else None
        if filename == "utf8-bom.html":
            charset_label = None
        heading = "%s" % encoding_id
        body = (
            '<h1 id="heading">%s</h1>\n<p id="marker">%s</p>\n'
            '<p><a href="index.html">index</a></p>' % (html.escape(heading), html.escape(marker))
        )
        data = page_bytes(
            html.escape(encoding_id),
            body,
            encoding_id=encoding_id,
            charset_label=charset_label,
            bom=bom,
            lang="en",
        )
        # Confirm the marker round-trips through the declared encoding.
        assert marker in data.decode(CODECS[encoding_id])
        article(
            files,
            articles,
            filename,
            data,
            title=encoding_id,
            encoding=encoding_id,
        )
        marker_bytes = encode(marker, encoding_id)
        assert marker_bytes in data
        labels.append({"label": encoding_id + (" (BOM)" if filename == "utf8-bom.html" else ""), "local": filename})
        pages_meta.append(
            {
                "path": "/" + filename,
                "encoding": encoding_id,
                "codec": CODECS[encoding_id],
                "charset_label": charset_label,
                "bom": bom,
                "title": encoding_id,
                "marker": marker,
                "marker_hex": marker_bytes.hex(),
                "sha256": sha256(data),
            }
        )

    index_body = "<h1>Encoding pages</h1>\n<ul>\n%s\n</ul>" % "\n".join(
        '<li><a href="%s">%s</a></li>' % (filename, html.escape(encoding_id))
        for filename, encoding_id, _declared, _marker in ENCODING_PAGES
    )
    index_data = page_bytes(
        "Encoding pages",
        index_body,
        encoding_id="utf-8",
        charset_label="utf-8",
        lang="en",
    )
    article(files, articles, "index.html", index_data, title="Encoding pages", encoding="utf-8")
    tree = with_source(
        [{"label": "Encodings", "local": None, "children": labels}]
    )
    files["toc.hhc"] = sitemap_bytes(tree, encoding="utf-8", charset="utf-8")
    idx = idxhdr(topic_count=len(labels) + 2)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_EN,
        title="Chim encoding pages fixture",
        default_topic="index.html",
        hhc="toc.hhc",
        idx=idx,
        stem="encodings",
    )
    extra = {
        "encoding_pages": pages_meta,
        "raw_vectors": [
            {"encoding": page["encoding"], "text": page["marker"], "bytes_hex": page["marker_hex"]}
            for page in pages_meta
        ],
        "suggested_manual": {"document": None, "navigation": "utf-8"},
        "auto_expected": {
            "document": "per-page declaration or BOM",
            "navigation": "utf-8",
            "note": "Each page declares its encoding or carries a BOM; verify the effective encoding and marker text per encoding_pages[].",
        },
    }
    keywords: list[dict] = []
    return finish_fixture(
        "encodings",
        files,
        lang_id=LCID_EN,
        title="Chim encoding pages fixture",
        default_topic="index.html",
        purpose=(
            "Page encoding coverage: 23 small HTML pages written in every supported encoding "
            "(UTF-8 with/without BOM, UTF-16LE/BE, Windows-1250..1258, KOI8-R/U, IBM866, "
            "ISO-8859-1/5, Shift_JIS, GB18030, Big5, EUC-KR) with known markers and hex vectors."
        ),
        acceptance=["ENC-02", "ENC-05"],
        page_encoding="mixed",
        navigation={
            "toc_file": "toc.hhc",
            "index_file": None,
            "encoding": "utf-8",
            "charset_declared": True,
            "binary": False,
            "style": "text sitemap HTML with ASCII-encoded labels",
        },
        tree=tree,
        keywords=keywords,
        articles=articles,
        notes=[
            "Each encoding page writes the whole HTML document in its encoding; UTF-16 pages and utf8-bom.html carry a BOM.",
            "windows-1252-punctuation.html covers the 0x80..0x9F range that differs from ISO-8859-1.",
            "Raw marker bytes are listed in raw_vectors[] and encoding_pages[].marker_hex for direct decoder tests.",
        ],
        extra=extra,
    )


# -- 9b: tolerant-sitemap (extra) --------------------------------------------


def build_tolerant_sitemap() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    for path, title, text in (
        ("first.html", "First page", "First article."),
        ("second.html", "Second page", "Second article."),
        ("third.html", "Third page", "Third article."),
    ):
        body = "<h1>%s</h1>\n<p>%s</p>" % (html.escape(title), html.escape(text))
        data = page_bytes(
            html.escape(title), body, encoding_id="utf-8", charset_label="utf-8", lang="en"
        )
        article(files, articles, path, data, title=title, encoding="utf-8")
    tree_src = with_source(
        [
            {
                "label": "Group one",
                "local": None,
                "children": [
                    {"label": "First page", "local": "first.html"},
                    {"label": "Same title", "local": "first.html"},
                    {"label": "Nested child", "local": "second.html"},
                ],
            },
            {
                "label": "Group two",
                "local": None,
                "children": [
                    {"label": "Third page", "local": "third.html"},
                    {"label": "Same title", "local": "second.html"},
                ],
            },
        ]
    )
    keyword_src = [
        {"label": "alpha", "source": "alpha", "locals": ["first.html", "third.html"]},
        {"label": "beta", "source": "beta", "locals": ["second.html"]},
        {"label": "gamma", "source": "gamma", "locals": ["first.html"]},
        {"label": "same title", "source": "same title", "locals": ["second.html"]},
    ]
    files["toc.hhc"] = sitemap_bytes(tree_src, encoding="utf-8", charset="utf-8", tolerant=True)
    files["index.hhk"] = sitemap_bytes(keyword_src, encoding="utf-8", charset="utf-8", tolerant=True)
    idx = idxhdr(topic_count=6)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_EN,
        title="Chim tolerant sitemap fixture",
        default_topic="first.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="tolerant-sitemap",
    )
    keywords = [
        {"label": "alpha", "targets": ["/first.html", "/third.html"]},
        {"label": "beta", "targets": ["/second.html"]},
        {"label": "gamma", "targets": ["/first.html"]},
        {"label": "same title", "targets": ["/second.html"]},
    ]
    extra = {
        "tolerant_markup": True,
        "markup_variations": [
            "lowercase <li>/<ul>/<object> on every other item",
            "uppercase <LI>/<UL>/<OBJECT> on the remaining items",
            "no </li> closing tags",
            "some </object> closing tags omitted (items 1 and 4 of 0-based source order)",
            "nested UL inside a group entry",
            "duplicate titles with different targets",
            "keyword alpha has two Local params in one OBJECT",
        ],
        "suggested_manual": {"document": "utf-8", "navigation": "utf-8"},
        "auto_expected": {"document": "utf-8", "navigation": "utf-8"},
    }
    return finish_fixture(
        "tolerant-sitemap",
        files,
        lang_id=LCID_EN,
        title="Chim tolerant sitemap fixture",
        default_topic="first.html",
        purpose=(
            "Extra: tolerant HTML Help sitemap syntax. HHC/HHK mix tag case, omit </li> and "
            "some </object> closing tags, nest lists, repeat titles and give one keyword two targets."
        ),
        acceptance=["ENC-05"],
        page_encoding="utf-8",
        navigation={
            "toc_file": "toc.hhc",
            "index_file": "index.hhk",
            "encoding": "utf-8",
            "charset_declared": True,
            "binary": False,
            "style": "tolerant text sitemap HTML (mixed case, omitted closing tags)",
        },
        tree=tree_src,
        keywords=keywords,
        articles=articles,
        notes=[
            "This is an additional fixture beyond the assigned minimum; it isolates parser tolerance from encoding checks.",
            "Counts: TOC 2 groups + 5 linked leaves; HHK 4 keyword objects with 5 Local params.",
        ],
        extra=extra,
    )


# -- 9c: attachments ---------------------------------------------------------


def attachment_7z_payload() -> bytes:
    """Deterministic 89-byte 7z-signature payload with a non-UTF-8 next header.

    The signature, version, CRCs and start-header offsets are realistic; the
    next header is deterministic filler, so this is not a readable archive.
    """
    next_header = (
        bytes.fromhex("0100fffe80c0af")
        + b"Chim synthetic attachment\x00"
        + bytes(range(0x80, 0x90))
        + bytes(range(0xF8, 0x100))
    )
    start_header = struct.pack(
        "<QQI", 32, len(next_header), zlib.crc32(next_header) & 0xFFFFFFFF
    )
    start_crc = zlib.crc32(start_header) & 0xFFFFFFFF
    return (
        bytes.fromhex("377abcaf271c0004")
        + struct.pack("<I", start_crc)
        + start_header
        + next_header
    )


def attachment_zip_payload() -> bytes:
    """Deterministic 159-byte stored single-entry ZIP (inside.txt, 2020-01-01)."""
    name = b"inside.txt"
    data = (
        b"Chim synthetic attachment payload.\n"
        + bytes([0xFF, 0xFE, 0x80, 0xC0, 0xAF])
        + b"\n"
    )
    crc = zlib.crc32(data) & 0xFFFFFFFF
    dos_time = 0
    dos_date = ((2020 - 1980) << 9) | (1 << 5) | 1
    local = (
        struct.pack(
            "<IHHHHHIIIHH",
            0x04034B50,
            20,
            0,
            0,
            dos_time,
            dos_date,
            crc,
            len(data),
            len(data),
            len(name),
            0,
        )
        + name
        + data
    )
    central = (
        struct.pack(
            "<IHHHHHHIIIHHHHHII",
            0x02014B50,
            20,
            20,
            0,
            0,
            dos_time,
            dos_date,
            crc,
            len(data),
            len(data),
            len(name),
            0,
            0,
            0,
            0,
            0,
            0,
        )
        + name
    )
    eocd = struct.pack(
        "<IHHHHIIH", 0x06054B50, 0, 0, 1, 1, len(central), len(local), 0
    )
    return local + central + eocd


def build_attachments() -> tuple[bytes, dict]:
    files: dict[str, bytes] = {}
    articles: list[dict] = []
    payload_7z = attachment_7z_payload()
    payload_zip = attachment_zip_payload()
    for data, label in ((payload_7z, "sample.7z"), (payload_zip, "archive.zip")):
        try:
            data.decode("utf-8")
        except UnicodeDecodeError:
            continue
        raise AssertionError("%s payload must not be valid UTF-8" % label)

    index_html = (
        "<!DOCTYPE html>\n"
        '<html lang="ru">\n'
        "<head>\n"
        '<meta charset="utf-8">\n'
        "<title>Вложения</title>\n"
        "</head>\n"
        "<body>\n"
        "<h1>Вложения</h1>\n"
        "<p>На этой странице собраны вложения книги. Это двоичные файлы, а не текстовые статьи: "
        "их нельзя декодировать как HTML или показывать как текст страницы.</p>\n"
        "<ul>\n"
        '<li><a id="link-sample-7z" href="files/sample.7z">Скачать пример 7z</a></li>\n'
        '<li><a id="link-archive-zip" href="files/archive.zip">Скачать архив ZIP</a></li>\n'
        "</ul>\n"
        '<p><a id="link-home" href="index.html">Главная страница</a></p>\n'
        "</body>\n"
        "</html>\n"
    )
    index_bytes = index_html.encode("utf-8")
    files["index.html"] = index_bytes
    files["files/sample.7z"] = payload_7z
    files["files/archive.zip"] = payload_zip
    articles.append(
        {
            "path": "/index.html",
            "title": "Вложения",
            "encoding": "utf-8",
            "sha256": sha256(index_bytes),
        }
    )

    tree_src = with_source(
        [
            {
                "label": "Вложения",
                "local": None,
                "children": [{"label": "Главная", "local": "index.html"}],
            }
        ]
    )
    keyword_src = [
        {"label": "вложение", "source": "вложение", "locals": ["index.html"]},
        {"label": "архив", "source": "архив", "locals": ["index.html"]},
    ]
    files["toc.hhc"] = sitemap_bytes(tree_src, encoding="utf-8", charset="utf-8")
    files["index.hhk"] = sitemap_bytes(keyword_src, encoding="utf-8", charset="utf-8")
    idx = idxhdr(topic_count=4)
    files["#IDXHDR"] = idx
    files["#ITBITS"] = b""
    files["#SYSTEM"] = system_blob(
        lang_id=LCID_RU,
        title="Chim attachments fixture",
        default_topic="index.html",
        hhc="toc.hhc",
        hhk="index.hhk",
        idx=idx,
        stem="attachments",
    )
    keywords = [
        {"label": "вложение", "targets": ["/index.html"]},
        {"label": "архив", "targets": ["/index.html"]},
    ]
    binary_specs = [
        {
            "path": "/files/sample.7z",
            "data": payload_7z,
            "magic_hex": payload_7z[:8].hex(),
            "format": "7z signature 37 7A BC AF 27 1C, version 00 04, CRC-valid start header pointing at a deterministic non-UTF-8 next header; not a readable archive",
            "suggested_mime_type": "application/x-7z-compressed",
        },
        {
            "path": "/files/archive.zip",
            "data": payload_zip,
            "magic_hex": payload_zip[:4].hex(),
            "format": "stored single-entry ZIP (inside.txt), local header + central directory + EOCD, fixed 2020-01-01 timestamp",
            "suggested_mime_type": "application/zip",
            "zip_entries": ["inside.txt"],
            "zip_entry_text_prefix": "Chim synthetic attachment payload.",
        },
    ]
    binary_members = []
    for spec in binary_specs:
        member = {
            "path": spec["path"],
            "size": len(spec["data"]),
            "sha256": sha256(spec["data"]),
            "magic_hex": spec["magic_hex"],
            "format": spec["format"],
            "renderable": False,
            "valid_utf8": False,
            "expected_mime_type": "application/octet-stream",
            "suggested_mime_type": spec["suggested_mime_type"],
            "must_serve_bytes_untouched": True,
        }
        for key in ("zip_entries", "zip_entry_text_prefix"):
            if key in spec:
                member[key] = spec[key]
        binary_members.append(member)

    extra = {
        "attachments": {
            "page": "/index.html",
            "links": [
                {
                    "label": "Скачать пример 7z",
                    "href": "files/sample.7z",
                    "member": "/files/sample.7z",
                    "anchor_id": "link-sample-7z",
                },
                {
                    "label": "Скачать архив ZIP",
                    "href": "files/archive.zip",
                    "member": "/files/archive.zip",
                    "anchor_id": "link-archive-zip",
                },
            ],
            "additional_local_link": {
                "label": "Главная страница",
                "href": "index.html",
                "member": "/index.html",
                "anchor_id": "link-home",
            },
            "binary_members": binary_members,
            "expectation": (
                "Both attachment hrefs are relative links to normal archive members. The members hold non-UTF-8 "
                "binary data and must be served byte-for-byte untouched, never decoded, transcoded or rendered "
                "as article text. CHMMIMEType currently falls back to application/octet-stream for .7z and "
                ".zip; a specific archive media type is acceptable if the web layer adds one."
            ),
        },
        "suggested_manual": {"document": "utf-8", "navigation": "utf-8"},
        "auto_expected": {"document": "utf-8", "navigation": "utf-8"},
    }
    return finish_fixture(
        "attachments",
        files,
        lang_id=LCID_RU,
        title="Chim attachments fixture",
        default_topic="index.html",
        purpose=(
            "Attachment regression: /index.html contains Russian text and relative links to binary "
            "attachments /files/sample.7z (7z-signature payload) and /files/archive.zip (stored ZIP). "
            "Both are normal members with non-UTF-8 bytes that must never be rendered as article text."
        ),
        acceptance=["ATTACH-01"],
        page_encoding="utf-8",
        navigation={
            "toc_file": "toc.hhc",
            "index_file": "index.hhk",
            "encoding": "utf-8",
            "charset_declared": True,
            "binary": False,
            "style": "text sitemap HTML",
        },
        tree=tree_src,
        keywords=keywords,
        articles=articles,
        notes=[
            "Default topic /index.html links to files/sample.7z and files/archive.zip with relative hrefs.",
            "/files/sample.7z is 89 bytes and /files/archive.zip is 159 bytes; both are normal compressed-section members.",
            "Neither binary payload decodes as UTF-8; serving them must preserve raw bytes and a binary content type.",
        ],
        extra=extra,
    )


# -- 10: malformed vectors ---------------------------------------------------


CORRUPT_TEXT = (
    "This is not a CHM archive.\n"
    "Chim corrupt-input fixture: deterministic non-ITSF bytes.\n"
)


def build_malformed(valid_archives: dict[str, bytes]) -> tuple[dict[str, bytes], list[dict]]:
    corrupt = bytearray()
    line = CORRUPT_TEXT.encode("ascii")
    while len(corrupt) < 1536:
        corrupt += line
    corrupt = bytes(corrupt[:1536])
    truncated = valid_archives["mixed-utf8-pages-cp1251-nav.chm"][:4096]
    malformed = {
        "corrupt-not-chm.chm": corrupt,
        "empty.chm": b"",
        "truncated.chm": truncated,
    }
    meta = [
        {
            "id": "corrupt-not-chm",
            "file": "corrupt-not-chm.chm",
            "kind": "not-a-chm",
            "size": len(corrupt),
            "sha256": sha256(corrupt),
            "expected": "Rejected as not a CHM/ITSF archive; app reports an error and remains usable.",
        },
        {
            "id": "empty",
            "file": "empty.chm",
            "kind": "empty-file",
            "size": 0,
            "sha256": sha256(b""),
            "expected": "Rejected as not a CHM archive; app reports an error and remains usable.",
        },
        {
            "id": "truncated",
            "file": "truncated.chm",
            "kind": "truncated",
            "derived_from": "mixed-utf8-pages-cp1251-nav.chm",
            "truncated_length": len(truncated),
            "source_size": len(valid_archives["mixed-utf8-pages-cp1251-nav.chm"]),
            "size": len(truncated),
            "sha256": sha256(truncated),
            "expected": (
                "ITSF/ITSP headers are present but the PMGL directory block ends before its data: "
                "CHMLib can open the handle but cannot enumerate or extract; the app must show an "
                "error (or an empty/incomplete book) without crashing or blocking another file."
            ),
        },
    ]
    return malformed, meta


# ---------------------------------------------------------------------------


def generate(out_dir: Path) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    valid_builders = [
        lambda: fixture_mixed_pages_nav("utf-8", "mixed-utf8-pages-cp1251-nav"),
        lambda: fixture_mixed_pages_nav("windows-1251", "mixed-cp1251-pages-utf8-nav"),
        build_misdeclared,
        build_legacy_entities,
        build_binary_contents,
        build_no_sitemap,
        build_broken_links,
        build_security,
        build_encodings,
        build_tolerant_sitemap,
        build_attachments,
    ]
    fixtures: list[dict] = []
    archives: dict[str, bytes] = {}
    for builder in valid_builders:
        archive, manifest = builder()
        archives[manifest["file"]] = archive
        fixtures.append(manifest)
    malformed_files, malformed_meta = build_malformed(archives)
    manifest_doc = {
        "schema": "chim-synthetic-fixtures/1",
        "description": (
            "First-party synthetic CHM fixtures for Chim. Generated offline by "
            "Tests/FixtureTools/generate_fixtures.py; all archive timestamps and GUIDs are fixed. "
            "Do not edit .chm files by hand."
        ),
        "generator": "Tests/FixtureTools/generate_fixtures.py",
        "writer": "Tests/FixtureTools/chm_writer.py",
        "archive_timestamp": FIXED_TIMESTAMP,
        "system_format_version": 3,
        "lzx_block_size": LZX_BLOCK,
        "directory_block_size": DIR_BLOCK,
        "tree_schema": (
            "tree[] nodes: {label, target, children[]}. label is expected Unicode after decoding "
            "and legacy-entity repair; target is null for groups or the canonical archive path "
            "(/name.html) for linked nodes. broken-links.chm is the exception: target is the "
            "authored Local string and resolved is the canonical member path or null."
        ),
        "keywords_schema": (
            "keywords[] entries: {label, targets[]} where targets are canonical archive paths for "
            "resolvable targets and the authored Local otherwise. A keyword with several targets "
            "is represented by several entries sharing one label."
        ),
        "members_schema": (
            "members[] lists every non-meta file entry (special files such as /#SYSTEM included, "
            "kind=special); meta_entries[] lists ::DataSpace storage entries; directory entries "
            "are names ending in '/'."
        ),
        "fixtures": fixtures,
        "malformed": malformed_meta,
    }
    for fixture in fixtures:
        (out_dir / fixture["file"]).write_bytes(archives[fixture["file"]])
    for name, data in malformed_files.items():
        (out_dir / name).write_bytes(data)
    (out_dir / "manifest.json").write_text(
        json.dumps(manifest_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return manifest_doc


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args()
    manifest = generate(args.out)
    total = sum(item["size"] for item in manifest["fixtures"]) + sum(
        item["size"] for item in manifest["malformed"]
    )
    print("wrote %d fixtures + %d malformed vectors (%d bytes total) to %s" % (
        len(manifest["fixtures"]),
        len(manifest["malformed"]),
        total,
        args.out,
    ))
    for fixture in manifest["fixtures"]:
        print("  %-34s %8d  %s" % (fixture["file"], fixture["size"], fixture["sha256"]))
    for item in manifest["malformed"]:
        print("  %-34s %8d  %s" % (item["file"], item["size"], item["sha256"]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
