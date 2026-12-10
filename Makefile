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
# Release dmg + zip + checksums in dist/ (see docs/RELEASING.md), built by the organisation's
# shared release script from a checkout of https://github.com/xdevapp/release next to this
# one. Without a Developer ID identity in the keychain the build is signed to run locally.
RELEASE ?= ../release
dist:
	@test -x $(RELEASE)/actions/release-app/release-github.sh || { \
	  echo "clone https://github.com/xdevapp/release to $(RELEASE), or set RELEASE=<its path>"; exit 1; }
	APP_SCHEME=SerialDeck ALLOW_ADHOC=$${ALLOW_ADHOC-true} $(RELEASE)/actions/release-app/release-github.sh dist
icon:
	scripts/make-icon.sh
clean:
	rm -rf build build-release dist .build SerialDeck.xcodeproj
