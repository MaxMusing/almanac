SHELL := /bin/bash
.PHONY: bootstrap gen build run test test-e2e lint format catalog-check release clean bench eval help

APP_NAME := Almanac
BUNDLE_ID := io.github.maxmusing.almanac
DERIVED := build
CONFIG ?= Debug
SCHEME := Almanac
PROJECT := Almanac.xcodeproj
APP_PATH := $(DERIVED)/Build/Products/$(CONFIG)/$(APP_NAME).app

help:
	@echo "Almanac make targets:"
	@echo "  bootstrap      setup tooling + CoreKiwix + fixtures"
	@echo "  gen            generate Xcode project"
	@echo "  build          build Debug .app"
	@echo "  run            build and launch"
	@echo "  test           unit tests"
	@echo "  test-e2e       e2e with fixtures (optional)"
	@echo "  lint           swift-format lint (strict) + design rules"
	@echo "  format         swift-format in place"
	@echo "  catalog-check  validate catalog.json"
	@echo "  release        unsigned local .app (signing stub)"
	@echo "  bench / eval   stubs for quality targets"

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
	@echo "Generated $(PROJECT)"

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
	@xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Debug \
		-derivedDataPath $(DERIVED) \
		-destination 'platform=macOS,arch=arm64' \
		-skipMacroValidation \
		-skipPackagePluginValidation \
		CODE_SIGNING_ALLOWED=NO \
		test

test-e2e:
	@echo "==> E2E (requires downloaded model + ZIM — see Scripts/e2e.sh)"
	@bash Scripts/e2e.sh

lint:
	@echo "==> swift-format lint"
	@xcrun swift-format lint --strict --parallel --recursive Almanac AlmanacTests Scripts
	@bash Scripts/check-design.sh

format:
	@xcrun swift-format format --in-place --parallel --recursive Almanac AlmanacTests Scripts

catalog-check:
	@python3 Scripts/catalog_check.py catalog/catalog.json

release:
	@echo "==> Unsigned local release (signing/notarize stub — no certificates)"
	@$(MAKE) build CONFIG=Release
	@mkdir -p dist
	@rm -rf "dist/$(APP_NAME).app"
	@cp -R "$(DERIVED)/Build/Products/Release/$(APP_NAME).app" "dist/$(APP_NAME).app"
	@echo "Unsigned app at dist/$(APP_NAME).app"
	@echo "TODO: codesign --deep --force --options runtime --sign \"Developer ID Application: …\""
	@echo "TODO: xcrun notarytool submit … && xcrun stapler staple"
	@echo "TODO: create DMG + Sparkle appcast + gh release"

bench:
	@echo "bench: stub — run Scripts/bench.swift once a model is installed"
	@bash Scripts/bench.sh || true

eval:
	@echo "eval: stub — ~100-question set lives in Scripts/eval_questions.json"
	@bash Scripts/eval.sh || true

clean:
	@rm -rf $(DERIVED) Almanac.xcodeproj dist
