# Releasing SerialDeck

SerialDeck is distributed only through GitHub Releases (no Mac App Store build). A release is a
universal (arm64 + x86_64) `SerialDeck-<version>.dmg`, the same app as a `.zip`, and a `.sha256` file.
Everything is produced by one script, `scripts/release.sh`, which runs both locally (`make dist`)
and in `.github/workflows/release.yml`.

## Cutting a release

1. In `CHANGELOG.md`, rename the working section to `## [X.Y.Z] - YYYY-MM-DD`. The text of this
   section becomes the release notes (`scripts/changelog-notes.sh X.Y.Z` prints what will be used).
2. Commit, make sure CI is green on `master`.
3. Tag and push:

   ```sh
   git tag -a vX.Y.Z -m "SerialDeck X.Y.Z"
   git push origin vX.Y.Z
   ```

4. The **Release** workflow runs the tests, builds, signs, packages and publishes the GitHub Release
   with the dmg, zip and checksums attached. It can also be started manually
   (Actions → Release → Run workflow, enter the version); the tag is then created at that commit.

Versioning has a single source: the tag. `vX.Y.Z` becomes `MARKETING_VERSION` (CFBundleShortVersionString)
and the workflow run number becomes `CURRENT_PROJECT_VERSION` (CFBundleVersion). The values in
`project.yml` (`0.1.0` / `1`) are only defaults for local development builds; nothing needs bumping there.

## Signing modes

| | Developer ID (notarized) | Ad-hoc (default today) |
|---|---|---|
| Selected when | `DEVELOPER_ID_APPLICATION` is set | it is not set |
| Signature | Developer ID, hardened runtime, secure timestamp | ad-hoc (`-`), hardened runtime |
| Notarization | `notarytool submit --wait`, ticket stapled to app and dmg | none |
| First launch for users | opens normally | blocked by Gatekeeper, see below |

If Developer ID mode is requested and anything fails (missing key, rejected notarization), the script
and the workflow fail; they never fall back to ad-hoc.

**Current state:** no *Developer ID Application* certificate or repository secrets are configured yet. Until the
certificate is created and the secrets below are added, every release is ad-hoc signed and the workflow
prepends a Gatekeeper notice (`scripts/unsigned-notice.md`) to the release notes.

The app is not sandboxed (it opens arbitrary serial devices and runs `esptool` / `avrdude`). Hardened
Runtime needs no entitlements for that, so the app is signed without an entitlements file.

## Repository secrets

Settings → Secrets and variables → Actions → New repository secret. All six signing secrets are
needed for a notarized release; with `DEVELOPER_ID_APPLICATION` absent the others are ignored.

| Secret | Value | How to obtain |
|---|---|---|
| `DEVELOPER_ID_APPLICATION` | Identity name, e.g. `Developer ID Application: Alexey Pazyuk (TEAMID)` | `security find-identity -v -p codesigning` after installing the certificate |
| `DEVELOPER_ID_P12_BASE64` | Certificate + private key, base64 | see below |
| `DEVELOPER_ID_P12_PASSWORD` | Password chosen when exporting the `.p12` | — |
| `NOTARY_KEY_P8_BASE64` | App Store Connect API key file, base64 | see below |
| `NOTARY_KEY_ID` | Key ID of that API key (10 characters) | shown next to the key in App Store Connect |
| `NOTARY_ISSUER_ID` | Issuer ID (UUID) | shown above the key list in App Store Connect |

`GITHUB_TOKEN` is provided automatically; the release job is the only one with `contents: write`.

### Developer ID Application certificate

Requires a paid Apple Developer Program membership; only the Account Holder can create Developer ID certificates.

1. Xcode → Settings → Accounts → select the team → Manage Certificates → **+** → **Developer ID Application**.
   (Or: Keychain Access → Certificate Assistant → Request a Certificate From a Certificate Authority → save the
   CSR, then <https://developer.apple.com/account/resources/certificates/add> → Developer ID Application →
   upload the CSR, download the `.cer` and double-click it.)
2. Keychain Access → login → My Certificates → right-click *Developer ID Application: …* →
   **Export…** → format `.p12`, set a strong password.
3. Encode and copy to the clipboard, then delete the file:

   ```sh
   base64 -i DeveloperID.p12 | pbcopy    # paste as DEVELOPER_ID_P12_BASE64
   rm DeveloperID.p12
   ```

### App Store Connect API key for notarytool

1. <https://appstoreconnect.apple.com/access/integrations/api> → Team Keys → **+**.
2. Name it e.g. "SerialDeck notarization", access role **Developer** (the least-privileged role that can notarize).
3. Download `AuthKey_<KEYID>.p8` (possible only once). Note the **Key ID** and the **Issuer ID**.
4. `base64 -i AuthKey_<KEYID>.p8 | pbcopy` → paste as `NOTARY_KEY_P8_BASE64`; store the file somewhere safe.

## Releasing locally

Requirements: Xcode with Swift 6, XcodeGen (`brew install xcodegen`).

```sh
make dist                                   # version from project.yml, ad-hoc signed
VERSION=1.2.3 BUILD_NUMBER=42 make dist     # explicit version

# Developer ID + notarization (identity must be in your keychain):
DEVELOPER_ID_APPLICATION="Developer ID Application: Alexey Pazyuk (TEAMID)" \
NOTARY_KEY_ID=XXXXXXXXXX NOTARY_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
NOTARY_KEY_PATH=~/keys/AuthKey_XXXXXXXXXX.p8 \
VERSION=1.2.3 make dist
```

Output goes to `dist/`; the build uses its own derived-data directory `build-release/` (both git-ignored),
so it does not disturb the development build in `build/`. Then, if publishing by hand:
`gh release create v1.2.3 dist/* --notes "$(scripts/changelog-notes.sh 1.2.3)"`.

The app icon is generated: `make icon` redraws `App/Assets.xcassets/AppIcon.appiconset` from `scripts/make-icon.swift`.

## What users see with an un-notarized build

After downloading with a browser the app is quarantined. On first launch macOS says SerialDeck
"cannot be opened because Apple cannot check it for malicious software" (wording varies by version). To run it:

- macOS 15 and later: try to open it once, then System Settings → Privacy & Security → scroll to
  Security → **Open Anyway**, and confirm.
- macOS 14: right-click the app → **Open** → **Open**.
- Or remove the quarantine flag: `xattr -dr com.apple.quarantine /Applications/SerialDeck.app`.

This is needed once per downloaded version.

## Verifying a downloaded build

```sh
shasum -a 256 -c SerialDeck-1.2.3.sha256          # run next to the downloaded dmg and zip
codesign --verify --deep --strict --verbose=2 /Applications/SerialDeck.app
codesign -dv --verbose=4 /Applications/SerialDeck.app   # Identifier=io.github.pazyuk.serialdeck
spctl -a -vv /Applications/SerialDeck.app
xcrun stapler validate SerialDeck-1.2.3.dmg
```

Expected for a notarized release: `Authority=Developer ID Application: …`, `flags=0x10000(runtime)`,
`spctl` prints `accepted` / `source=Notarized Developer ID`, stapler validates.
Expected for an ad-hoc release: `Signature=adhoc`, `flags=0x10002(adhoc,runtime)`, `spctl` prints
`rejected`, stapler finds no ticket; `codesign --verify` and the checksum still pass.
