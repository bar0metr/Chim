# Release checklist

## Environment

| Item | Value |
| --- | --- |
| Build host | MacBook, Apple silicon (`arm64`) |
| Host OS | macOS 27.2.1 (26B131) |
| Xcode | 27.2 (27B52), full Xcode selected |
| Deployment target | macOS 14.0 |
| Swift language mode | Swift 6, complete strict concurrency |
| Signing identity | One eligible Apple Development identity; Team ID derived from certificate subject OU |
| Intel execution | Not run: no Intel hardware available. Universal `x86_64` slice verified statically. |
| Public distribution | Not performed: Apple Development builds are not Developer ID signed or notarized. |

## Reference fixture

| Item | Value |
| --- | --- |
| File | `build/fixtures/Viewer.Russian.chm` (outside Git and app bundles) |
| Size | 44,870 bytes |
| SHA-256 | `f084418262a7048812c442fd2773c760c90e5473334cb3d7973664a728f5d5a3` |
| Locale | `/#SYSTEM` locale `0x0419` |
| Default topic | `Introduction.html` |
| Sitemap | `Table of Contents.hhc` |
| Result | PASS: exact 17 nodes, 4 groups, 13 linked topics; decoded labels and targets; introduction title/heading; Cyrillic search; Contacts then Back restoration |

## Automated verification

| Check | Result | Evidence |
| --- | --- | --- |
| `make lint` | PASS | Shell, plist, entitlements, project/scheme, no process execution, EN/RU catalog parity, licenses and release wiring |
| `make test` | PASS: 254 tests, 0 failures | `build/logs/lead-window-test.log`; Debug arm64 app-hosted XCTest |
| `make test-reference` | PASS: 4 tests, 0 failures | `build/logs/lead-window-test-reference.log`; fixture size and SHA-256 validated before the focused test run |
| Synthetic fixtures | PASS | `python3 Tests/FixtureTools/validate_fixtures.py`: 11 valid CHM files, 3 malformed vectors, deterministic regeneration, CHMLib extraction hashes |
| Web runtime probe | PASS | `build/web-probe/final/probe.out`: zero remote requests, JavaScript disabled, CSP and content rules enforced, find/zoom/scroll/navigation policy exercised |
| Archive AddressSanitizer run | PASS: 12 tests, 0 reports | `build/archive-check/logs/asan-tests.log`; pre-final snapshot, C code unchanged after explicit casts |
| Encoding isolated suite | PASS: 48 tests, 0 failures | 22 encoding, 11 legacy entity, 15 navigation tests, including oszone legacy labels and 200,000-node/cyclic binary TOC budget cases |
| Document concurrency harness | PASS | `build/logs/concurrency-harness-run3.log` and new canonical regression tests |
| Functional QA | PASS for engine/encoding/compatibility/security evidence | Independent extraction, fixture validation, web probe rerun, code and log review; no P0/P1 functional defect |
| Code/architecture QA | PASS after corrections | P1 concurrency races fixed and independently re-reviewed; binary TOC budgets, noscript visible text and extensionless page classification corrected |

Test suites in the canonical run: AppState 32, Archive 13, CHIM MIME 7, Scheme Handler 12, Document Engine 27, Encoding 22, Legacy Entity 11, Localization 10, Navigation 15, Recent Documents 12, Search 11, Settings 19, URL Resolver 45, Web Security Policy 18.

## Signed and unsigned artifacts

All artifacts were rebuilt after the final source freeze for the window-launch correction. They include `network.client` for WebKit's sandboxed helper processes and user-selected read-write access only for explicit attachment saves. Books are still opened through a read-only CHMLib handle.

| Artifact | Architecture | Signature | App size | DMG size | DMG SHA-256 |
| --- | --- | --- | --- | --- | --- |
| `build/Chim_arm64.app` / `build/Chim_0.1.0_arm64.dmg` | arm64 | Apple Development, hardened runtime, App Sandbox | executable 13:51:12, 3,657,344 bytes | 3,346,299 bytes | `87e1287eea4dce3b87884335363a1fbf3ddaed2e0b28a5da647a7c10f2371ec9` |
| `build/Chim_universal.app` / `build/Chim_0.1.0_universal.dmg` | arm64 + x86_64 | Apple Development, hardened runtime, App Sandbox | executable 13:53:52, 7,475,040 bytes | 4,516,606 bytes | `704e527cb02c5dee156f2703757070cc54c338ae4343a9326b06aed89147aebe` |
| `build/Chim_UNSIGNED.app` / `build/Chim_0.1.0_arm64_UNSIGNED.dmg` | arm64 | Diagnostic, no Apple identity, never promoted | executable 13:48:40, 3,659,496 bytes | 3,364,895 bytes | `e45506b6c6f35db1198e09432bdc33f04cac2168334b6e06bf1f7aa450ca9f3f` |

Verified for each app: bundle ID `com.nikitaparfenovich.Chim`, version `0.1.0` build `1`, icon `AppIcon.icns`, 1,075-byte MIT license, 46,360-byte complete third-party notices, copyright `Copyright © 2026 Nikita Parfenovich. MIT License.`, no debug trace strings in Release binaries, and expected `lipo` slices. Signed apps pass `codesign --verify --deep --strict`; identifier `com.nikitaparfenovich.Chim`, Authority `Apple Development`, TeamIdentifier matches the eligible certificate subject OU (the literal is intentionally not recorded in tracked files). Hardened runtime is recorded as Runtime Version 27.2.0. Sandbox entitlements are app-sandbox, user-selected read-write files (only for explicit save-panel destinations), app-scope bookmarks, and network.client for WebKit XPC; Apple Development also attaches the standard development `get-task-allow` entitlement. The unsigned app has no Apple Authority or TeamIdentifier and signed package targets reject it. Build, package and mount logs end in OK for all three DMGs; each volume contains `Chim.app` plus `Applications` pointing to `/Applications`.

