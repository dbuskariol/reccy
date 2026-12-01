# Releasing Reccy

Reccy ships outside the Mac App Store as a universal (`arm64` + `x86_64`), Hardened Runtime, Developer ID-signed and notarized macOS 26 app. Sparkle 2 verifies both the signed `appcast.xml` and the EdDSA-signed update archive before extraction.

CI and release automation are standardized on [`dbuskariol/macos-release-kit`](https://github.com/dbuskariol/macos-release-kit) via `.github/workflows/ci.yml` and `.github/workflows/release.yml`.

## Release invariants

Before artifacts are published, the shared release workflow verifies:

- The tag `v<MARKETING_VERSION>` matches `CFBundleShortVersionString` in `Reccy.app`.
- The bundle identifier is `com.reccy.mac`, the minimum system is macOS 26.0, and the executable contains both `arm64` and `x86_64` slices.
- The app is archived and signed with Developer ID Application, Hardened Runtime, and a secure timestamp.
- Apple accepts separate notarizations for `Reccy.app` and the signed `.dmg`, both tickets are stapled, Gatekeeper accepts both layers, and the mounted `.dmg` contains the exact verified executable.
- Sparkle 2 packages the update `.zip` and signs `appcast.xml` pointing to the GitHub Release download URLs.
- `SHA256SUMS` and `release.json` record the exact published artifacts and commit, while dSYMs and Apple notarization logs are retained as GitHub Actions workflow artifacts.

## Cutting a release

1. Verify locally:
   ```sh
   make verify
   ```
2. Update `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, and `Documentation/RELEASE_NOTES.md`, then commit and push to `main`.
3. Confirm CI (`.github/workflows/ci.yml`) and the signed hardware acceptance matrix are green.
4. Create and push the exact release tag:
   ```sh
   git tag v0.3.7
   git push origin v0.3.7
   ```
5. GitHub Actions (`.github/workflows/release.yml`) imports the Developer ID certificate into an ephemeral keychain, builds, signs, notarizes, staples, packages the `.dmg`, Sparkle `.zip`, `appcast.xml`, `SHA256SUMS`, and `release.json`, uploads dSYMs and notarization logs as workflow artifacts, publishes the GitHub Release, and destroys all temporary credentials.

Never upload a Sparkle private key, Developer ID certificate, notarization credential, or unnotarized archive.

## Required GitHub Actions secrets

Configure these secrets in the `release` deployment environment:

| Secret | Purpose |
| :--- | :--- |
| `DEVELOPER_ID_P12_BASE64` | Base64-encoded Developer ID Application `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | Password for the `.p12` |
| `APPLE_DEVELOPMENT_TEAM` | 10-character Apple Team ID |
| `APP_STORE_CONNECT_KEY_P8_BASE64` | Base64-encoded App Store Connect API `.p8` key |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API Key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API Issuer ID |
| `SPARKLE_PRIVATE_KEY_BASE64` | Base64-encoded Sparkle 2 EdDSA private key |

Protect the `release` environment with required reviewers, restrict tag creation, require CI on `main`, and rotate any credential immediately if a workflow log or artifact ever exposes it.

## Stable development installs

Use `make install-dev` (which runs `scripts/install-development.sh`) for `/Applications/Reccy.app`. It refuses ad-hoc signing, verifies the bundle identity and team, compares the designated code requirement with the installed app, stages the replacement on the same volume, and restores the prior app if the swap fails. This stable identity is what lets macOS retain Direct Screen & System Audio Access, Camera, and Microphone grants across rebuilds.

Build and test outputs are placed in `~/Library/Developer/Xcode/DerivedData/Reccy` by default. Keeping runnable bundles out of the repository prevents macOS from treating routine builds inside Documents as protected-folder access.
