SHELL := /bin/bash

# ---- Overridable configuration ---------------------------------------------
VERSION ?= 0.1.0
BUILD_NUMBER ?= 1
CONFIGURATION ?= Release
BUNDLE_ID ?= com.nikitaparfenovich.Chim
# Empty means: resolve automatically from eligible Apple Development
# identities (scripts/team-id.sh) inside the signed targets only.
DEVELOPMENT_TEAM ?=

# ---- Layout ----------------------------------------------------------------
PROJECT := macos/Chim.xcodeproj
SCHEME := Chim
BUILD_DIR := build
LOG_DIR := $(BUILD_DIR)/logs

DERIVED_ARM := $(BUILD_DIR)/DerivedData-arm64
DERIVED_UNI := $(BUILD_DIR)/DerivedData-universal
DERIVED_UNSIGNED := $(BUILD_DIR)/DerivedDataUnsigned
DERIVED_TEST := $(BUILD_DIR)/DerivedData-test

APP_ARM := $(BUILD_DIR)/Chim_arm64.app
APP_UNI := $(BUILD_DIR)/Chim_universal.app
APP_UNSIGNED := $(BUILD_DIR)/Chim_UNSIGNED.app

DMG_ARM := $(BUILD_DIR)/Chim_$(VERSION)_arm64.dmg
DMG_UNI := $(BUILD_DIR)/Chim_$(VERSION)_universal.dmg
DMG_UNSIGNED := $(BUILD_DIR)/Chim_$(VERSION)_arm64_UNSIGNED.dmg

.DEFAULT_GOAL := help
.PHONY: help preflight lint test test-reference build build-arm64 build-universal \
	build-all build-unsigned package package-arm64 package-universal package-all \
	run clean

help:
	@echo "Chim - native macOS CHM reader (build and release)"
	@echo ""
	@echo "Targets:"
	@echo "  make help              list targets and overrides (no signing access)"
	@echo "  make preflight         validate full Xcode, host, SDK, tools, bundle ID and signing identity"
	@echo "  make lint              validate shell scripts, plists, entitlements, project, scheme and catalogs"
	@echo "  make test              run offline Debug unit/integration tests (DerivedData-test, no fixture)"
	@echo "  make test-reference    validate build/fixtures/Viewer.Russian.chm and run ReferenceRegressionTests"
	@echo "  make build             alias for build-arm64 (signed Release arm64 app + DMG)"
	@echo "  make build-arm64       signed Release arm64 app + DMG"
	@echo "  make build-universal   signed Release arm64 + x86_64 app + DMG"
	@echo "  make build-all         build-arm64 and build-universal"
	@echo "  make build-unsigned    diagnostic arm64 app + DMG with signing disabled (no identity access)"
	@echo "  make package           alias for package-arm64 (validate and package existing signed app)"
	@echo "  make package-arm64     package existing signed arm64 app without rebuilding"
	@echo "  make package-universal package existing signed universal app without rebuilding"
	@echo "  make package-all       package existing signed arm64 and universal apps"
	@echo "  make run               build signed arm64 app and open it"
	@echo "  make clean             remove only the repository build directory"
	@echo ""
	@echo "Overrides:"
	@echo "  VERSION=0.1.0                     marketing version (MARKETING_VERSION, DMG names)"
	@echo "  BUILD_NUMBER=1                    bundle build number (CURRENT_PROJECT_VERSION)"
	@echo "  CONFIGURATION=Release             Xcode build configuration for build targets"
	@echo "  BUNDLE_ID=com.nikitaparfenovich.Chim  bundle identifier"
	@echo "  DEVELOPMENT_TEAM=<10-char team>   required only when several Apple Development teams are eligible"
	@echo ""
	@echo "Artifacts:"
	@echo "  build/Chim_arm64.app / build/Chim_$(VERSION)_arm64.dmg"
	@echo "  build/Chim_universal.app / build/Chim_$(VERSION)_universal.dmg"
	@echo "  build/Chim_UNSIGNED.app / build/Chim_$(VERSION)_arm64_UNSIGNED.dmg"
	@echo ""
	@echo "Signed targets use Xcode automatic signing with an Apple Development identity."
	@echo "Unsigned diagnostic artifacts are never packaged by signed targets and are not notarized."

preflight:
	@./scripts/preflight.sh "$(BUNDLE_ID)" "$(DEVELOPMENT_TEAM)" signed

lint:
	@./scripts/lint.sh

test:
	@./scripts/run-tests.sh unit "$(BUNDLE_ID)" "$(DERIVED_TEST)" "$(VERSION)"

