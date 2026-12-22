# Chim synthetic CHM fixtures

The committed files under `Tests/Fixtures/Synthetic/` are first-party test vectors for Chim. They are self-contained and offline. `manifest.json` is the single source of truth for member paths, sizes, SHA-256 digests, encodings, expected navigation trees, keywords and per-fixture notes.

| Path | Role |
| --- | --- |
| `Tests/Fixtures/Synthetic/*.chm`, `manifest.json` | Committed fixtures and expectations |
| `Tests/FixtureTools/chm_writer.py` | First-party CHM writer (ITSF v3, ITSP v1, PMGL, LZX uncompressed blocks) |
| `Tests/FixtureTools/generate_fixtures.py` | Deterministic fixture generator and manifest writer |
| `Tests/FixtureTools/validate_fixtures.py` | Independent raw parser, determinism check and CHMLib driver |

The external sample `Viewer.Russian.chm` stays under `build/fixtures/` and is never committed. No test needs network access, Homebrew, 7-Zip, `chmcmd`, pip packages or downloaded tools. The generator and validator use the Python 3 standard library only.

## Regenerate and validate

Run from the repository root:

```sh
python3 Tests/FixtureTools/generate_fixtures.py
python3 Tests/FixtureTools/validate_fixtures.py --chmlib-dir build/chmlib-tools
```

- `generate_fixtures.py` rewrites the archives and `manifest.json` in place. `--out DIR` writes a copy elsewhere. Output is byte-for-byte deterministic: fixed timestamp `0x5E000000`, fixed directory/stream GUIDs, fixed meta ordering and directory entries sorted by UTF-8 path bytes.
- `validate_fixtures.py` regenerates into `build/fixture-validation/regenerated`, compares every committed byte, parses the archives independently of `chm_writer.py`, runs `enumchm` and `extractchm` from the CHMLib tool directory, and checks malformed vectors. It writes only under `build/fixture-validation/`.
- The CHMLib tools are build products. Build them from the pinned CHMLib checkout (see `build/research/CHMLib` and the ThirdParty copy under `macos/ThirdParty/CHMLib`); they are not committed.

### Validation evidence

Last run on macOS 27.2.1 (arm64), Python 3.13.18, CHMLib 0.3 tools built from `build/research/CHMLib` revision `2bef8d063ec7d88a8de6fd9f0513ea42ac0fa21f`:

- `validate_fixtures.py`: `ALL CHECKS PASSED: 11 valid fixtures (410344 bytes), 3 malformed vectors (5632 bytes), 15 committed files including manifest`.
- Determinism: all 14 files regenerate byte-for-byte from the generator.
- CHMLib `enumchm` and `extractchm`: exit 0 for every valid fixture, no `*** ERROR ***` line, every extracted file matches the manifest size and SHA-256. Extraction reproduces subdirectories, spaces and Cyrillic file names.
- `truncated.chm`: `chm_open` succeeds, `enumchm` and `extractchm` print `*** ERROR ***`, and extraction writes no files.
- `corrupt-not-chm.chm` and `empty.chm`: `chm_open` fails (`failed to open`), both tools exit 1.
- Raw checks: ITSF version/language/timestamp/UUIDs, ITSP block size and language, PMGL entry walk, ResetTable bounds, every LZX block header (type 3, length 0x8000, zero padding), `/#SYSTEM` format-version DWORD 3 plus its record walk, and member hashes; per-fixture byte checks listed below.

### Sizes

| File | Bytes |
| --- | ---: |
| `mixed-utf8-pages-cp1251-nav.chm` | 37,304 |
| `mixed-cp1251-pages-utf8-nav.chm` | 37,304 |
| `misdeclared-cp1251.chm` | 37,304 |
| `legacy-entities.chm` | 37,304 |
| `binary-contents.chm` | 37,304 |
| `no-sitemap.chm` | 37,304 |
| `broken-links.chm` | 37,304 |
| `security.chm` | 37,304 |
| `encodings.chm` | 37,304 |
| `tolerant-sitemap.chm` | 37,304 |
| `attachments.chm` | 37,304 |
| `truncated.chm` | 4,096 |
| `corrupt-not-chm.chm` | 1,536 |
| `empty.chm` | 0 |
| `manifest.json` | 116,862 |