## Runtime UI smoke

- Clean preferences: one English welcome window at 1040 x 720 points; no restored welcome accumulation.
- File panel: pinned reference replaces the welcome window; decoded Contents, article, title and heading render correctly.
- Geometry: sidebar divider 259.5 points (~260), five toolbar controls: sidebar toggle, Back, Forward, Home, Search.
- Navigation: group click toggles expansion; topic selection updates page and sidebar; Back restores the introduction, selection and expanded groups.
- Search: book search finds six hits for Cyrillic `просмотрщик`, including the introduction; Escape restores Contents. Page find highlights the Cyrillic term.
- Encoding menu: Document `Automatic (Windows-1251)`, Contents & Index `Automatic (Windows-1251)`, Page `Windows-1251`; Reset disabled in automatic state; named choices listed.
- Settings and About: single reused native Settings window; runtime English to Russian and back updates settings, existing document toolbar/menu labels in place without altering book text. About shows the original app icon, localized version/build and license panel.
- Zoom In via View enlarged the current article and preserved sidebar geometry; Actual Size and zoom model behavior covered by tests.
- Final signed arm64 app in App Sandbox: archive opens, WebView renders the CP1251 Russian article, title and heading `Введение`, sidebar divider 259.5 points, five toolbar controls. Home returns to the declared introduction. Quit and relaunch: one welcome window, then Open Recent resolves the security-scoped bookmark and renders the reference book again.
- Universal app contains both arm64 and x86_64 slices with valid signature and matching Team ID; only the arm64 slice was executed on this host.

## Real oszone archive regression

Tested against the local 525 MB `/Volumes/Data/Documents/oszone.archive.v1.2.chm` without copying it into Git or the app bundle. Its pages are UTF-8, while `TOC.hhc` is pure ASCII legacy-entity markup containing Windows-1251 bytes under locale `0x0419`. Automatic navigation detection now uses corroborated locale evidence for those runs, repairs all 59 eligible labels and yields 72 correct linked nodes with no empty or mojibake labels. The signed sandboxed app displays the corrected contents tree, including `До свидания`, `Документация OSzone`, `Форум`, `Microsoft Windows 8 и 8.1`, `Linux и FreeBSD` and `Разгон, охлаждение и моддинг`.

Attachment regression: `attachments.chm` is a committed synthetic fixture. Both a plain link click and the native context-menu Download Linked File item (`Загрузить файл по ссылке` in Russian) open `NSSavePanel`; cancel writes nothing, failure preserves an existing destination, and successful saves match archive member bytes. On the real oszone archive, `file/unattended.oszone.net.7z` is offered as `unattended.oszone.net.7z`; the saved 6,445,777-byte file matches the archive member SHA-256 (`5ab88cd2…`). That member is actually a PE32 Windows GUI executable, so Chim saves the original bytes untouched and never opens or executes them. Sandbox read-write access is required for the save panel and was verified in the final signed arm64 app.

## Window launch regression

Opening a `.chm` through the Finder association now creates only the document window. The initial SwiftUI window accepts the queued file launch instead of leaving an empty welcome beside a second window. Additional files still open one window each, an already-open path focuses its existing window, File → New Window creates one empty welcome window, and Dock reopen with no windows creates one welcome window.

Runtime checks on the updated Debug app: cold single file → 1 window; cold two files → 2; second distinct file while running → 2 total; explicit New Window → 3 total with one welcome; duplicate open → count unchanged; running process with zero windows opening a file → 1; Dock reopen without a file → 1 welcome. On the final signed arm64 build installed in `/Applications`, opening `attachments.chm` through its Finder association produced one window, a second associated file added one more window, and Command-N added exactly one empty welcome window. `AppStateTests` covers cold launch, later opens, explicit New Window, stray companion dismissal and zero-window recovery.

## Known residual limits

- Apple Development signatures are local development artifacts. Developer ID signing, hardened notarization, stapling and Gatekeeper verification require a separate release workflow and credentials.
- The `x86_64` slice is verified with `lipo`; macOS 14 Intel runtime behavior is untested on hardware.
- Synthetic CHM fixtures cover binary contents tables and text keyword indexes with multiple targets; they do not contain a native binary keyword-index BTree. Index is hidden when no usable keyword index exists.
- Resource sampling keeps at most 64 KiB of decoded evidence per page but currently reads the whole bounded resource before taking that prefix; the archive hard cap is 64 MiB. A bounded-prefix archive API is a future performance improvement.
- HTML security hardening currently runs on the main actor for a page and is applied twice (idempotently). Normal books remain responsive; very large single pages have avoidable extra work.
- The charset neutralizer uses a byte scanner rather than a full HTML tokenizer. Literal declaration-like text inside CSS or script raw text can be removed along with real declarations; rendered article text is otherwise unaffected in covered fixtures.
- HTTP(S) targets authored inside a sitemap or keyword index are recorded in `externalURLRequest` but the sidebar currently has no opener action for them. HTTP(S) links inside rendered articles open the default browser on deliberate activation.
- The original code is licensed under MIT; the project owner should confirm that license choice before public distribution. CHMLib and LZX terms are documented in the shipped third-party notices.

## Repository hygiene

- Local development notes are excluded through `.git/info/exclude`, never staged or bundled.
- Fixtures downloaded from third parties live only under ignored `build/fixtures`.
- Synthetic first-party fixtures, generator, notices, shared scheme, project and scripts are tracked.
- No credentials, local signing profiles, build products, DerivedData, logs, caches or diagnostic re-signed copies are tracked.
- No remote push is performed.