test-reference:
	@./scripts/run-tests.sh reference "$(BUNDLE_ID)" "$(DERIVED_TEST)" "$(VERSION)"

# ---- Signed arm64 build + DMG ----------------------------------------------
build: build-arm64

build-arm64:
	@set -euo pipefail; \
	mkdir -p "$(LOG_DIR)"; \
	TEAM="$$(./scripts/team-id.sh "$(DEVELOPMENT_TEAM)")"; \
	./scripts/preflight.sh "$(BUNDLE_ID)" "$$TEAM" signed; \
	echo "==> xcodebuild $(CONFIGURATION) arm64 (signed) version $(VERSION) build $(BUILD_NUMBER)"; \
	xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration "$(CONFIGURATION)" \
		-derivedDataPath "$(DERIVED_ARM)" \
		-destination 'generic/platform=macOS' \
		ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
		MARKETING_VERSION="$(VERSION)" CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" \
		CHIM_BUNDLE_ID="$(BUNDLE_ID)" DEVELOPMENT_TEAM="$$TEAM" \
		CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
		build 2>&1 | tee "$(LOG_DIR)/build-arm64.log"; \
	PRODUCT="$(DERIVED_ARM)/Build/Products/$(CONFIGURATION)/Chim.app"; \
	[ -d "$$PRODUCT" ] || { echo "build-arm64: product missing after xcodebuild: $$PRODUCT" >&2; exit 1; }; \
	rm -rf "$(APP_ARM)"; \
	ditto "$$PRODUCT" "$(APP_ARM)"; \
	./scripts/check-bundle.sh "$(APP_ARM)" "$(BUNDLE_ID)" "$(VERSION)" "$$TEAM" signed "arm64"; \
	./scripts/check-architectures.sh "$(APP_ARM)/Contents/MacOS/Chim" "arm64"; \
	./scripts/create-dmg.sh "$(APP_ARM)" "$(DMG_ARM)" "Chim $(VERSION) arm64"; \
	./scripts/verify-mount.sh "$(DMG_ARM)" "$(BUNDLE_ID)" "$(VERSION)" "arm64" "$$TEAM" signed; \
	echo "build-arm64: OK - $(APP_ARM) and $(DMG_ARM)"

# ---- Signed universal build + DMG ------------------------------------------
build-universal:
	@set -euo pipefail; \
	mkdir -p "$(LOG_DIR)"; \
	TEAM="$$(./scripts/team-id.sh "$(DEVELOPMENT_TEAM)")"; \
	./scripts/preflight.sh "$(BUNDLE_ID)" "$$TEAM" signed; \
	echo "==> xcodebuild $(CONFIGURATION) arm64+x86_64 (signed) version $(VERSION) build $(BUILD_NUMBER)"; \
	xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration "$(CONFIGURATION)" \
		-derivedDataPath "$(DERIVED_UNI)" \
		-destination 'generic/platform=macOS' \
		ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
		MARKETING_VERSION="$(VERSION)" CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" \
		CHIM_BUNDLE_ID="$(BUNDLE_ID)" DEVELOPMENT_TEAM="$$TEAM" \
		CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
		build 2>&1 | tee "$(LOG_DIR)/build-universal.log"; \
	PRODUCT="$(DERIVED_UNI)/Build/Products/$(CONFIGURATION)/Chim.app"; \
	[ -d "$$PRODUCT" ] || { echo "build-universal: product missing after xcodebuild: $$PRODUCT" >&2; exit 1; }; \
	rm -rf "$(APP_UNI)"; \
	ditto "$$PRODUCT" "$(APP_UNI)"; \
	./scripts/check-bundle.sh "$(APP_UNI)" "$(BUNDLE_ID)" "$(VERSION)" "$$TEAM" signed "arm64 x86_64"; \
	./scripts/check-architectures.sh "$(APP_UNI)/Contents/MacOS/Chim" "arm64 x86_64"; \
	./scripts/create-dmg.sh "$(APP_UNI)" "$(DMG_UNI)" "Chim $(VERSION) universal"; \
	./scripts/verify-mount.sh "$(DMG_UNI)" "$(BUNDLE_ID)" "$(VERSION)" "arm64 x86_64" "$$TEAM" signed; \
	echo "build-universal: OK - $(APP_UNI) and $(DMG_UNI)"

build-all: build-arm64 build-universal