Each valid archive is 37,304 bytes because its MSCompressed stream always contains one zero-padded 32 KiB LZX block. The 11 valid archives total 410,344 bytes (about 0.39 MiB); with the manifest the committed set is about 0.5 MiB.

## Archive layout produced by the writer

- ITSF v3 header at `0x0000`, 0x60 bytes; fixed timestamp, language id, dir UUID `{7C01FD10-7BAA-11D0-9E0C-00A0C922E6EC}`, stream UUID ending in `0x11`.
- ITSP v1 directory at `0x0078`, 0x54 bytes, followed by one 4096-byte `PMGL` leaf at `0x00CC`. Entry paths are UTF-8 and sorted by byte value. The single page holds all directory entries; the writer raises if 4096 bytes cannot hold them.
- Data starts at `0x10CC`. Uncompressed `::DataSpace` metadata comes first: `NameList`, `Transform/List`, `SpanInfo`, `ControlData`, and `Transform/{7FC28940-9D31-11D0-9B27-00A0C91E9C7C}/InstanceData/ResetTable`.
- `/#SYSTEM` starts with the 4-byte format-version DWORD `3` (the pinned reference also uses 3), followed by repeated `WORD code`, `WORD length`, `length` payload bytes. For example the first member begins `03 00 00 00 00 00 08 00 toc.hhc\0`. The validator asserts the version DWORD and rejects a headerless record stream.
- Every normal and special member lives in the `MSCompressed` section (`space = 1`), concatenated in directory order. The stream is split into 32,768-byte reset-table blocks; the last block is zero-padded to 32,768 bytes because CHMLib always decodes a full block. `SpanInfo` and ResetTable `uncompressed_len` keep the true unpadded length.
- Each block is one LZX uncompressed block: 1-bit Intel flag on reset-group starts, 3-bit type `3`, 24-bit big-endian block length, padding to a 32-bit boundary, three 32-bit `R` registers, then raw bytes. `ControlData` uses LZXC version 2 with `resetInterval=1`, `windowSize=2`, `windowsPerReset=1`; CHMLib computes `reset_blkcount = 1`, so every block resets the decompressor and the Intel flag is present in each block header.
- The writer is first-party Python. It follows the published CHM container layout and was checked against CHMLib's reader; no CHMLib, libmspack, FPC or other source is copied into it. Public format documentation and reference writers consulted during development stayed under `build/` and are not runtime or build dependencies.

## Manifest schema (`chim-synthetic-fixtures/1`)

Top-level keys: `schema`, `description`, `generator`, `writer`, `archive_timestamp`, `system_format_version`, `lzx_block_size`, `directory_block_size`, `tree_schema`, `keywords_schema`, `members_schema`, `fixtures[]`, `malformed[]`. `system_format_version` is 3 and every `/#SYSTEM` member begins with that DWORD.

Fixture keys: `id`, `file`, `size`, `sha256`, `purpose`, `acceptance[]`, `valid`, `locale` (integer LCID), `locale_hex`, `title`, `default_topic`, `page_encoding`, `navigation`, `tree`, `keywords`, `articles[]`, `members[]`, `meta_entries[]`, `directory_entries[]`, `notes[]`, plus fixture-specific fields such as `suggested_manual`, `auto_expected`, `encoding_pages`, `raw_vectors`, `security`, `legacy_entities`, `binary_toc_layout`, `attachments`.

