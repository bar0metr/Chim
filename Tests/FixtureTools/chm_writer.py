"""Deterministic, first-party CHM writer for Chim's synthetic fixtures.

The writer emits an ITSF v3 container with one ITSP v1 directory section
(one 4 KiB PMGL leaf block) and one MSCompressed data section. The compressed
section stores every member as raw bytes inside LZX *uncompressed* blocks, so
no compressor is required. CHMLib's LZX decoder accepts this stream.

Only the Python 3 standard library is used. The output is a pure function of
the member bytes and the language id: all timestamps and GUIDs are constants
and directory entries are sorted by their UTF-8 bytes.
"""

from __future__ import annotations

import struct

DIR_BLOCK = 0x1000
LZX_BLOCK = 0x8000

FIXED_TIMESTAMP = 0x5E000000

DIR_UUID = bytes.fromhex("10fd017caa7bd0119e0c00a0c922e6ec")
STREAM_UUID = bytes.fromhex("11fd017caa7bd0119e0c00a0c922e6ec")
SYSTEM_UUID = bytes.fromhex("6a92025d2e21d0119df900a0c922e6ec")

TRANSFORM_GUID = "{7FC28940-9D31-11D0-9B27-00A0C91E9C7C}"
META_ROOT = "::DataSpace/Storage/MSCompressed"
RESET_TABLE_NAME = (
    META_ROOT + "/Transform/" + TRANSFORM_GUID + "/InstanceData/ResetTable"
)
RESET_TABLE_DIR = META_ROOT + "/Transform/" + TRANSFORM_GUID + "/InstanceData/"

ITSF_HEADER_LEN = 0x60
ITSP_HEADER_LEN = 0x54
ITSP_DIR_OFFSET = ITSF_HEADER_LEN + 0x18


def cword(value: int) -> bytes:
    """Encode a non-negative integer as a CHM directory compressed dword."""
    if value < 0:
        raise ValueError("cword requires a non-negative value")
    groups = [value & 0x7F]
    value >>= 7
    while value:
        groups.append((value & 0x7F) | 0x80)
        value >>= 7
    return bytes(reversed(groups))


def _bits_to_words(bits: list[int]) -> bytes:
    if len(bits) % 16:
        raise ValueError("LZX bit header must end on a 16-bit boundary")
    out = bytearray()
    for index in range(0, len(bits), 16):
        word = 0
        for bit in bits[index : index + 16]:
            word = (word << 1) | bit
        out += struct.pack("<H", word)
    return bytes(out)


def lzx_uncompressed_chunk(data: bytes, *, reset_start: bool) -> bytes:
    """Encode one reset-table block as a single LZX verbatim-free block.

    CHMLib starts every reset-table block with a fresh bit reader. A reset
    group begins with a 1-bit Intel E8 header flag (0 = absent). Each block
    then carries a 3-bit block type (3 = uncompressed), 24-bit length, pad to
    a 16-bit boundary, three 32-bit repeated-offset registers, and raw bytes.
    """
    if not data or len(data) > LZX_BLOCK:
        raise ValueError("LZX chunk length must be in 1..%d" % LZX_BLOCK)
    size = len(data)
    bits: list[int] = []
    if reset_start:
        bits.append(0)  # no Intel E8 header
    bits += [0, 1, 1]  # LZX_BLOCKTYPE_UNCOMPRESSED == 3
    high = (size >> 8) & 0xFFFF  # 16-bit high part of the 24-bit block length
    low = size & 0xFF  # 8-bit low part
    bits += [(high >> (15 - shift)) & 1 for shift in range(16)]
    bits += [(low >> (7 - shift)) & 1 for shift in range(8)]
    bits += [0] * ((-len(bits)) % 16)
    if len(bits) != 32:
        raise AssertionError("unexpected LZX block header width")
    # LZX state is reset before every block (reset_blkcount == 1).
    return _bits_to_words(bits) + struct.pack("<III", 1, 1, 1) + data