# ---- Unsigned diagnostic build + DMG (no identity access) ------------------
build-unsigned:
	@set -euo pipefail; \
	mkdir -p "$(LOG_DIR)"; \
	echo "WARNING: building the UNSIGNED diagnostic application (no signing identity)"; \
	./scripts/preflight.sh "$(BUNDLE_ID)" "" unsigned; \
	xcodebuild -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration "$(CONFIGURATION)" \
		-derivedDataPath "$(DERIVED_UNSIGNED)" \
		-destination 'generic/platform=macOS' \
		ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
		MARKETING_VERSION="$(VERSION)" CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)" \
		CHIM_BUNDLE_ID="$(BUNDLE_ID)" DEVELOPMENT_TEAM="" \
		CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
		build 2>&1 | tee "$(LOG_DIR)/build-unsigned.log"; \
	PRODUCT="$(DERIVED_UNSIGNED)/Build/Products/$(CONFIGURATION)/Chim.app"; \
	[ -d "$$PRODUCT" ] || { echo "build-unsigned: product missing after xcodebuild: $$PRODUCT" >&2; exit 1; }; \
	rm -rf "$(APP_UNSIGNED)"; \
	ditto "$$PRODUCT" "$(APP_UNSIGNED)"; \
	./scripts/check-bundle.sh "$(APP_UNSIGNED)" "$(BUNDLE_ID)" "$(VERSION)" "-" unsigned "arm64"; \
	./scripts/check-architectures.sh "$(APP_UNSIGNED)/Contents/MacOS/Chim" "arm64"; \
	./scripts/create-dmg.sh "$(APP_UNSIGNED)" "$(DMG_UNSIGNED)" "Chim $(VERSION) arm64 UNSIGNED"; \
	./scripts/verify-mount.sh "$(DMG_UNSIGNED)" "$(BUNDLE_ID)" "$(VERSION)" "arm64" "-" unsigned; \
	echo "WARNING: produced the UNSIGNED diagnostic app $(APP_UNSIGNED)"; \
	echo "build-unsigned: OK - $(APP_UNSIGNED) and $(DMG_UNSIGNED)"

# ---- Package existing signed apps without rebuilding -----------------------
package: package-arm64

package-arm64:
	@set -euo pipefail; \
	[ -d "$(APP_ARM)" ] || { echo "package-arm64: missing $(APP_ARM); run 'make build-arm64' first" >&2; exit 1; }; \
	mkdir -p "$(LOG_DIR)"; \
	TEAM="$$(./scripts/team-id.sh "$(DEVELOPMENT_TEAM)")"; \
	./scripts/preflight.sh "$(BUNDLE_ID)" "$$TEAM" signed; \
	./scripts/check-bundle.sh "$(APP_ARM)" "$(BUNDLE_ID)" "$(VERSION)" "$$TEAM" signed "arm64"; \
	./scripts/check-architectures.sh "$(APP_ARM)/Contents/MacOS/Chim" "arm64"; \
	./scripts/create-dmg.sh "$(APP_ARM)" "$(DMG_ARM)" "Chim $(VERSION) arm64"; \
	./scripts/verify-mount.sh "$(DMG_ARM)" "$(BUNDLE_ID)" "$(VERSION)" "arm64" "$$TEAM" signed; \
	echo "package-arm64: OK - $(DMG_ARM)"

package-universal:
	@set -euo pipefail; \
	[ -d "$(APP_UNI)" ] || { echo "package-universal: missing $(APP_UNI); run 'make build-universal' first" >&2; exit 1; }; \
	mkdir -p "$(LOG_DIR)"; \
	TEAM="$$(./scripts/team-id.sh "$(DEVELOPMENT_TEAM)")"; \
	./scripts/preflight.sh "$(BUNDLE_ID)" "$$TEAM" signed; \
	./scripts/check-bundle.sh "$(APP_UNI)" "$(BUNDLE_ID)" "$(VERSION)" "$$TEAM" signed "arm64 x86_64"; \
	./scripts/check-architectures.sh "$(APP_UNI)/Contents/MacOS/Chim" "arm64 x86_64"; \
	./scripts/create-dmg.sh "$(APP_UNI)" "$(DMG_UNI)" "Chim $(VERSION) universal"; \
	./scripts/verify-mount.sh "$(DMG_UNI)" "$(BUNDLE_ID)" "$(VERSION)" "arm64 x86_64" "$$TEAM" signed; \
	echo "package-universal: OK - $(DMG_UNI)"

package-all: package-arm64 package-universal

run: build-arm64
	@open "$(APP_ARM)"

clean:
	@if [ "$(BUILD_DIR)" != "build" ] || [ ! -f "$(CURDIR)/macos/Chim.xcodeproj/project.pbxproj" ]; then \
		echo "clean: refusing to remove anything except the Chim repository build directory (run from the repository root)" >&2; exit 1; \
	fi
	@rm -rf "$(CURDIR)/$(BUILD_DIR)"
	@echo "clean: OK (removed $(BUILD_DIR))"