- `navigation`: `toc_file` and `index_file` are archive member names without the leading slash, or null. `encoding` is the source text encoding, `charset_declared` says whether the sitemap carries a charset declaration, `binary` is true for the binary TOC fixture, and `style` describes the format.
- `tree[]`: `{label, target, children[]}`. `label` is the expected Unicode label after decoding and legacy-entity repair. `target` is null for groups without `Local`; for linked nodes in every fixture except `broken-links.chm` it is the canonical archive path such as `/intro.html`. In `broken-links.chm`, `target` is the authored `Local` string and `resolved` is the canonical member path or null; `status` is one of `ok`, `missing`, `blocked-cross-book`, `rejected-traversal`, `ok-page-missing-anchor`.
- `keywords[]`: `{label, targets[]}`. Targets are canonical archive paths when they resolve and authored locals otherwise. A keyword with several targets repeats in the array under the same label. In text HHK fixtures, one `<OBJECT>` holds several `<param name="Local">` values.
- `articles[]`: `{path, title, encoding, sha256, title_source?}` for every HTML article. `title` is the rendered expected Unicode title; `title_source` is `html-title`, `html-entity` or `path` (no `<title>` element). `sha256` hashes the raw member bytes.
- `members[]`: every non-meta file entry: `{path, kind, size, sha256}` with `kind` `normal` or `special` (`/#...`). `meta_entries[]`: `::DataSpace...` storage entries with sizes. `directory_entries[]`: paths ending in `/`. All three follow the raw PMGL directory.
- Encoding IDs match `TextEncodingID.rawValue` in `macos/Chim/Encoding/TextEncoding.swift`: `utf-8`, `utf-16le`, `utf-16be`, `windows-1250` ... `windows-1258`, `koi8-r`, `koi8-u`, `ibm866`, `iso-8859-1`, `iso-8859-5`, `shift_jis`, `gb18030`, `big5`, `euc-kr`.
- `suggested_manual` names the direct manual selection for a test. `auto_expected` records what the automatic pipeline should resolve from the raw bytes and why.

## Fixtures

### `mixed-utf8-pages-cp1251-nav.chm` (ENC-02)

Purpose: UTF-8 article HTML with raw CP1251 HHC/HHK navigation. Force UTF-8 for Document and Windows-1251 for Contents & Index, then check the page, tree and index.

- Locale `0x0419`, default topic `intro.html`, title `Chim mixed encodings fixture`.
- Articles `/intro.html`, `/features.html`, `/search.html`, `/help.html`: UTF-8 with `<meta charset="utf-8">` (one page uses an `http-equiv` declaration). Titles and Cyrillic text match the navigation labels. Assets: `/assets/style.css` (ASCII) and `/assets/pixel.png` (67-byte PNG).
- Navigation `/toc.hhc` and `/index.hhk`: raw CP1251 bytes, no charset declaration, no entities.
- Tree, in source order:
  - `Обзор книги` (group) -> `Введение` `/intro.html`, `Обзор возможностей` `/features.html`
  - `Дополнительно` (group) -> `Поиск по книге` `/search.html`, `Справка` `/help.html`
- Keywords: `кодировка` -> `/intro.html`, `/features.html`; `поиск` -> `/search.html`; `справка` -> `/help.html`.
- Search text includes `просмотрщик` in `/intro.html`.

### `mixed-cp1251-pages-utf8-nav.chm` (ENC-02 reverse)

Purpose: CP1251 article pages with raw UTF-8 HHC/HHK navigation. Force Windows-1251 for Document and UTF-8 for Contents & Index.

- Same locale, default topic, article paths, titles, tree, keywords and search word as the first fixture, so tests can run both directions with one set of expectations.
- Articles are encoded in CP1251 and declare `windows-1251` (two `meta charset`, two `http-equiv`).
- `/toc.hhc` and `/index.hhk` are raw UTF-8 with no charset declaration and no entities.

### `misdeclared-cp1251.chm` (ENC-03)

Purpose: force Windows-1251 on a wrongly declared CP1251 book, retain the override on reopen, then reset to automatic detection.

