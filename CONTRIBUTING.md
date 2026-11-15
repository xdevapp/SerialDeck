# Contributing to SerialDeck

Bug reports, fixes and translations are welcome. For anything larger than a small fix, please open an
issue first so the approach can be agreed on.

## Build and test

Requirements: macOS 14+, Xcode with Swift 6, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make build   # generate SerialDeck.xcodeproj and build a Release app into build/
make run     # build and launch
make test    # swift test (core modules) + app tests via xcodebuild
make dist    # release dmg/zip into dist/ (see docs/RELEASING.md)
```

`SerialDeck.xcodeproj` is generated from `project.yml` and is not committed; change `project.yml` instead.
No hardware is needed for the tests, they run against pseudo-terminals (see "Testing without hardware" in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)). If you tested on a real board, say which one in the PR.

## Code expectations

- Swift 6 language mode with strict concurrency; no new warnings.
- Logic lives in the UI-free SwiftPM modules (`Sources/SerialIO`, `SerialText`, `SerialFlash`) and comes with
  tests in `Tests/`; `App/` holds SwiftUI and glue only.
- No third-party dependencies without prior discussion.
- 4-space indentation, no tabs. Comments explain why, not what; `///` doc comments on public API.
- Every user-visible string is localised in `App/Localizable.xcstrings` for all shipped languages.
- User-visible changes get a line in `CHANGELOG.md`.

## Adding a UI language

Follow "Adding a UI language" in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Licence of contributions

SerialDeck is licensed under GPL-3.0-or-later. By submitting a contribution you agree that it is licensed
under the same terms and certify the [Developer Certificate of Origin 1.1](https://developercertificate.org/):
you wrote it or otherwise have the right to submit it. Please sign off your commits (`git commit -s`).
