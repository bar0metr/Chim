#!/bin/bash
# Static validation for Chim. Does not inspect signing credentials and works
# while app sources/catalogs are still landing: checks that need a not-yet
# present worker-owned file report "pending" instead of failing, but any file
# that exists is validated strictly.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
LOG_PREFIX="lint"

require_command bash
require_command plutil
require_command xcodebuild
require_command xmllint
require_command python3

PROJECT_DIR="$ROOT/macos/Chim.xcodeproj"
PBXPROJ="$PROJECT_DIR/project.pbxproj"
SCHEME_FILE="$PROJECT_DIR/xcshareddata/xcschemes/Chim.xcscheme"

# ---- Shell scripts ----------------------------------------------------------
log "checking shell scripts (bash -n, #!/bin/bash, strict mode, executable)"
shopt -s nullglob
SCRIPTS=("$ROOT"/scripts/*.sh)
[ "${#SCRIPTS[@]}" -gt 0 ] || die "no shell scripts found under scripts/"
for f in "${SCRIPTS[@]}"; do
  rel="${f#"$ROOT"/}"
  [ -x "$f" ] || die "script is not executable: $rel"
  [ "$(head -n 1 "$f")" = "#!/bin/bash" ] || die "script must start with #!/bin/bash: $rel"
  grep -q '^set -euo pipefail$' "$f" || die "script is missing 'set -euo pipefail': $rel"
  bash -n "$f" || die "bash syntax error in $rel"
done
log "OK (${#SCRIPTS[@]} scripts)"

# ---- Plists: syntax ---------------------------------------------------------
log "checking plist and entitlements syntax (plutil -lint)"
for f in "$ROOT"/macos/Config/*.plist "$ROOT"/macos/Config/*.entitlements; do
  [ -f "$f" ] || die "missing configuration file: ${f#"$ROOT"/}"
  plutil -lint "$f" >/dev/null || die "invalid plist: ${f#"$ROOT"/}"
done

# ---- Project, scheme, xcconfig, plists, entitlements (Python) --------------
log "checking Xcode project, shared scheme, xcconfig, Info.plist and entitlements"
CHIM_ROOT="$ROOT" python3 - <<'PY'
import json
import os
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

root = os.environ["CHIM_ROOT"]
cfg = os.path.join(root, "macos", "Config")


def fail(msg):
    print(f"lint: error: {msg}", file=sys.stderr)
    sys.exit(1)


def ok(msg):
    print(f"lint: {msg}")


def load_plist(path):
    with open(path, "rb") as fh:
        return plistlib.load(fh)


# --- xcconfig ---------------------------------------------------------------
xcconfig_path = os.path.join(cfg, "Chim.xcconfig")
xcconfig = {}
for raw in open(xcconfig_path, encoding="utf-8"):
    line = raw.split("//", 1)[0].strip()
    if not line or "=" not in line:
        continue
    key, value = line.split("=", 1)
    xcconfig[key.strip()] = value.strip()

expected_xcconfig = {
    "MACOSX_DEPLOYMENT_TARGET": "14.0",
    "SDKROOT": "macosx",
    "SWIFT_VERSION": "6.0",
    "SWIFT_STRICT_CONCURRENCY": "complete",
    "MARKETING_VERSION": "0.1.0",
    "CURRENT_PROJECT_VERSION": "1",
    "CHIM_BUNDLE_ID": "com.nikitaparfenovich.Chim",
    "CODE_SIGN_STYLE": "Automatic",
    "DEVELOPMENT_TEAM": "",
    "ONLY_ACTIVE_ARCH": "NO",
    "ENABLE_HARDENED_RUNTIME": "YES",
}
for key, value in expected_xcconfig.items():
    if xcconfig.get(key) != value:
        fail(f"Config/Chim.xcconfig: {key} must be '{value}' (got {xcconfig.get(key)!r})")
if xcconfig.get("DEVELOPMENT_TEAM"):
    fail("Config/Chim.xcconfig must not commit a DEVELOPMENT_TEAM")
ok("Config/Chim.xcconfig (macOS 14.0, Swift 6 strict concurrency, automatic signing, empty team)")

# --- Info.plist -------------------------------------------------------------
info = load_plist(os.path.join(cfg, "Info.plist"))
expected_info = {
    "CFBundleDevelopmentRegion": "en",
    "CFBundleDisplayName": "Chim",
    "CFBundleExecutable": "$(EXECUTABLE_NAME)",
    "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
    "CFBundleName": "Chim",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
    "LSApplicationCategoryType": "public.app-category.reference",
    "LSMinimumSystemVersion": "$(MACOSX_DEPLOYMENT_TARGET)",
    "NSPrincipalClass": "NSApplication",
}
for key, value in expected_info.items():
    if info.get(key) != value:
        fail(f"Info.plist: {key} must be {value!r} (got {info.get(key)!r})")
if info.get("CFBundleLocalizations") != ["en", "ru"]:
    fail(f"Info.plist: CFBundleLocalizations must be exactly [en, ru] (got {info.get('CFBundleLocalizations')!r})")
if info.get("LSMinimumSystemVersion") != "$(MACOSX_DEPLOYMENT_TARGET)":
    fail("Info.plist: LSMinimumSystemVersion must be driven by MACOSX_DEPLOYMENT_TARGET")
if info.get("NSHighResolutionCapable") is not True:
    fail("Info.plist: NSHighResolutionCapable must be true")
if info.get("LSUIElement") is not False:
    fail("Info.plist: LSUIElement must be explicitly false")
copyright_text = info.get("NSHumanReadableCopyright", "")
if not isinstance(copyright_text, str) or not copyright_text.strip():
    fail("Info.plist: NSHumanReadableCopyright must be a non-empty string")
if "NSAppTransportSecurity" in info:
    fail("Info.plist: unexpected NSAppTransportSecurity (the app is offline and uses a custom WKURLSchemeHandler)")

docs = info.get("CFBundleDocumentTypes")
if not isinstance(docs, list) or not docs:
    fail("Info.plist: CFBundleDocumentTypes must declare the .chm viewer type")
doc = None
for candidate in docs:
    if "com.microsoft.chm" in candidate.get("LSItemContentTypes", []):
        doc = candidate
        break
if doc is None:
    fail("Info.plist: no CFBundleDocumentTypes entry handles com.microsoft.chm")
if doc.get("CFBundleTypeRole") != "Viewer":
    fail(f"Info.plist: .chm document role must be Viewer (got {doc.get('CFBundleTypeRole')!r})")
if doc.get("LSHandlerRank") != "Alternate":
    fail(f"Info.plist: .chm LSHandlerRank must be Alternate (got {doc.get('LSHandlerRank')!r})")
if "chm" not in doc.get("CFBundleTypeExtensions", []):
    fail("Info.plist: .chm document type must list the chm extension")

utis = list(info.get("UTImportedTypeDeclarations", [])) + list(info.get("UTExportedTypeDeclarations", []))
uti = next((u for u in utis if u.get("UTTypeIdentifier") == "com.microsoft.chm"), None)
if uti is None:
    fail("Info.plist: com.microsoft.chm must be declared in UTImportedTypeDeclarations (or UTExportedTypeDeclarations)")
if "public.data" not in uti.get("UTTypeConformsTo", []):
    fail("Info.plist: com.microsoft.chm must conform to public.data")
tags = uti.get("UTTypeTagSpecification", {})
if "chm" not in tags.get("public.filename-extension", []):
    fail("Info.plist: com.microsoft.chm tag specification must map the chm extension")
ok("Info.plist (final values, .chm Viewer/Alternate document type and imported UTI)")

# --- Entitlements -----------------------------------------------------------
ent = load_plist(os.path.join(cfg, "Chim.entitlements"))
required_entitlements = [
    "com.apple.security.app-sandbox",
    "com.apple.security.files.user-selected.read-write",
    "com.apple.security.files.bookmarks.app-scope",
    # WebKit's out-of-process WebContent/GPU services inherit the host App
    # Sandbox and cannot complete their XPC handshake without outgoing-network
    # client permission, even for local chim:// content. The app never opens
    # sockets itself: offline behaviour is enforced by the custom scheme
    # handler, disabled JavaScript, WKContentRuleList/CSP and navigation policy.
    "com.apple.security.network.client",
]
for key in required_entitlements:
    if ent.get(key) is not True:
        fail(f"Chim.entitlements: {key} must be true")
allowed_entitlements = set(required_entitlements) | {"com.apple.security.files.bookmarks.document-scope"}
for key in sorted(ent):
    if key not in allowed_entitlements:
        fail(f"Chim.entitlements: unexpected entitlement {key!r} (allowed: sandbox, read/write user-selected files for explicit saves, app-scope bookmarks, network.client for WebKit XPC)")
for forbidden in ("com.apple.security.network.server", "com.apple.security.cs.allow-jit",
                  "com.apple.security.cs.allow-unsigned-executable-memory",
                  "com.apple.security.automation.apple-events"):
    if forbidden in ent:
        fail(f"Chim.entitlements: forbidden entitlement {forbidden!r}")
test_ent = load_plist(os.path.join(cfg, "TestHost.entitlements"))
if test_ent.get("com.apple.security.app-sandbox") is True:
    fail("TestHost.entitlements must not enable App Sandbox (tests read repository fixtures by path)")
if test_ent:
    fail(f"TestHost.entitlements must stay empty for the local test host (found keys: {sorted(test_ent)})")
ok("Chim.entitlements (sandbox + read/write user-selected files for explicit saves + app-scope bookmarks + network.client strictly for WebKit XPC; books opened O_RDONLY; offline enforced by scheme handler/JS-off/CSP; no server/JIT/shell)")

# --- pbxproj ----------------------------------------------------------------
pbx_json = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", os.path.join(root, "macos", "Chim.xcodeproj", "project.pbxproj")])
data = json.loads(pbx_json)
objs = data["objects"]
if "rootObject" not in data or data["rootObject"] not in objs:
    fail("project.pbxproj: rootObject missing")
project = objs[data["rootObject"]]
if project.get("isa") != "PBXProject":
    fail("project.pbxproj: rootObject is not a PBXProject")

targets = {}
for tid in project.get("targets", []):
    targets[objs[tid]["name"]] = tid
for required_target in ("Chim", "ChimTests"):
    if required_target not in targets:
        fail(f"project.pbxproj: missing target {required_target}")
app = objs[targets["Chim"]]
tests = objs[targets["ChimTests"]]
if app.get("productType") != "com.apple.product-type.application":
    fail("project.pbxproj: Chim must be an application target")
if tests.get("productType") != "com.apple.product-type.bundle.unit-test":
    fail("project.pbxproj: ChimTests must be a unit-test bundle target")

sync_groups = {}
for oid, obj in objs.items():
    if obj.get("isa") == "PBXFileSystemSynchronizedRootGroup":
        sync_groups[obj.get("path", "")] = oid
for required_group in ("Chim", "ChimTests"):
    if required_group not in sync_groups:
        fail(f"project.pbxproj: missing PBXFileSystemSynchronizedRootGroup for {required_group}/**")
if sync_groups["Chim"] not in app.get("fileSystemSynchronizedGroups", []):
    fail("project.pbxproj: synchronized Chim group is not attached to the Chim target")
if sync_groups["ChimTests"] not in tests.get("fileSystemSynchronizedGroups", []):
    fail("project.pbxproj: synchronized ChimTests group is not attached to the ChimTests target")


def phases_by_isa(target, isa):
    found = [p for p in target.get("buildPhases", []) if objs[p].get("isa") == isa]
    if len(found) != 1:
        fail(f"project.pbxproj: target {target.get('name')} must have exactly one {isa} (got {len(found)})")
    return found[0]


app_sources = phases_by_isa(app, "PBXSourcesBuildPhase")
tests_sources = phases_by_isa(tests, "PBXSourcesBuildPhase")
phases_by_isa(app, "PBXResourcesBuildPhase")
phases_by_isa(app, "PBXFrameworksBuildPhase")
phases_by_isa(tests, "PBXResourcesBuildPhase")
phases_by_isa(tests, "PBXFrameworksBuildPhase")

compiled_c = []
for build_file_id in objs[app_sources].get("files", []):
    build_file = objs[build_file_id]
    file_ref = objs[build_file["fileRef"]]
    compiled_c.append(file_ref.get("path"))
for required_c in ("chm_lib.c", "lzx.c"):
    if required_c not in compiled_c:
        fail(f"project.pbxproj: {required_c} is not in the Chim target Compile Sources phase")
if compiled_c.count("chm_lib.c") != 1 or compiled_c.count("lzx.c") != 1:
    fail(f"project.pbxproj: duplicate CHMLib compile entries: {compiled_c}")
# The synchronized Chim root group must not also contain ThirdParty/CHMLib.
if any("ThirdParty" in path for path in sync_groups):
    fail("project.pbxproj: CHMLib must stay explicit (not a synchronized group) so .c membership is deterministic")


def configs_for(obj):
    cl = objs[obj["buildConfigurationList"]]
    return {objs[c]["name"]: c for c in cl["buildConfigurations"]}


proj_cfgs = configs_for(project)
app_cfgs = configs_for(app)
test_cfgs = configs_for(tests)
for label, configs in (("project", proj_cfgs), ("Chim", app_cfgs), ("ChimTests", test_cfgs)):
    if set(configs) != {"Debug", "Release"}:
        fail(f"project.pbxproj: {label} must define Debug and Release configurations")

for name, cid in proj_cfgs.items():
    conf = objs[cid]
    base = conf.get("baseConfigurationReference")
    if not base or objs[base].get("path") != "Chim.xcconfig":
        fail(f"project.pbxproj: project {name} configuration must use Config/Chim.xcconfig")
    bs = conf.get("buildSettings", {})
    if bs.get("ONLY_ACTIVE_ARCH") != "NO":
        fail(f"project.pbxproj: project {name} must set ONLY_ACTIVE_ARCH = NO")

for name, cid in app_cfgs.items():
    bs = objs[cid].get("buildSettings", {})
    expected_app_settings = {
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "Config/Info.plist",
        "CODE_SIGN_ENTITLEMENTS": "Config/Chim.entitlements",
        "PRODUCT_BUNDLE_IDENTIFIER": "$(CHIM_BUNDLE_ID)",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    }
    for key, value in expected_app_settings.items():
        if bs.get(key) != value:
            fail(f"project.pbxproj: Chim {name} {key} must be {value!r} (got {bs.get(key)!r})")
    for setting in ("SWIFT_INCLUDE_PATHS", "HEADER_SEARCH_PATHS"):
        values = bs.get(setting, [])
        if not any("ThirdParty/CHMLib" in item for item in values):
            fail(f"project.pbxproj: Chim {name} {setting} must include $(SRCROOT)/ThirdParty/CHMLib")
    if bs.get("SWIFT_OBJC_BRIDGING_HEADER"):
        fail("project.pbxproj: CHMLib is a Clang module (module.modulemap); SWIFT_OBJC_BRIDGING_HEADER must not be set")

for name, cid in test_cfgs.items():
    bs = objs[cid].get("buildSettings", {})
    if bs.get("TEST_HOST") != "$(BUILT_PRODUCTS_DIR)/Chim.app/Contents/MacOS/Chim":
        fail(f"project.pbxproj: ChimTests {name} TEST_HOST must point at Chim.app/Contents/MacOS/Chim")
    if bs.get("BUNDLE_LOADER") != "$(TEST_HOST)":
        fail(f"project.pbxproj: ChimTests {name} BUNDLE_LOADER must be $(TEST_HOST)")
    if bs.get("PRODUCT_BUNDLE_IDENTIFIER") != "$(CHIM_BUNDLE_ID).tests":
        fail(f"project.pbxproj: ChimTests {name} PRODUCT_BUNDLE_IDENTIFIER must be $(CHIM_BUNDLE_ID).tests")
    if bs.get("GENERATE_INFOPLIST_FILE") != "YES":
        fail(f"project.pbxproj: ChimTests {name} must generate its Info.plist")
    for setting in ("SWIFT_INCLUDE_PATHS", "HEADER_SEARCH_PATHS"):
        values = bs.get(setting, [])
        if not any("ThirdParty/CHMLib" in item for item in values):
            fail(f"project.pbxproj: ChimTests {name} {setting} must include $(SRCROOT)/ThirdParty/CHMLib (import Chim transitively loads CHMLib)")

deps = [objs[d] for d in tests.get("dependencies", [])]
if not any(dep.get("target") == targets["Chim"] for dep in deps):
    fail("project.pbxproj: ChimTests must depend on the Chim target")

for oid, obj in objs.items():
    isa = obj.get("isa")
    if isa in ("XCRemoteSwiftPackageReference", "XCLocalSwiftPackageReference", "XCSwiftPackageProductDependency"):
        fail(f"project.pbxproj: Swift package reference is not allowed ({isa})")
    if isa == "XCBuildConfiguration":
        team = obj.get("buildSettings", {}).get("DEVELOPMENT_TEAM")
        if team:
            fail(f"project.pbxproj: DEVELOPMENT_TEAM must not be committed (found {team!r} in {obj.get('name')})")
ok("project.pbxproj (targets, sync groups, CHMLib Compile Sources, settings, no SPM/team)")

# --- Shared scheme ----------------------------------------------------------
scheme_path = os.path.join(root, "macos", "Chim.xcodeproj", "xcshareddata", "xcschemes", "Chim.xcscheme")
subprocess.check_call(["xmllint", "--noout", scheme_path])
scheme = ET.parse(scheme_path).getroot()
if scheme.tag != "Scheme":
    fail("Chim.xcscheme: root element must be Scheme")


def refs(node):
    return node.findall(".//BuildableReference")


build_refs = []
for entry in scheme.findall("./BuildAction/BuildActionEntries/BuildActionEntry"):
    for ref in refs(entry):
        build_refs.append(ref)
names = {(r.get("BlueprintName"), r.get("BlueprintIdentifier")) for r in build_refs}
if ("Chim", targets["Chim"]) not in names:
    fail("Chim.xcscheme: BuildAction does not build the Chim target")
if ("ChimTests", targets["ChimTests"]) not in names:
    fail("Chim.xcscheme: BuildAction does not build the ChimTests target")
test_refs = scheme.findall("./TestAction/Testables/TestableReference/BuildableReference")
if not any(r.get("BlueprintName") == "ChimTests" and r.get("BlueprintIdentifier") == targets["ChimTests"]
           and r.get("BuildableName") == "ChimTests.xctest" for r in test_refs):
    fail("Chim.xcscheme: TestAction must run ChimTests")
launch_refs = scheme.findall("./LaunchAction/BuildableProductRunnable/BuildableReference")
if not any(r.get("BlueprintName") == "Chim" and r.get("BlueprintIdentifier") == targets["Chim"] for r in launch_refs):
    fail("Chim.xcscheme: LaunchAction must launch Chim.app")
for ref in refs(scheme):
    container = ref.get("ReferencedContainer", "")
    if not container.startswith("container:Chim.xcodeproj"):
        fail(f"Chim.xcscheme: unexpected referenced container {container!r}")
test_action = scheme.find("./TestAction")
if test_action.get("buildConfiguration") != "Debug":
    fail("Chim.xcscheme: TestAction must use Debug")
if test_action.get("shouldUseLaunchSchemeArgsEnv") != "NO":
    fail("Chim.xcscheme: TestAction shouldUseLaunchSchemeArgsEnv must be NO so TestAction environment variables are used")
env_vars = {e.get("key"): e for e in test_action.findall("./EnvironmentVariables/EnvironmentVariable")}
for key in ("CHIM_REFERENCE_FIXTURE", "CHIM_REFERENCE_SHA256", "CHIM_REFERENCE_SIZE"):
    var = env_vars.get(key)
    if var is None:
        fail(f"Chim.xcscheme: TestAction is missing environment variable {key}")
    if var.get("value") != "$(" + key + ")":
        fail(f"Chim.xcscheme: {key} must expand the build setting $({key}) (got {var.get('value')!r})")
    if var.get("isEnabled") != "YES":
        fail(f"Chim.xcscheme: environment variable {key} must be enabled")
ok("shared scheme Chim.xcscheme (BuildAction, TestAction Debug -> ChimTests with reference env, LaunchAction)")

# --- No remote SPM references anywhere in project/config --------------------
spm_pattern = re.compile(r"XCRemoteSwiftPackageReference|XCSwiftPackageProductDependency|repositoryURL\s*=")
for base in (os.path.join(root, "macos", "Chim.xcodeproj"), cfg):
    for dirpath, _dirnames, filenames in os.walk(base):
        for filename in filenames:
            path = os.path.join(dirpath, filename)
            try:
                text = open(path, encoding="utf-8", errors="ignore").read()
            except OSError:
                continue
            if spm_pattern.search(text):
                fail(f"remote Swift package reference found in {os.path.relpath(path, root)}")
resolved = os.path.join(root, "macos", "Chim.xcodeproj", "project.xcworkspace", "xcshareddata", "swiftpm", "Package.resolved")
if os.path.exists(resolved):
    pins = json.load(open(resolved, encoding="utf-8"))
    if pins.get("pins") or pins.get("objects"):
        fail("Package.resolved contains package pins; Chim must not depend on remote packages")

# --- No committed team IDs in build infrastructure --------------------------
team_pattern = re.compile(r"DEVELOPMENT_TEAM\s*[=:]\s*[A-Z0-9]{10}\b")
for rel in ("Makefile", "macos/Config/Chim.xcconfig", "macos/Config/Info.plist",
            "macos/Chim.xcodeproj/project.pbxproj",
            "macos/Chim.xcodeproj/xcshareddata/xcschemes/Chim.xcscheme"):
    path = os.path.join(root, rel)
    if os.path.exists(path) and team_pattern.search(open(path, encoding="utf-8").read()):
        fail(f"hard-coded DEVELOPMENT_TEAM value found in {rel}")
for filename in os.listdir(os.path.join(root, "scripts")):
    path = os.path.join(root, "scripts", filename)
    if os.path.isfile(path) and team_pattern.search(open(path, encoding="utf-8", errors="ignore").read()):
        fail(f"hard-coded DEVELOPMENT_TEAM value found in scripts/{filename}")
ok("no remote package references and no committed team IDs")
PY

# ---- xcodebuild -list -------------------------------------------------------
log "checking xcodebuild -list"
LIST_OUT="$(xcodebuild -list -project "$PROJECT_DIR" 2>&1)" || {
  printf '%s\n' "$LIST_OUT" >&2
  die "xcodebuild -list failed"
}
printf '%s\n' "$LIST_OUT" | grep -Eq '^[[:space:]]+Chim$' || die "xcodebuild -list does not report the Chim target"
printf '%s\n' "$LIST_OUT" | grep -Eq '^[[:space:]]+ChimTests$' || die "xcodebuild -list does not report the ChimTests target"
if ! printf '%s\n' "$LIST_OUT" | awk '/^[[:space:]]*Schemes:/{found=1; next} found && /^[[:space:]]+Chim[[:space:]]*$/{ok=1} END{exit !ok}'; then
  die "xcodebuild -list does not list the shared Chim scheme"
fi
log "OK (xcodebuild -list reports Chim, ChimTests and scheme Chim)"

# ---- Swift source hygiene ---------------------------------------------------
log "checking app Swift sources for runtime process execution"
python3 - "$ROOT" <<'PY'
import os
import re
import sys

root = sys.argv[1]
src_root = os.path.join(root, "macos", "Chim")
swift_files = []
for dirpath, _dirnames, filenames in os.walk(src_root):
    for filename in filenames:
        if filename.endswith(".swift"):
            swift_files.append(os.path.join(dirpath, filename))
if not swift_files:
    print("lint: pending: no Swift files under macos/Chim yet; skipping process-execution scan")
    sys.exit(0)


def strip_swift(text):
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r'"""(?:.|\n)*?"""', '""', text)
    text = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', text)
    text = re.sub(r"//[^\n]*", "", text)
    return text


patterns = [
    re.compile(r"(?<!\w)(Process|NSTask|popen|posix_spawn|posix_spawnp|fork|vfork|execl|execle|execlp|execv|execve|execvp|execvP)\s*\("),
    re.compile(r"(?<![.\w])system\s*\("),
    re.compile(r"(?<!\w)(Darwin|Glibc|Foundation)\.system\s*\("),
]
violations = []
for path in sorted(swift_files):
    original = open(path, encoding="utf-8", errors="replace").read()
    stripped = strip_swift(original)
    for pattern in patterns:
        for match in pattern.finditer(stripped):
            line = stripped.count("\n", 0, match.start()) + 1
            violations.append(f"{os.path.relpath(path, root)}:{line}: {match.group(0).strip()}")
if violations:
    for violation in violations:
        print(f"lint: error: runtime process execution is forbidden: {violation}", file=sys.stderr)
    sys.exit(1)
print(f"lint: OK ({len(swift_files)} Swift files; no runtime process execution)")
PY

# ---- String catalog parity --------------------------------------------------
log "checking EN/RU string catalog parity"
python3 - "$ROOT" <<'PY'
import json
import os
import sys

root = sys.argv[1]
catalog_path = os.path.join(root, "macos", "Chim", "Resources", "Localizable.xcstrings")
if not os.path.exists(catalog_path):
    print("lint: pending: macos/Chim/Resources/Localizable.xcstrings not present yet; skipping parity check")
    sys.exit(0)
try:
    with open(catalog_path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:  # noqa: BLE001
    print(f"lint: error: Localizable.xcstrings is not valid JSON: {exc}", file=sys.stderr)
    sys.exit(1)
if data.get("sourceLanguage") != "en":
    print(f"lint: error: Localizable.xcstrings sourceLanguage must be en (got {data.get('sourceLanguage')!r})", file=sys.stderr)
    sys.exit(1)
strings = data.get("strings")
if not isinstance(strings, dict) or not strings:
    print("lint: error: Localizable.xcstrings has no strings table", file=sys.stderr)
    sys.exit(1)


def translation_ok(unit):
    if not isinstance(unit, dict):
        return False
    if "stringUnit" in unit:
        su = unit["stringUnit"]
        return isinstance(su, dict) and isinstance(su.get("value"), str) and su["value"].strip() != ""
    if "variations" in unit:
        variations = unit["variations"]
        if not isinstance(variations, dict) or not variations:
            return False
        for group in variations.values():
            if not isinstance(group, dict) or not group:
                return False
            for case_unit in group.values():
                if not translation_ok(case_unit):
                    return False
        return True
    return False


errors = []
for key, entry in strings.items():
    if not isinstance(entry, dict):
        errors.append(f"key {key!r}: entry must be an object")
        continue
    localizations = entry.get("localizations", {})
    if entry.get("shouldTranslate") is False and not localizations:
        continue
    if not isinstance(localizations, dict):
        errors.append(f"key {key!r}: localizations must be an object")
        continue
    locales = set(localizations)
    if locales != {"en", "ru"}:
        errors.append(f"key {key!r}: expected exactly en and ru localizations, got {sorted(locales)}")
        continue
    for locale in ("en", "ru"):
        if not translation_ok(localizations[locale]):
            errors.append(f"key {key!r}: {locale} localization is empty or malformed")
if errors:
    for error in errors[:40]:
        print(f"lint: error: Localizable.xcstrings: {error}", file=sys.stderr)
    if len(errors) > 40:
        print(f"lint: error: ... and {len(errors) - 40} more catalog parity errors", file=sys.stderr)
    sys.exit(1)
print(f"lint: OK (Localizable.xcstrings: {len(strings)} keys, sourceLanguage en, EN/RU parity)")
PY

# ---- Asset catalog and license resources -----------------------------------
log "checking asset catalog JSON and bundled licenses"
python3 - "$ROOT" <<'PY'
import json
import os
import sys

root = sys.argv[1]
resources = os.path.join(root, "macos", "Chim", "Resources")

assets = os.path.join(resources, "Assets.xcassets")
if not os.path.isdir(assets):
    print("lint: pending: macos/Chim/Resources/Assets.xcassets not present yet; skipping asset catalog checks")
else:
    contents_files = []
    for dirpath, _dirnames, filenames in os.walk(assets):
        for filename in filenames:
            if filename == "Contents.json":
                contents_files.append(os.path.join(dirpath, filename))
    if not contents_files:
        print("lint: error: Assets.xcassets has no Contents.json files", file=sys.stderr)
        sys.exit(1)
    for path in contents_files:
        try:
            with open(path, encoding="utf-8") as fh:
                json.load(fh)
        except Exception as exc:  # noqa: BLE001
            print(f"lint: error: invalid asset catalog JSON {os.path.relpath(path, root)}: {exc}", file=sys.stderr)
            sys.exit(1)
    appicon = os.path.join(assets, "AppIcon.appiconset", "Contents.json")
    if not os.path.exists(appicon):
        print("lint: pending: Assets.xcassets/AppIcon.appiconset/Contents.json not present yet")
    else:
        print(f"lint: OK (Assets.xcassets: {len(contents_files)} valid Contents.json files)")

licenses = os.path.join(resources, "Licenses")
if not os.path.isdir(licenses):
    print("lint: pending: macos/Chim/Resources/Licenses not present yet; skipping license checks")
else:
    for name in ("LICENSE.txt", "THIRD_PARTY_NOTICES.txt"):
        path = os.path.join(licenses, name)
        if not os.path.isfile(path) or os.path.getsize(path) == 0:
            print(f"lint: error: missing or empty license resource: macos/Chim/Resources/Licenses/{name}", file=sys.stderr)
            sys.exit(1)
    print("lint: OK (Licenses/LICENSE.txt and THIRD_PARTY_NOTICES.txt present)")
PY

# ---- Makefile targets and release wiring -----------------------------------
log "checking Makefile targets and release wiring"
MAKEFILE="$ROOT/Makefile"
[ -f "$MAKEFILE" ] || die "Makefile missing at repository root"
for target in help preflight lint test test-reference build build-arm64 build-universal build-all build-unsigned package package-arm64 package-universal package-all run clean; do
  grep -Eq "^${target}:" "$MAKEFILE" || die "Makefile: missing target '${target}'"
done
for literal in \
  'VERSION ?= 0.1.0' \
  'CONFIGURATION ?= Release' \
  'BUNDLE_ID ?= com.nikitaparfenovich.Chim' \
  'DerivedData-arm64' 'DerivedData-universal' 'DerivedDataUnsigned' 'DerivedData-test' \
  'Chim_arm64.app' 'Chim_universal.app' 'Chim_UNSIGNED.app' \
  'Chim_$(VERSION)_arm64.dmg' 'Chim_$(VERSION)_universal.dmg' 'Chim_$(VERSION)_arm64_UNSIGNED.dmg' \
  'ONLY_ACTIVE_ARCH=NO' 'ARCHS=arm64' 'ARCHS="arm64 x86_64"' \
  'CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""'; do
  grep -Fq -- "$literal" "$MAKEFILE" || die "Makefile: missing required release wiring: ${literal}"
done
if grep -Eq '^[A-Z_][A-Z0-9_]*[[:space:]]*[:?]?=.*team-id\.sh' "$MAKEFILE"; then
  die "Makefile: team-id.sh must run only inside signed target recipes, never at parse time"
fi
log "OK (all required targets, defaults, arch/derived-data/output wiring, lazy team discovery)"

# ---- CHMLib vendored inputs -------------------------------------------------
log "checking CHMLib vendored inputs"
CHMLIB_DIR="$ROOT/macos/ThirdParty/CHMLib"
for f in chm_lib.c lzx.c chm_lib.h lzx.h module.modulemap; do
  if [ ! -s "$CHMLIB_DIR/$f" ]; then
    warn "pending: macos/ThirdParty/CHMLib/$f not present yet (archive worker)"
  fi
done
if [ -s "$CHMLIB_DIR/module.modulemap" ]; then
  grep -q 'module CHMLib' "$CHMLIB_DIR/module.modulemap" || die "macos/ThirdParty/CHMLib/module.modulemap does not declare module CHMLib"
fi
log "OK (CHMLib inputs as available)"

log "all checks passed"
