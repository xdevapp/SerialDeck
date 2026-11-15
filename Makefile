XCB = xcodebuild -project SerialDeck.xcodeproj -scheme SerialDeck -derivedDataPath build -quiet
APP = build/Build/Products/Release/SerialDeck.app

.PHONY: gen build test run dist icon clean
gen:
	xcodegen generate --quiet
build: gen
	$(XCB) -configuration Release build
test: gen
	swift test
	$(XCB) test
run: build
	open $(APP)
# Release dmg + zip + checksums in dist/ (see docs/RELEASING.md). VERSION=1.2.3 make dist
dist:
	scripts/release.sh
icon:
	scripts/make-icon.sh
clean:
	rm -rf build build-release dist .build SerialDeck.xcodeproj