def lzx_stream(raw: bytes) -> tuple[bytes, list[int]]:
    """Return the stored LZX stream and the per-block start offsets.

    CHMLib always asks LZXdecompress for one full reset-table block (32768
    bytes), including the final short block, so the uncompressed stream is
    zero-padded to a whole number of blocks. SpanInfo and the reset table keep
    the true unpadded length.
    """
    if not raw:
        raise ValueError("at least one byte of content is required")
    chunks: list[bytes] = []
    starts: list[int] = []
    offset = 0
    for begin in range(0, len(raw), LZX_BLOCK):
        block = raw[begin : begin + LZX_BLOCK]
        if len(block) < LZX_BLOCK:
            block += bytes(LZX_BLOCK - len(block))
        starts.append(offset)
        chunk = lzx_uncompressed_chunk(block, reset_start=True)
        chunks.append(chunk)
        offset += len(chunk)
    return b"".join(chunks), starts


def _name_list() -> bytes:
    out = bytearray(struct.pack("<HH", 0x001E, 2))
    for name in ("Uncompressed", "MSCompressed"):
        out += struct.pack("<H", len(name))
        out += name.encode("utf-16le") + b"\x00\x00"
    return bytes(out)


def _control_data() -> bytes:
    # LZXC version 2 scales resetInterval and windowSize by 0x8000.
    # resetInterval = 0x8000, windowSize = 0x10000, windowsPerReset = 1
    # gives CHMLib reset_blkcount = 1: every stored block starts a reset group.
    return struct.pack("<I4sIIIII", 6, b"LZXC", 2, 1, 2, 1, 0)


def _reset_table(raw_size: int, compressed_size: int, starts: list[int]) -> bytes:
    header = struct.pack(
        "<IIIIQQQ",
        2,  # version
        len(starts),  # block_count
        8,
        0x28,  # table_offset, directly after this 40-byte header
        raw_size,
        compressed_size,
        LZX_BLOCK,
    )
    table = b"".join(struct.pack("<Q", start) for start in starts)
    return header + table


def _pmgl(entries: list[tuple[str, int, int, int]]) -> bytes:
    body = bytearray()
    for path, space, start, length in entries:
        encoded = path.encode("utf-8")
        body += cword(len(encoded)) + encoded
        body += cword(space) + cword(start) + cword(length)
    used = 20 + len(body)
    if used > DIR_BLOCK:
        raise ValueError(
            "directory needs %d bytes; a single PMGL block holds %d"
            % (used, DIR_BLOCK)
        )
    header = struct.pack("<4sIIii", b"PMGL", DIR_BLOCK - used, 0, -1, -1)
    return header + bytes(body) + bytes(DIR_BLOCK - used)


def _itsp(lang_id: int) -> bytes:
    header = struct.pack(
        "<4siiiIiiiiiIiI",
        b"ITSP",
        1,  # version
        ITSP_HEADER_LEN,
        0x0A,
        DIR_BLOCK,
        2,  # blockidx_intvl
        1,  # index_depth
        -1,  # index_root: no PMGI, use the sole leaf
        0,  # index_head
        0,  # unknown_0024
        0xFFFFFFFF,  # num_blocks
        1,  # unknown_002c
        lang_id,
    )
    return header + SYSTEM_UUID + bytes(16)


def _itsf(
    lang_id: int, dir_offset: int, dir_len: int, data_offset: int, file_size: int
) -> bytes:
    header = bytearray(
        struct.pack(
            "<4siiiII", b"ITSF", 3, ITSF_HEADER_LEN, 1, FIXED_TIMESTAMP, lang_id
        )
    )
    header += DIR_UUID + STREAM_UUID
    header += struct.pack(
        "<QQQQQ", ITSF_HEADER_LEN, 0x18, dir_offset, dir_len, data_offset
    )
    if len(header) != ITSF_HEADER_LEN:
        raise AssertionError("ITSF header length mismatch")
    # Matches the preamble in real ITSF v3 files: constant 0x1fe, file size, 0.
    header += struct.pack("<QQQ", 0x01FE, file_size, 0)
    return bytes(header)