- Locale `0x0419`, default topic `intro.html`.
- `/intro.html`, `/details.html`, `/results.html`: actual CP1251 bytes, but every page declares `charset=windows-1252` through `http-equiv`.
- HHC/HHK are raw CP1251 without a declaration. Titles and labels agree (`Введение`, `Содержание`, `Подробности`, `Проверка`, `Итоги`).
- Tree: `Содержание` -> `Введение` `/intro.html`, `Подробности` `/details.html`; `Проверка` -> `Итоги` `/results.html`.
- Keywords: `кодировка` -> `/intro.html`, `/details.html`; `итоги` -> `/results.html`.
- With both controls Automatic, the pages carry a supported `windows-1252` declaration and decode to mojibake unless the detector applies its corruption override; navigation has no declaration and resolves to Windows-1251 from bytes plus the locale. The effective state may therefore be Mixed. A manual Windows-1251 Document selection makes Automatic navigation inherit Windows-1251, so every page and label becomes correct. Reset must clear both overrides and reproduce a fresh automatic open.

### `legacy-entities.chm` (ENC-01 and legacy entity handling)

Purpose: raw ASCII HHC/HHK whose Cyrillic labels are Windows-1252 inverse named entities, numeric byte references and genuine accents. Locale `0x0419`; CP1251 pages declare `windows-1251`.

- `/toc.hhc` and `/index.hhk` contain only bytes below 0x80. The required sequence `&Icirc;&aacute;&ccedil;&icirc;&eth;` appears as the first group label and twice under `Repeat`. Its ordinary Unicode expansion is `Îáçîð`; inverse Windows-1252 bytes interpreted as CP1251 give `Обзор`.
- Mixed label `&Icirc;&ograve;&euml;&egrave;&divide;&egrave;&yuml; Pro-&acirc;&aring;&eth;&ntilde;&egrave;&egrave;` recovers `Отличия Pro-версии`.
- Decimal byte references `&#206;&#225;&#231;&#238;&#240; &mdash; decimal` recover `Обзор — decimal`.
- Hex byte references `&#xCE;&#xE1;&#xE7;&#xEE;&#xF0; &ndash; hex` recover `Обзор – hex`.
- Unicode numeric references `&#1054;&#1073;&#1079;&#1086;&#1088; Unicode` stay `Обзор Unicode`; they are above the byte range.
- Genuine accented text stays ordinary Unicode: `Caf&eacute;` -> `Café`, `Fran&ccedil;ais` -> `Français`, `A &amp; B` -> `A & B`, `Plain &lt;ASCII&gt;` -> `Plain <ASCII>`, `&laquo;Testing&raquo;` -> `«Testing»`.
- Expected tree:
  - `Обзор` -> `Введение` `/intro.html`, `Отличия Pro-версии` `/pro.html`, `Возможности` `/features.html`
  - `«Testing»` -> seven leaves in listed order: `Обзор — decimal` `/decimal.html`, `Обзор – hex` `/hex.html`, `Обзор Unicode` `/unicode.html`, `Café` `/cafe.html`, `Français` `/francais.html`, `A & B` `/amp.html`, `Plain <ASCII>` `/plain.html`
  - `Repeat` -> `Обзор` `/overview.html` twice (exact duplicate label and target)
- Keywords: `Обзор` -> `/overview.html`, `/intro.html`; `кодировка` -> `/intro.html`, `/features.html`; `Café` -> `/cafe.html`; `A & B` -> `/amp.html`; `Повтор` -> `/overview.html`, `/pro.html`.
- Pages: `/intro.html`, `/pro.html`, `/features.html`, `/overview.html`, `/decimal.html`, `/hex.html`, `/unicode.html`, `/cafe.html`, `/francais.html`, `/amp.html`, `/plain.html` (11 CP1251 articles). Entity titles on `/decimal.html`, `/hex.html`, `/cafe.html`, `/francais.html`, `/amp.html`, `/plain.html` render to the expected titles in `articles[]`.
- Markup is well-formed HTML Help sitemap syntax. Parser tolerance lives in `tolerant-sitemap.chm`.

### `binary-contents.chm` (ENC-05)

Purpose: no HHC or HHK. Contents come from the binary TOC tables with raw CP1251 labels. Locale `0x0419`, default topic `intro.html`.

