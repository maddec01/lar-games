# Contributing

## Develop

Xcode 26+ (macOS 26 SDK or newer) on Apple silicon, plus Node 20+ for CI/release script tests. From the repository root:

```bash
swift test --package-path Packages/LarGamesCore --no-parallel # core unit tests
node --test .github/scripts/*.test.cjs                        # release plan & commit checks
bash scripts/build-release.sh --unsigned                      # arm64 unsigned app, .dmg and .zip in release-assets/
```

You can also open `LarGames.xcodeproj` in Xcode and run the **Lar Games** scheme directly.

Notes:
- Unsigned local builds use ad-hoc signing (`ENABLE_HARDENED_RUNTIME=NO`) so the app launches locally without a Developer ID certificate.
- Sparkle automatic updates require a signed Release build (`SUPublicEDKey` is derived and injected during the Release workflow).
- Native macOS games and emulators require macOS 26+. Windows Steam games via an intact signed native ARM64 Proton + FEX + Metal runtime require macOS 27+.
- Never modify real game saves, ROMs, or Steam config files during development or testing; use isolated temporary directories.

Product behavior lives in [docs/SPEC.md](docs/SPEC.md) and system design in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Keep them in step with behavior changes.

## Commits & Pull Requests

Use [Conventional Commits](https://www.conventionalcommits.org/) with scopes `app`, `core`, `runners`, `saves`, `achievements`, `ui`, `ci`, `icon`, or `docs`. Never push directly to `main`; open a PR against `main`.

## Release

The Release workflow builds an Apple silicon (`arm64`) app, signs it with the maintainer's Developer ID (hardened runtime), notarizes and staples both the app and `.dmg`, generates an EdDSA-signed Sparkle `appcast.xml`, and publishes `.dmg`, `.zip`, `appcast.xml`, and `SHA256SUMS` to GitHub Releases.

The `release` GitHub environment requires secrets `CSC_LINK`, `CSC_KEY_PASSWORD`, `APPLE_API_KEY`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER`, and `SPARKLE_EDDSA_PRIVATE_KEY`, plus variable `APPLE_TEAM_ID`. Optional secrets read by `.github/workflows/release.yml` when set: `MACOS_PROVISIONING_PROFILE` (enables Data Protection Keychain) and `SCREENSCRAPER_DEV_ID` / `SCREENSCRAPER_DEV_PASSWORD` (enables ScreenScraper sign-in).

Start a Release from **Actions → Release → Run workflow** on `main`:
- `nightly` builds `main`'s head once `CI` passed for that commit (published as a prerelease) and updates the rolling `nightly-feed` Sparkle appcast.
- `stable` rebuilds the latest Nightly's commit as `v<version>` and marks it as the latest release (updating `releases/latest/download/appcast.xml`).

To ship a stable release:
1. Bump `CFBundleShortVersionString` in `LarGames/Info.plist` and merge to `main`.
2. Wait for `CI` to pass on `main`, then run **Release** with `channel: nightly`.
3. Once the Nightly publishes and checks out, run **Release** with `channel: stable`.
