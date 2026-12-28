# Release Checklist — justStats

Follow these manual steps for each release (TECHSPEC §6). The app has an ad hoc
signature and no Apple Developer ID or notarization. See the [first launch
guide](../README.md#install) for Gatekeeper instructions.

Distribution model:
- Artifact: a `.zip` of `justStats.app`, attached to a GitHub Release.
- Update feed: `appcast.xml` at the repo root, served over HTTPS from
  `https://raw.githubusercontent.com/zanybaka/justStats/main/appcast.xml`
  (this is `SUFeedURL` in `justStats/Info.plist`).
- Signatures: Sparkle EdDSA. The **public** key lives in `Info.plist`
  (`SUPublicEDKey`). The **private** key is NEVER in this repo or its history.

---

## Prerequisites (one-time)

1. **Sparkle tools.** After `xcodebuild` resolves the Sparkle SPM package, the
   command-line tools live inside the build products / DerivedData under
   `artifacts/sparkle/Sparkle/bin/` (`generate_keys`, `sign_update`). You can
   also download them from a Sparkle release. Confirm both are runnable:
   ```sh
   ./sign_update --help
   ```

2. **EdDSA key pair (generated once by UPD-001, must already exist).**
   The pair was created with:
   ```sh
   ./generate_keys
   ```
   - The **public** key is in `justStats/Info.plist` under `SUPublicEDKey`.
     If it still reads `REPLACE_WITH_REAL_SPARKLE_EDDSA_PUBLIC_KEY`, the key
     pair has not been generated yet — do that first, out of band.
   - The **private** key is stored in the **macOS login keychain** (Sparkle's
     default; item name `https://sparkle-project.org`).
   - The **backup** is a Bitwarden item named "Sparkle Private Key (justStats)".
     To release from another Mac, restore it there with `./generate_keys -f <file>`
     (see `justStats/Modules/Updates/README-sparkle-integration.md`), then delete
     the file. Losing both the keychain item and the backup means installed
     copies can never be updated again.
   - **NEVER** paste the key into a file in this repo, a commit, an issue, or CI.
   - Verify the public key in `Info.plist` matches the keychain private key:
     ```sh
     ./generate_keys -p   # prints the public key for the stored private key
     ```
     The printed value must equal `SUPublicEDKey`.

3. `gh` CLI authenticated against `github.com/zanybaka/justStats`
   (`gh auth status`).

---

## Release steps

Assume the new version is `X.Y.Z` (marketing) with build number `B`
(integer, monotonically increasing — this is what Sparkle compares).

### 1. Bump the version

Set both in the Xcode target build settings (source of truth — `Info.plist`
references them as `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)`):
- `MARKETING_VERSION` → `X.Y.Z`  (→ `CFBundleShortVersionString`)
- `CURRENT_PROJECT_VERSION` → `B`  (→ `CFBundleVersion`)

`B` MUST be strictly greater than the previous release's build number, or
Sparkle will not offer the update.

Commit the bump (do not tag yet):
```sh
git commit -am "Release vX.Y.Z: bump version"
```

### 2. Build a Release `.app`

Archive/build in Release configuration and locate the built `justStats.app`.
```sh
xcodebuild -project justStats.xcodeproj -scheme justStats \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath build/release \
  clean build
```
The app lands at
`build/release/Build/Products/Release/justStats.app`.
(If you prefer, use Xcode → Product → Archive → Distribute App → Copy App.)

### 3. Zip the app with `ditto`

Use `ditto` (preserves the bundle correctly; `zip -r` can mangle symlinks /
resource forks):
```sh
cd build/release/Build/Products/Release
ditto -c -k --sequesterRsrc --keepParent justStats.app justStats.zip
```
Keep the name `justStats.zip` so the README download link works across releases.

When using `scripts/package.sh`, it copies license files into the bundle after
the build. That breaks the linker adhoc signature; the script re-signs with
`codesign -s -` before zipping. If you zip by hand after adding resources to the
`.app`, re-sign first or Sparkle will reject the update (EdDSA on the zip can
still verify, but Sparkle also checks the nested `.app` code signature).

### 4. Generate the EdDSA signature

Run Sparkle's `sign_update` on the zip. It signs with the private key from the
keychain — it does NOT reveal the private key:
```sh
./sign_update justStats.zip
```
Output looks like:
```
sparkle:edSignature="a1b2c3…==" length="1234567"
```
Copy BOTH values. `length` is the exact zip byte size; confirm with
`stat -f%z justStats.zip` if you like.

### 5. Create the GitHub Release with the zip asset

Tag `vX.Y.Z` and upload the zip:
```sh
git tag -a vX.Y.Z -m "justStats X.Y.Z (B)"
git push origin refs/tags/vX.Y.Z
gh release create vX.Y.Z justStats.zip --verify-tag \
  --repo zanybaka/justStats \
  --title "vX.Y.Z" \
  --notes "Release notes here."
```
Note the asset download URL — it will be:
```
https://github.com/zanybaka/justStats/releases/download/vX.Y.Z/justStats.zip
```

### 6. Add the appcast `<item>`

Download the public asset and verify that it matches the signed archive.
In `appcast.xml`, duplicate the newest item at the start of the channel and
update these fields in the first copy.
- `<sparkle:version>` → `B`
- `<sparkle:shortVersionString>` → `X.Y.Z`
- `<sparkle:minimumSystemVersion>` → `15.0`
- `enclosure url` → the GitHub Release asset URL from step 5 (must be HTTPS)
- `enclosure sparkle:edSignature` → the signature from step 4
- `enclosure length` → the length from step 4
- `<pubDate>` → RFC 822 date (e.g. `date -R` output, or
  `Mon, 01 Jan 2026 12:00:00 +0000`)
- `<title>` / `<description>` → human-readable release notes

Validate it parses:
```sh
xmllint --noout appcast.xml
```

### 7. Commit and push the appcast

```sh
git commit -am "Release vX.Y.Z: appcast entry"
git push origin main
```
Once pushed, `raw.githubusercontent.com/.../main/appcast.xml` serves the new
feed and existing installs will detect the update on their next check.

### 8. Verify

- In a running older build, trigger **Check for Updates** (Settings) → the
  update should be offered, download, verify the EdDSA signature, and install.
- Verify the relaunched process belongs to the updated bundle. Compare the
  bundle's build number and executable with the downloaded release.
- Check the README download link and screenshots. Test first launch separately
  when distribution or signing changes. See [TECHSPEC §6](techspec.md#6-distribution--update-mechanism).

---

## Security reminders (do not skip)

- **Never** commit, log, or share the EdDSA private key. Only `SUPublicEDKey`
  (public) belongs in the repo.
- The appcast `url`/`SUFeedURL` MUST be HTTPS.
- Do not add any `SUSkipSignatureValidation`-style bypass — signature
  verification stays on (checked by UPD-004).
- `sign_update` output contains a signature, not the key — it is safe to paste
  into `appcast.xml`.
