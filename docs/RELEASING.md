# Releasing SerialDesk

SerialDesk is distributed through GitHub Releases; a sandboxed build of each release also goes to
App Store Connect, for TestFlight (`make appstore` builds the same thing locally). A GitHub release is a
universal (arm64 + x86_64) `SerialDesk-<version>.dmg`, the same app as a `.zip`, and a `.sha256` file.

The build-and-publish process is not in this repository. It is the one every app in the organisation
uses, [xdevapp/release](https://github.com/xdevapp/release): `.github/workflows/release.yml` here is
the few lines that say which app, and `make dist` runs the same script locally. Until 2026-12-10 this
repository carried its own `scripts/release.sh`; the shared script is that one, generalised.

## Cutting a release

A push to `master` that changes the app is a release. There is no tag to place.

1. Do the work on a branch; CI checks it there (package tests, app tests, a Release build).
2. In `CHANGELOG.md`, name the working section `## [X.Y.Z] - YYYY-MM-DD`, where X.Y.Z is the
   version about to go out: the last released one with its patch raised by one. The text of this
   section becomes the release notes (`scripts/changelog-notes.sh X.Y.Z` prints what will be used);
   without a section for the version, GitHub writes the notes from the commits.
3. Merge into `master`. The **Release** workflow runs the package tests, then builds, signs,
   notarizes, packages and publishes the GitHub Release with the dmg, zip and checksums attached,
   and creates the tag `vX.Y.Z` at the commit it built.

So `master` holds what has shipped, and anything not ready to ship stays on its branch. A push
that touches only documentation, tests or workflows releases nothing.

The version counts itself: `MARKETING_VERSION` (CFBundleShortVersionString) is the newest
`vX.Y.Z` tag with its patch raised by one, and the commit count becomes `CURRENT_PROJECT_VERSION`
(CFBundleVersion). To start a minor or major version, write it as `MARKETING_VERSION` in
`project.yml` — the release takes whichever is higher — and until the first release the version is
the one written there. A tag pushed by hand still works and is then the version.

A manual run (Actions → Release → Run workflow) builds the same thing and leaves the release as a
**draft**: the files are there to look at, nothing is announced, and the next push to `master`
publishes it. Started again after a failure, a run replaces the files on the release it finds.

## Signing

A release is signed with a *Developer ID Application* certificate (Hardened Runtime, secure
timestamp), notarized with `notarytool`, and the ticket is stapled to the app and to the dmg, which is
signed and notarized as well. If any of that fails — a missing key, a rejected notarization — the
workflow fails. It never falls back to an ad-hoc signature and never publishes an un-notarized build.

The app is not sandboxed (it opens arbitrary serial devices and runs `esptool` / `avrdude`). Hardened
Runtime needs no entitlements for that, so the app is signed without an entitlements file. The bundle
contains no nested code (the SwiftPM libraries are linked statically); the script refuses to continue
if it finds any, because nested code has to be signed inside-out first.

## Secrets

The workflow passes the organisation's signing secrets on with `secrets: inherit`; none is set in
this repository by hand. The names are the same for every app, and
[xdevapp/release](https://github.com/xdevapp/release#the-secrets) says what each one is:

| Name | What it is |
|---|---|
| `MAC_DEVID_CERT_P12`, `MAC_DEVID_CERT_PASSWORD` | the *Developer ID Application* certificate with its private key, base64, and the password it was exported with |
| `ASC_KEY_P8` | an App Store Connect API key (`.p8`, base64), which is what `notarytool` authenticates with |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | that key's two identifiers — variables, not secrets |

`GITHUB_TOKEN` is provided automatically; the release job is the only one with `contents: write`.

A fork has none of these, and a release from one fails at the signing step rather than publishing
something unsigned. To look at a build from a fork, use `make dist`.

## Releasing locally

Requirements: Xcode with Swift 6, XcodeGen (`brew install xcodegen`), and a checkout of
[xdevapp/release](https://github.com/xdevapp/release) next to this one (or `RELEASE=<its path>`).

```sh
make dist                 # version from project.yml

# Developer ID + notarization: the identity must be in your keychain, and the key at
# ~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8
ASC_KEY_ID=XXXXXXXXXX ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
APP_VERSION=1.2.3 make dist
```

With a *Developer ID Application* identity in the keychain `make dist` signs with it and then needs
the two `ASC_` values to notarize; without one the build is signed to run locally and is not notarized
(Gatekeeper will stop it on another Mac, see below).

Output goes to `dist/`; the build uses its own derived-data directory `build-release/` (both git-ignored),
so it does not disturb the development build in `build/`. Then, if publishing by hand:
`gh release create v1.2.3 dist/* --notes "$(scripts/changelog-notes.sh 1.2.3)"`.

The app icon is generated: `make icon` redraws `App/Assets.xcassets/AppIcon.appiconset` from `scripts/make-icon.swift`.

## What a build without Developer ID looks like to a user

Releases are notarized, so this applies only to a build made locally without the certificate
(`make dist` on a Mac that does not have it) and handed to somebody else.

After downloading with a browser the app is quarantined. On first launch macOS says SerialDesk
"cannot be opened because Apple cannot check it for malicious software" (wording varies by version). To run it:

- macOS 15 and later: try to open it once, then System Settings → Privacy & Security → scroll to
  Security → **Open Anyway**, and confirm.
- macOS 14: right-click the app → **Open** → **Open**.
- Or remove the quarantine flag: `xattr -dr com.apple.quarantine /Applications/SerialDesk.app`.

This is needed once per downloaded version.

## Verifying a downloaded build

```sh
shasum -a 256 -c SerialDesk-1.2.3.sha256          # run next to the downloaded dmg and zip
codesign --verify --deep --strict --verbose=2 /Applications/SerialDesk.app
codesign -dv --verbose=4 /Applications/SerialDesk.app   # Identifier=serialdesk.pazyuk.com
spctl -a -vv /Applications/SerialDesk.app
xcrun stapler validate SerialDesk-1.2.3.dmg
```

Expected for a notarized release: `Authority=Developer ID Application: …`, `flags=0x10000(runtime)`,
`spctl` prints `accepted` / `source=Notarized Developer ID`, stapler validates.
Expected for an ad-hoc release: `Signature=adhoc`, `flags=0x10002(adhoc,runtime)`, `spctl` prints
`rejected`, stapler finds no ticket; `codesign --verify` and the checksum still pass.
