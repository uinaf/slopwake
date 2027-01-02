SHELL := /bin/bash
.DEFAULT_GOAL := verify
HOST_ARCH := $(shell uname -m)
RELEASE_VERSION ?= $(shell sed -n 's/^        MARKETING_VERSION: //p' project.yml)
BUILD_NUMBER ?= 1
VERIFY_JOBS ?= 4
TEST_DERIVED_DATA ?= DerivedData/Test
BUILD_DERIVED_DATA ?= DerivedData/Build
RELEASE_APP = $(BUILD_DERIVED_DATA)/Build/Products/Release/slopwake.app

.PHONY: project test core-test app-test release-check build verify verify-lanes verify-product-lanes clean

.PHONY: website
website:
	rm -rf dist/website
	mkdir -p dist/website
	cp website/*.css website/*.js dist/website/
	cp assets/banner.webp dist/website/
	cp SlopwakeApp/Assets.xcassets/AppIcon.appiconset/icon_512x512.png dist/website/icon.png
	cp website/index.html dist/website/

project:
	./scripts/generate-project.sh

test: core-test app-test

core-test:
	swift test --parallel --disable-index-store

app-test: project
	xcodebuild \
		-project Slopwake.xcodeproj \
		-scheme Slopwake \
		-configuration Debug \
		-destination 'platform=macOS,arch=$(HOST_ARCH)' \
		-derivedDataPath $(TEST_DERIVED_DATA) \
		-disableAutomaticPackageResolution \
		-skipPackageUpdates \
		CODE_SIGN_IDENTITY=- \
		COMPILER_INDEX_STORE_ENABLE=NO \
		ONLY_ACTIVE_ARCH=YES \
		ARCHS=$(HOST_ARCH) \
		test

release-check:
	./scripts/check-release-contract.sh

build: project
	xcodebuild \
		-project Slopwake.xcodeproj \
		-scheme Slopwake \
		-configuration Release \
		-destination 'generic/platform=macOS' \
		-derivedDataPath $(BUILD_DERIVED_DATA) \
		-disableAutomaticPackageResolution \
		-skipPackageUpdates \
		CODE_SIGNING_ALLOWED=NO \
		MARKETING_VERSION=$(RELEASE_VERSION) \
		CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) \
		build
	test -d "$(RELEASE_APP)"

verify:
	+$(MAKE) --no-print-directory -j$(VERIFY_JOBS) verify-lanes

verify-lanes: verify-product-lanes release-check website

verify-product-lanes: core-test app-test build

clean:
	swift package clean
	rm -rf DerivedData Slopwake.xcodeproj
