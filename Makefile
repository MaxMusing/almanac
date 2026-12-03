SHELL := /bin/bash
.PHONY: bootstrap gen build run test test-e2e lint format catalog-check update-maps update-packages release dmg dmg-background clean help

APP_NAME := Almanac
BUNDLE_ID := io.github.maxmusing.almanac
DERIVED := build
CONFIG ?= Debug
SCHEME := Almanac
PROJECT := Almanac.xcodeproj
APP_PATH := $(DERIVED)/Build/Products/$(CONFIG)/$(APP_NAME).app
# Where Xcode reads the package pins; generated, so `make gen` copies the committed
# Package.resolved here (Scripts/sync-package-resolved.sh).
PROJECT_RESOLVED := $(PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

help:
	@echo "Almanac make targets:"
	@echo "  bootstrap      setup tooling + CoreKiwix + fixtures"
	@echo "  gen            generate Xcode project"
	@echo "  build          build Debug .app"
	@echo "  run            build and launch"
	@echo "  test           unit tests"
	@echo "  test-e2e       e2e with fixtures (optional)"
	@echo "  lint           swift-format lint (strict) + design and accessibility rules"
	@echo "  format         swift-format in place"
	@echo "  catalog-check  validate catalog.json"
	@echo "  update-maps    build map packs, host them on the maps release, pin them in catalog.json"
	@echo "  update-packages resolve Swift packages to the newest versions project.yml allows and"
	@echo "                 write them to Package.resolved (review the diff, then make test)"
	@echo "  release        dist/Almanac.dmg, ad-hoc signed (VERSION=0.1.0 optional;"
	@echo "                 see docs/RELEASING.md)"
	@echo "  dmg            preview the DMG window: package an existing app (APP=…, default"
	@echo "                 the Debug build) into dist/preview/Almanac.dmg and open it"
	@echo "  dmg-background redraw Support/dmg/background*.png (needs Pillow)"

bootstrap:
	@echo "==> Checking Xcode / Metal"
	@xcodebuild -version
	@xcrun metal --version >/dev/null 2>&1 || (echo "Metal toolchain missing; downloading…" && xcodebuild -downloadComponent MetalToolchain)
	@xcrun metal --version
	@echo "==> Homebrew deps"
	@command -v brew >/dev/null || (echo "Homebrew required" && exit 1)
	@brew bundle
	@echo "==> CoreKiwix"
	@bash Scripts/fetch-corekiwix.sh
	@mkdir -p fixtures
	@if [ ! -f fixtures/wikipedia_en_ray-charles_mini.zim ]; then \
		echo "==> Downloading tiny ZIM fixture…"; \
		curl -fL --retry 3 -o fixtures/wikipedia_en_ray-charles_mini.zim.part \
		  https://download.kiwix.org/zim/wikipedia/wikipedia_en_ray-charles_mini_2026-10.zim && \
		mv fixtures/wikipedia_en_ray-charles_mini.zim.part fixtures/wikipedia_en_ray-charles_mini.zim; \
	fi
	@$(MAKE) gen
	@echo "Bootstrap complete."

gen:
	@echo "==> xcodegen"
	@xcodegen generate
	@bash Scripts/sync-package-resolved.sh
	@echo "Generated $(PROJECT) (Swift packages pinned by Package.resolved)"

build: gen
	@echo "==> Building $(CONFIG)"
	@mkdir -p $(DERIVED)
	@xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration $(CONFIG) \
		-derivedDataPath $(DERIVED) \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		-skipPackagePluginValidation \
		-onlyUsePackageVersionsFromResolvedFile \
		ONLY_ACTIVE_ARCH=YES \
		CODE_SIGNING_ALLOWED=NO \
		build
	@echo "Built: $(APP_PATH)"

run: build
	@echo "==> Launching $(APP_NAME)"
	@open "$(APP_PATH)"

test: gen
	@echo "==> Tests"
	@mkdir -p $(DERIVED)
	@TEST_RUNNER_ALMANAC_DATA_ROOT="$(abspath $(DERIVED))/test-data" xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-derivedDataPath $(DERIVED) \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		-skipPackagePluginValidation \
		-onlyUsePackageVersionsFromResolvedFile \
		CODE_SIGNING_ALLOWED=NO \
		test
	@echo "==> Catalog structure"
	@python3 Scripts/catalog_check.py --offline catalog/catalog.json
	@python3 -B -m unittest discover -s Scripts -p 'test_*.py'

test-e2e:
	@echo "==> E2E (requires downloaded model + ZIM — see Scripts/e2e.sh)"
	@bash Scripts/e2e.sh

lint:
	@echo "==> swift-format lint"
	@xcrun swift-format lint --strict --parallel --recursive Almanac AlmanacTests Scripts
	@bash Scripts/check-design.sh
	@bash Scripts/check-a11y.sh

format:
	@xcrun swift-format format --in-place --parallel --recursive Almanac AlmanacTests Scripts

catalog-check:
	@python3 Scripts/catalog_check.py catalog/catalog.json

update-maps:
	@bash Scripts/update-maps.sh $(ARGS)

# The one way Package.resolved changes: resolve from scratch (no pins) to the newest versions
# project.yml allows, into the same package clones the build uses, and copy the result back.
update-packages:
	@echo "==> xcodegen"
	@xcodegen generate
	@rm -f $(PROJECT_RESOLVED)
	@echo "==> Resolving Swift packages"
	@mkdir -p $(DERIVED)
	@xcodebuild -resolvePackageDependencies \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-clonedSourcePackagesDirPath $(DERIVED)/SourcePackages
	@test -f $(PROJECT_RESOLVED) || (echo "error: xcodebuild didn't write $(PROJECT_RESOLVED)" >&2; exit 1)
	@cp $(PROJECT_RESOLVED) Package.resolved
	@echo "==> Package.resolved changes (review them, then run make test):"
	@git diff --stat Package.resolved

release:
	@VERSION="$(VERSION)" BUILD="$(BUILD)" bash Scripts/release.sh

# A second volume named Almanac would mount as "Almanac 1" and lose its background, so eject any
# open one first.
dmg:
	@if [ -d /Volumes/$(APP_NAME) ]; then \
		echo "/Volumes/$(APP_NAME) is mounted; eject it first: hdiutil detach /Volumes/$(APP_NAME)"; exit 1; \
	fi
	@bash Scripts/release.sh --dmg-only "$(or $(APP),$(APP_PATH))"
	@open dist/preview/$(APP_NAME).dmg

dmg-background:
	@python3 Scripts/dmg-background.py

clean:
	@rm -rf $(DERIVED) Almanac.xcodeproj dist