- Members: `/basics.html`, `/features.html`, `/intro.html`, `/overview.html`, `/pro.html` (CP1251, declared); special `/#IDXHDR`, `/#ITBITS`, `/#STRINGS`, `/#SYSTEM`, `/#TOCIDX`, `/#TOPICS`, `/#URLSTR`, `/#URLTBL`. No `.hhc` or `.hhk` member exists. `/#SYSTEM` has no codes 0 or 1, carries code 11 (binary TOC), and code 13 equals `/#IDXHDR`.
- `/#TOCIDX` (4440 bytes): 4096-byte header with root/block size 4096, `entriesOffset`, `entriesCount = 7`, `topicsOffset`; breadth-first entry-info records (20 bytes for leaves, 28 for books: flags `0x04` children, `0x08` has Local); DWORD list of `#TOPICS` indices; 16-byte `TTocEntry` records.
- `/#TOPICS` (7 x 16 bytes) points at title offsets in `/#STRINGS`, URL-table entries in `/#URLTBL`, and TOCIDX record offsets. `/#STRINGS` is CP1251. `/#URLTBL` holds seven 12-byte entries; `/#URLSTR` holds five distinct URL records (8 zero bytes then `name.html\0`).
- `binary_toc_layout.node_offsets[]` in the manifest lists every TOCIDX entry-info record in tree pre-order with `label`, `byte_offset` (absolute offset inside `/#TOCIDX`), `entry_index`, `parser_node_id` (`btoc:<byte_offset>:<local>`), `document_node_id` (`binaryContents:btoc:<byte_offset>:<local>`) and, for linked leaves, `target` and `topic_index`. Key offsets: `Содержание` group 4096, top-level `Обзор` 4124, first `Введение` 4144, duplicate second `Введение` 4164, `Дополнительно` group 4184, `Отличия Pro-версии` 4212, `Возможности` 4240, nested `Обзор` 4260, `Основы` 4280. The first `Введение` leaf at 4144 is the first node for default topic `intro.html`; the duplicate at 4164 shares its label and target. These offsets are relative to `/#TOCIDX` and do not depend on `/#SYSTEM` size.
- Expected tree:
  - `Содержание` (group without Local)
    - `Введение` `/intro.html`
    - `Введение` `/intro.html` (exact duplicate)
    - `Дополнительно` (group without Local): `Возможности` `/features.html`, `Обзор` `/overview.html`
    - `Отличия Pro-версии` `/pro.html` (book with both Local and children): `Основы` `/basics.html`
  - `Обзор` `/overview.html` (top-level duplicate of a nested label)
- No keyword index exists. A view must hide Index for this book. A binary keyword-index BTree (`$WWKeywordLinks/*`) is not generated; text HHK fixtures cover multi-target keywords.

### `no-sitemap.chm` (ENC-05 fallback)

Purpose: no HHC, HHK, binary TOC tables or keyword index. The reader lists readable articles and shows a small fallback notice.

- Locale `0x0419`, default topic `index.html`. Only special file is `/#SYSTEM`; there is no code 0, 1, 11 or 13.
- Members: `/index.html` (`Главная страница`), `/guide.html` (`Руководство`), `/notes.html` (`Заметки`), `/no-title.html` (no `<title>` element; fallback label `/no-title.html`), `/assets/site.css`. All articles are UTF-8 and declare `utf-8`.
- `expected_fallback_articles[]` lists the four articles sorted by path with `path`, `title`, `title_source`; any stable order is acceptable. `expect_fallback_notice` is true, `expect_index_hidden` is true.

### `broken-links.chm` (ENC-05 link resolution, SAFE-01)

Purpose: a valid UTF-8 TOC with targets that exercise path resolution. Locale `0x0419`, default topic `index.html`.

- Working members: `/index.html` (anchor `#section-two`), `/guide.html` (anchor `#details`), `/folder with spaces/page one.html`, `/folder with spaces/страница.html`, `/статьи/обзор.html`, `/assets/site.css`.
- `/toc.hhc` has 16 flat leaves. Each `tree[]` node has the authored `Local` in `target` and `raw_local`, plus `resolved` and `status`:

