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
| `make test` | PASS: 234 tests, 0 failures | `build/logs/lead-make-test-final.log`; Debug arm64 app-hosted XCTest |
| `make test-reference` | PASS: 4 tests, 0 failures | `build/logs/lead-test-reference.log`; fixture size and SHA-256 validated before the focused test run |
| Synthetic fixtures | PASS | `python3 Tests/FixtureTools/validate_fixtures.py`: 10 valid CHM files, 3 malformed vectors, deterministic regeneration, CHMLib extraction hashes |
| Web runtime probe | PASS | `build/web-probe/final/probe.out`: zero remote requests, JavaScript disabled, CSP and content rules enforced, find/zoom/scroll/navigation policy exercised |
| Archive AddressSanitizer run | PASS: 12 tests, 0 reports | `build/archive-check/logs/asan-tests.log`; pre-final snapshot, C code unchanged after explicit casts |
| Encoding isolated suite | PASS: 45 tests, 0 failures | 21 encoding, 9 legacy entity, 15 navigation tests, including 200,000-node and cyclic binary TOC budget cases |
| Document concurrency harness | PASS | `build/logs/concurrency-harness-run3.log` and new canonical regression tests |
| Functional QA | PASS for engine/encoding/compatibility/security evidence | Independent extraction, fixture validation, web probe rerun, code and log review; no P0/P1 functional defect |
| Code/architecture QA | PASS after corrections | P1 concurrency races fixed and independently re-reviewed; binary TOC budgets, noscript visible text and extensionless page classification corrected |

Test suites in the canonical run: AppState 21, Archive 13, CHIM MIME 3, Scheme Handler 11, Document Engine 26, Encoding 21, Legacy Entity 9, Localization 10, Navigation 15, Recent Documents 12, Search 11, Settings 19, URL Resolver 45, Web Security Policy 18.

## Signed and unsigned artifacts

Filled by the final release build verification. See the delivery report for exact timestamps and digests.

| Artifact | Architecture | Signature | DMG |
| --- | --- | --- | --- |
| `build/Chim_UNSIGNED.app` | arm64 | Diagnostic, no Apple identity, never promoted | `build/Chim_0.1.0_arm64_UNSIGNED.dmg` |
| `build/Chim_arm64.app` | arm64 | Apple Development, hardened runtime, App Sandbox | `build/Chim_0.1.0_arm64.dmg` |
| `build/Chim_universal.app` | arm64 + x86_64 | Apple Development, hardened runtime, App Sandbox | `build/Chim_0.1.0_universal.dmg` |

Final verification must confirm for each app: bundle ID `com.nikitaparfenovich.Chim`, version `0.1.0` build `1`, icon `AppIcon.icns`, MIT license and complete third-party notices, expected `lipo` slices, valid strict code signature and matching Team ID for signed builds, exact mounted DMG contents. Unsigned artifacts must never satisfy a signed package target.

## Runtime UI smoke

- Clean preferences: one English welcome window at 1040 x 720 points; no restored welcome accumulation.
- File panel: pinned reference replaces the welcome window; decoded Contents, article, title and heading render correctly.
- Geometry: sidebar divider 259.5 points (~260), five toolbar controls: sidebar toggle, Back, Forward, Home, Search.
- Navigation: group click toggles expansion; topic selection updates page and sidebar; Back restores the introduction, selection and expanded groups.
- Search: book search finds six hits for Cyrillic `просмотрщик`, including the introduction; Escape restores Contents. Page find highlights the Cyrillic term.
- Encoding menu: Document `Automatic (Windows-1251)`, Contents & Index `Automatic (Windows-1251)`, Page `Windows-1251`; Reset disabled in automatic state; named choices listed.
- Settings and About: single reused native Settings window; runtime English to Russian and back updates settings, existing document toolbar/menu labels in place without altering book text. About shows the original app icon, localized version/build and license panel.
- Zoom In via View enlarged the current article and preserved sidebar geometry; Actual Size and zoom model behavior covered by tests.
- Final signed App Sandbox smoke: see delivery report.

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