def build_chm(files: dict[str, bytes], *, lang_id: int) -> bytes:
    """Build a complete CHM archive from member paths and bytes.

    Paths may be given with or without a leading slash. Every member is stored
    in the MSCompressed section; internal data-space metadata lives in the
    uncompressed section.
    """
    normalized: dict[str, bytes] = {}
    for raw_path, data in files.items():
        path = "/" + raw_path.lstrip("/")
        if path == "/":
            raise ValueError("member path must not be empty")
        if path in normalized:
            raise ValueError("duplicate member path: " + path)
        normalized[path] = bytes(data)

    content = bytearray()
    entries: list[tuple[str, int, int, int]] = []
    for path in sorted(normalized, key=lambda item: item.encode("utf-8")):
        data = normalized[path]
        entries.append((path, 1, len(content), len(data)))
        content += data
    raw_content = bytes(content)
    compressed, starts = lzx_stream(raw_content)

    section0 = bytearray()
    meta_entries: list[tuple[str, int, int, int]] = []

    def add_meta(name: str, payload: bytes) -> None:
        meta_entries.append((name, 0, len(section0), len(payload)))
        section0.extend(payload)

    add_meta("::DataSpace/NameList", _name_list())
    add_meta(META_ROOT + "/Transform/List", TRANSFORM_GUID.encode("utf-16le"))
    add_meta(META_ROOT + "/SpanInfo", struct.pack("<Q", len(raw_content)))
    add_meta(META_ROOT + "/ControlData", _control_data())
    add_meta(
        RESET_TABLE_NAME,
        _reset_table(len(raw_content), len(compressed), starts),
    )
    content_start = len(section0)
    meta_entries.append(("::DataSpace/Storage/MSCompressed/Content", 0, content_start, len(compressed)))

    entries.append(("/", 0, 0, 0))
    entries.extend(meta_entries)
    entries.append((RESET_TABLE_DIR, 0, 0, 0))
    entries.sort(key=lambda item: item[0].encode("utf-8"))

    pmgl = _pmgl(entries)
    directory = _itsp(lang_id) + pmgl
    dir_offset = ITSP_DIR_OFFSET
    data_offset = dir_offset + len(directory)
    data = bytes(section0) + compressed
    file_size = data_offset + len(data)
    itsf = _itsf(lang_id, dir_offset, len(directory), data_offset, file_size)
    return itsf + directory + data


def parse_directory(archive: bytes) -> list[tuple[str, int, int, int]]:
    """Independently decode this writer's PMGL directory for validation."""
    if archive[:4] != b"ITSF":
        raise ValueError("not an ITSF archive")
    _version, _hlen, _unknown, _timestamp, _lang = struct.unpack_from(
        "<iiiII", archive, 4
    )
    dir_offset, dir_len, data_offset = struct.unpack_from("<QQQ", archive, 0x48)
    if archive[dir_offset : dir_offset + 4] != b"ITSP":
        raise ValueError("missing ITSP directory header")
    block_len = struct.unpack_from("<I", archive, dir_offset + 0x10)[0]
    page = archive[dir_offset + ITSP_HEADER_LEN : dir_offset + ITSP_HEADER_LEN + block_len]
    if page[:4] != b"PMGL":
        raise ValueError("missing PMGL leaf page")
    free_space = struct.unpack_from("<I", page, 4)[0]
    cursor = 20
    end = len(page) - free_space

    def read_word(position: int) -> tuple[int, int]:
        accum = 0
        while page[position] >= 0x80:
            accum = (accum << 7) + (page[position] & 0x7F)
            position += 1
        return (accum << 7) + page[position], position + 1

    entries: list[tuple[str, int, int, int]] = []
    while cursor < end:
        name_len, cursor = read_word(cursor)
        name = page[cursor : cursor + name_len].decode("utf-8")
        cursor += name_len
        space, cursor = read_word(cursor)
        start, cursor = read_word(cursor)
        length, cursor = read_word(cursor)
        entries.append((name, space, start, length))
    if cursor != end:
        raise ValueError("PMGL entry walk did not end at free space")
    return entries