| Label | Local as authored | Expected |
| --- | --- | --- |
| Домашняя страница | `index.html` | `/index.html` |
| Отсутствующая страница | `missing.html` | missing topic, inline error with Back |
| Якорь на главной | `index.html#section-two` | `/index.html`, fragment `section-two` |
| Пробелы в пути | `folder with spaces/page one.html` | same member |
| Пробелы в пути (%20) | `folder%20with%20spaces/страница.html` | `/folder with spaces/страница.html` |
| Кириллица в пути | `статьи/обзор.html` | `/статьи/обзор.html` |
| Кириллица в пути (percent) | percent-encoded UTF-8 for the same path | `/статьи/обзор.html` |
| Обратные слэши | `folder with spaces\page one.html` | `/folder with spaces/page one.html` |
| ms-its ссылка | `ms-its:broken-links.chm::/guide.html` | `/guide.html` |
| mk:@MSITStore ссылка | `mk:@MSITStore:broken-links.chm::/guide.html` | `/guide.html` |
| Другая книга | `ms-its:other-book.chm::/index.html` | blocked cross-book open |
| Регистр букв | `GUIDE.HTML` | `/guide.html` via case-insensitive lookup |
| Якорь в руководстве | `guide.html#details` | `/guide.html`, fragment `details` |
| Отсутствующий якорь | `guide.html#missing-anchor` | page loads, anchor absent |
| Выход из архива | `../outside.html` | rejected traversal |
| Выход из архива (кодированный) | `%2e%2e/outside.html` | rejected traversal |

- `/index.hhk` keywords: `ссылка` -> `guide.html` and `missing.html`; `пробелы` -> `/folder with spaces/page one.html`.
- `other-book.chm`, `outside.html` and `missing.html` are not members. Exact-case matches must win before the case-insensitive fallback.

### `security.chm` (SAFE-01)

Purpose: offline page whose subresources and links cover remote, host-file and traversal targets, a page that attempts redirects, and a separate safe article with only local assets. Locale `0x0409`, default topic `unsafe.html`.

- `/unsafe.html`: remote `https`/`http` images, stylesheets, favicon, script source, inline script with `location` and `fetch`, iframe, object, video poster/source, form action; `file:///etc/passwd`, `file:///Users/Shared/chim-secret.txt`, `file://localhost/etc/passwd`; traversal `../secret.png`, `../../../../etc/passwd`, `/../secret.png`, `../secret.html`, `../secret.txt`, `%2e%2e/secret.txt`, `..%2fsecret.txt`; remote `<meta http-equiv="refresh">`. It links `/local.css`.
- `/local.css`: two remote `@import` rules, a remote `@font-face`, a remote background image, and local rules. `/styles/extra.css` imports a remote stylesheet and `../local.css` relative to the stylesheet directory.
- `/redirect.html`: meta refresh and script redirect to `remote.example`, plus a manual remote link and a local link. `/file-redirect.html`: meta refresh and link to `file://` URLs.
- `/safe.html`: no `http`, `https` or `file:` reference. Uses `/safe.css` and `/assets/local.png` only. `/safe.css` contains one relative local image URL. The PNG signature is intact (67 bytes).
- Manifest `security` lists every external URL (24), file URL (4), traversal target (7), remote/local CSS, page roles and expected blocks. `external_urls` includes the URLs embedded in CSS files.
- Limits of this fixture: an offline archive cannot express an HTTP 3xx redirect for a subresource or link, so meta refresh and script redirects stand in for redirect attempts; the WebKit/network policy must still be tested separately. A resource above the 64 MiB decoded limit is not committed: an uncompressed vector that large defeats the fixture size budget. Cover the size limit with generated-in-test data or unit-level bound checks. Both gaps are recorded in `security.not_representable`.

### `encodings.chm` (encoding page coverage)

