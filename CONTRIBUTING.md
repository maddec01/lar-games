# Contributing

## Develop

Xcode 16+ (macOS 15 SDK or newer; Xcode 26+ recommended for macOS 26+ runners) on Apple silicon, plus Node 20+ for CI/release script tests. From the repository root:

```bash
swift test --package-path Packages/LarGamesCore            # core unit tests
node --test .github/scripts/*.test.cjs                     # release plan & commit checks
bash scripts/release-secrets.test.sh                       # secrets wizard tests
bash scripts/build-release.sh --unsigned                   # arm64 unsigned app, .dmg and .zip in release-assets/
```

You can also open `LarGames.xcodeproj` in Xcode and run the **Lar Games** scheme directly.

Note:
- Unsigned local builds use ad-hoc signing (`ENABLE_HARDENED_RUNTIME=NO`) so the app launches locally without a Developer ID certificate.
- Sparkle automatic updates require a signed Release build (`SUPublicEDKey` is derived and injected during the Release workflow).
- Native macOS games and emulators run on macOS 15+. Windows Steam games via an intact signed native ARM64 Proton + FEX + Metal runtime require macOS 27+.

## Compatibility Profiles

Per-game overrides and Metal/DXMT/`MTLD3D_CONFIG` profiles live in `Packages/LarGamesCore/Sources/LarGamesCore/Resources/CompatibilityProfiles.json` (and users can add local overrides without rebuilding the app). All environment variables must conform to the strict exact-key allowlist documented in `docs/ARCHITECTURE.md`.

## Commits & Pull Requests

Use [Conventional Commits](https://www.conventionalcommits.org/) with scopes `app`, `core`, `runners`, `saves`, `achievements`, `ui`, `ci`, `icon`, or `docs`. Never push directly to `main`; open a PR against `main`.

## Release

The Release workflow builds an Apple silicon (`arm64`) app, signs it with the maintainer's Developer ID (hardened runtime), notarizes and staples both the app and `.dmg`, generates an EdDSA-signed Sparkle `appcast.xml`, and publishes `.dmg`, `.zip`, `appcast.xml`, and `SHA256SUMS` to GitHub Releases.

Before the first Release, and whenever the certificate, API key, or Sparkle EdDSA key changes, run:

```bash
bash scripts/release-secrets.sh          # needs gh logged in as a repo admin
bash scripts/release-secrets.sh --dry-run # preview without changing GitHub
```

Start a Release from **Actions → Release → Run workflow** on `main`:
- `nightly` builds `main`'s head once `CI` passed for that commit (published as a prerelease). After publication, the workflow copies the signed appcast to the persistent `nightly-feed` prerelease and verifies the public download against the generated file.
- `stable` rebuilds the latest Nightly's commit as `v<version>` and marks it as the latest release (which updates `releases/latest/download/appcast.xml`).

To ship a stable release:
1. Bump `CFBundleShortVersionString` in `LarGames/Info.plist` and merge to `main`.
2. Wait for `CI` to pass on `main`, then run **Release** with `channel: nightly`.
3. Once the Nightly publishes and checks out, run **Release** with `channel: stable`.