Purpose: 23 small HTML pages, one per supported encoding (plus extra UTF-8 BOM and Windows-1252 punctuation pages), with known markers and raw byte hex for decoder checks. Locale `0x0409`.

- `/index.html` is a UTF-8 overview page and the default topic. `/toc.hhc` is UTF-8 with ASCII labels equal to encoding IDs. No HHK exists.
- Pages: `utf8.html`, `utf8-bom.html`, `utf16le.html`, `utf16be.html`, `windows-1250.html` ... `windows-1258.html`, `windows-1252-punctuation.html`, `koi8-r.html`, `koi8-u.html`, `ibm866.html`, `iso-8859-1.html`, `iso-8859-5.html`, `shift_jis.html`, `gb18030.html`, `big5.html`, `euc-kr.html`.
- Each page writes the whole HTML document in its encoding. UTF-16 pages carry a BOM and a matching `meta charset`; `utf8-bom.html` has a UTF-8 BOM and no declaration; other pages declare their encoding with `<meta charset="...">`.
- `encoding_pages[]`: `{path, encoding, codec, charset_label, bom, title, marker, marker_hex, sha256}`. `marker` is the exact Unicode paragraph text and `marker_hex` its raw bytes in that encoding. `raw_vectors[]`: `{encoding, text, bytes_hex}` across the 23 pages. Markers avoid non-encodable characters; for example Windows-1258 cannot encode all precomposed Vietnamese letters, so its marker is `Xin chào`, and Windows-1252 punctuation is a separate page covering bytes `0x80..0x9F`.

### `tolerant-sitemap.chm` (extra, ENC-05 parsing)

Purpose: isolate tolerant HTML Help sitemap parsing from encoding checks. UTF-8 pages, ASCII labels, locale `0x0409`, default topic `first.html`.

- `/toc.hhc` mixes lowercase and uppercase `li`, `ul` and `object` tags, omits every `</li>`, omits `</object>` on the second and fifth entries (0-based source order 1 and 4), and nests a list inside a group. `/index.hhk` uses the same variations.
- Expected tree: `Group one` -> `First page` `/first.html`, `Same title` `/first.html`, `Nested child` `/second.html`; `Group two` -> `Third page` `/third.html`, `Same title` `/second.html`.
- Keywords: `alpha` -> `/first.html`, `/third.html`; `beta` -> `/second.html`; `gamma` -> `/first.html`; `same title` -> `/second.html`.

### `attachments.chm` (binary attachments)

Purpose: attachment regression. `/index.html` holds Russian text and relative links to binary archive members that must never be rendered or transcoded as article text. Locale `0x0419`, default topic `index.html`, title `Chim attachments fixture`.

- `/index.html` (UTF-8, declared, 703 bytes, title/heading `Вложения`): contains `files/sample.7z` and `files/archive.zip` in relative `<a href>` links plus a local link back to `index.html`. Link labels are exact: `Скачать пример 7z` (`id="link-sample-7z"`, `/files/sample.7z`), `Скачать архив ZIP` (`id="link-archive-zip"`, `/files/archive.zip`), `Главная страница` (`id="link-home"`, `/index.html`). Paragraph text includes `На этой странице собраны вложения книги. Это двоичные файлы, а не текстовые статьи` and mentions `вложения`, `двоичные файлы`.
- `/toc.hhc` and `/index.hhk` (UTF-8, declared): tree `Вложения` group -> `Главная` `/index.html`; keywords `вложение` -> `/index.html`, `архив` -> `/index.html`.
- `/files/sample.7z` (normal member, 89 bytes, SHA-256 `8821cf686eafdaee005de332d2ca62141dff51ea8a1beebc2ec9dfbbc4ceba63`): starts `37 7A BC AF 27 1C 00 04` (7z signature + version), then a CRC-valid start header (`NextHeaderOffset = 32`, `NextHeaderSize`, `NextHeaderCRC`) and a deterministic next header containing non-UTF-8 bytes (`FF FE 80 C0 AF`, `0x80..0x8F`, `0xF8..0xFF`). It is not a readable archive and does not decode as UTF-8.
- `/files/archive.zip` (normal member, 159 bytes, SHA-256 `ef4b643365e71f9ae19c179a5099448f30f28a598d86a05b2f9f89e3ffb5deae`): stored single-entry ZIP starting `50 4B 03 04`, with local header, central directory (`PK\x01\x02`) and EOCD (`PK\x05\x06`), fixed 2020-01-01 timestamp. Entry `inside.txt` contains the ASCII line `Chim synthetic attachment payload.` followed by bytes `FF FE 80 C0 AF`; the ZIP passes CRC checks and is not valid UTF-8.
- Manifest `attachments`: `page` (`/index.html`), `links[]` (`label`, `href`, `member`, `anchor_id`), `additional_local_link`, `binary_members[]` (`path`, `size`, `sha256`, `magic_hex`, `format`, `renderable: false`, `valid_utf8: false`, `expected_mime_type`, `suggested_mime_type`, `must_serve_bytes_untouched: true`; ZIP entries listed) and `expectation`.
- Current web-layer MIME fallback is `application/octet-stream` for `.7z` and `.zip`; `suggested_mime_type` records `application/x-7z-compressed` and `application/zip` in case the web layer adds specific archive types. Serving the exact member bytes untouched with a binary content type satisfies the fixture; decoding them as HTML or text, transcoding them, or replacing bytes does not.
- No external tools are needed: `validate_fixtures.py` checks the 7z CRCs and opens the ZIP through Python's `zipfile` (`inside.txt`, CRC valid, magic bytes, non-UTF-8), and CHMLib extracts both binary members with matching SHA-256.

### Malformed vectors (`manifest.malformed[]`)

| File | Bytes | Behaviour |
| --- | ---: | --- |
| `corrupt-not-chm.chm` | 1,536 | ASCII text, no ITSF signature; CHMLib rejects it at open |
| `empty.chm` | 0 | zero-length file; CHMLib rejects it at open |
| `truncated.chm` | 4,096 | first 4096 bytes of `mixed-utf8-pages-cp1251-nav.chm`; ITSF/ITSP headers parse, the PMGL block is cut mid-entry; CHMLib opens the handle but enumeration and extraction fail with `*** ERROR ***` and extract no files |

`truncated.chm` records `derived_from`, `truncated_length` and `source_size`. Regenerating the source fixture changes the truncated vector and its hashes.

## Notes and gaps

- Binary keyword-index BTree files (`$WWKeywordLinks/*`) are not generated. `binary-contents.chm` therefore has Contents but no Index; hide the Index section for it. Multi-target keywords appear in `mixed-*`, `legacy-entities` and `tolerant-sitemap` HHK files, each as one `<OBJECT>` with several `<Local>` params.
- No fixture targets Windows `hh.exe` or a Windows HTML Help viewer. Validation uses CHMLib, the reader Chim pins, plus an independent raw parser. All archives use the real ITSF/ITSP/PMGL and MSCompressed layout rather than an uncompressed-section shortcut.
- CHMLib's `enumchm` and `extractchm` do not hide `.hhk` files or other special entries. `enumchm` lists `/index.hhk` and `/#SYSTEM` and friends; `extractchm` extracts them too. Only `::DataSpace...` meta entries are omitted from extraction. HHK presence is therefore checked both in raw PMGL entries, in `enumchm` output, and by extracted bytes.
- CHMLib's LZX decoder always asks for a full 32,768-byte reset-table block, so the last stored LZX block is zero-padded. The true member sizes and hashes come from the PMGL entries and the unpadded `uncompressed_len`.
- CHMLib's decompressor keeps `R0..R2` and the LZX window across blocks until the reset interval. The writer resets every block, which keeps each stored block independent and therefore easy to verify.
- Manifest `articles[].title` for `/no-title.html` is null; use `expected_fallback_articles` or `title_source` when a display string is needed.
- Run the generator with Python 3.10 or newer. Nothing in the committed fixture set depends on the Python version or on platform byte order.
