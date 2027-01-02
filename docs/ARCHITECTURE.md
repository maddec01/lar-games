# Lar Games — Architecture

## Design Invariants

1. **Lightness first:** Native SwiftUI + AppKit on Apple silicon, zero Electron/webviews, **zero Lar-owned idle polling** (~0% quiescent CPU). Minimal dependencies: Sparkle 2 for self-updates and Apple system frameworks (`libsqlite3`, `CryptoKit`, `Security`, `GameController`, `AppKit`, `SwiftUI`) for everything else.
2. **Zero Steam hacks:** Never mutate macOS Steam's `config.vdf`, never parse binary AppInfo V42 caches, and never install background launch guards. Local Steam discovery is strictly read-only (`libraryfolders.vdf` + `appmanifest_*.acf`).
3. **Local-first, sync-ready:** SQLite (`WAL` mode) stays strictly local on the Mac. Tables are designed for future cross-device sync (separating logical identity from machine-local paths), while today only immutable Save Vault blobs and manifests may live in iCloud Drive or a custom sync folder.
4. **Lar identity:** Matches `lar-brand` geometry (`CORNER = 3 / 27.52`, `BLOCK_R = 0.14`, `#355292` accent, light `#0B0B0C` / dark `#F4F4F5` mark inks) using OKLCH hue `345` for Games.
5. **Distribution:** Non-sandboxed Developer ID + Hardened Runtime `arm64` macOS app (macOS 26+, macOS 27+ for Windows ARM64 FEX). When an optional Developer ID provisioning profile (`MACOS_PROVISIONING_PROFILE`) is embedded at build time, the app uses zero-prompt Data Protection Keychain; otherwise it falls back to an app-private encrypted vault.

## Repository Layout

```
lar-games/
├── LarGames.xcodeproj/              # macOS arm64 app target + Sparkle 2 SPM dependency
├── LarGames/                        # Native SwiftUI + AppKit app
│   ├── LarGamesApp.swift            # Main & Settings windows, commands
│   ├── AppDelegate.swift            # Sparkle 2 updater controller, lifecycle
│   ├── Brand/                       # Lar mark/lockup & minimalist vector platform glyphs
│   ├── Controller/                  # GCController navigation (DualSense, Xbox, Nintendo)
│   ├── DesignSystem/                # Spacing, colors, motion, components, floating sidebar pane
│   ├── Presentation/                # Launch screen, window arrangement, Couch fullscreen
│   ├── Services/                    # AppKit/NSWorkspace bridge for core session monitor
│   ├── State/                       # AppState, LibraryIndex (derived shelves), GamePlayState
│   └── Views/                       # Main window, shelves/grid, detail, Couch Mode, sheets, Settings
├── Packages/LarGamesCore/           # SwiftPM core library (macOS 26+, Swift 6 strict concurrency)
│   ├── Sources/LarGamesCore/
│   │   ├── Models/                  # Domain models & sync metadata
│   │   ├── Persistence/             # Actor-isolated SQLite3 store, forward migrations, repository
│   │   ├── Discovery/               # Read-only VDF/ACF parser; Steam, standalone & ROM scanners
│   │   ├── Presentation/            # Window planner, per-game menu bar pref, process identity
│   │   ├── Runtimes/                # RuntimeRegistry, EmulatorSuggestionCatalog, RuntimeManager,
│   │   │                            # RuntimeUpdateService, RuntimeConfigurationService & Configurators/
│   │   ├── Runners/                 # GameRunner protocol, DisplayPolicyEngine, EnvironmentAllowlist,
│   │   │                            # ExecutableResolver, WinePrefixManager, per-runner implementations
│   │   ├── Security/                # Data Protection Keychain + encrypted local fallback vault
│   │   ├── Steam/                   # QR auth, owned games/appdetails, managed DepotDownloader
│   │   ├── Telemetry/               # Event-driven zero-polling session monitor & restart reattach
│   │   ├── Achievements/            # Steam Web API, RetroAchievements + ROM hasher, unified feed
│   │   ├── SaveVault/               # Ludusavi + emulator resolver, DurableFileIO, journaled SaveVaultManager
│   │   └── Artwork/                 # Multi-slot providers, CGImageSource downsampled cache, art packs
│   └── Tests/LarGamesCoreTests/     # Swift Testing unit & integration suites
├── docs/                            # SPEC.md and ARCHITECTURE.md
├── scripts/                         # build-release.sh
└── .github/                         # Lockup assets, CI/Release workflows & Node test scripts
```

## Subsystems

### 1. Persistence & Sync-Ready Schema (`Persistence/`)

- Actor-isolated `SQLiteDatabase` over Apple's `libsqlite3` (`WAL`, `foreign_keys = ON`, forward-only `schema_migrations`) at `~/Library/Application Support/Lar Games/library.sqlite`.
- **Future sync boundary:** Cross-device sync is not active yet, but tables already separate portable identity (carrying `sync_id`, `updated_at`, `deleted_at`, `revision`, `device_id`) from machine-local state:
  - **Portable tables:** `games` (keyed by deterministic `canonical_key` — `steam:<appId>`, `rom:<system>:<hash>`, folder-scoped provisional `rom-provisional:*` excluded until hashed, `macos:<bundleId>` — with UUIDv5 `sync_id`; playtime and `last_played_at` are derived from `play_sessions`), `game_overrides` (portable overrides, with local-only paths excluded at export), `play_sessions` (append-only history; live-tracking columns stay local), `achievements` (account-scoped with separate `unlocked_at` and `hardcore_unlocked_at`), and `save_snapshots` (content-addressed metadata & per-root availability manifests).
  - **Machine-local tables:** `game_installations` (coexisting `macos`/`windows`/`rom` & `steam`/`lar`/`user` installs), `game_artwork` (multi-slot cache paths + content fingerprints), `library_folders`, `rom_aliases`, and `sync_state`.
- Intended conflict policy: LWW on `(revision, updated_at, device_id)` for mutable records; set-union for append-only `play_sessions` and `save_snapshots`.

### 2. Steam Integration & Windows Runtime (`Steam/`, `Runners/WindowsProtonRunner.swift`, `Runners/WinePrefixManager.swift`)

- **Discovery:** Read-only parsing of `libraryfolders.vdf` and `appmanifest_*.acf` (no sign-in required). Owned uninstalled games come from `IPlayerService/GetOwnedGames` using Steam QR `MobileApp` tokens (auto-refreshed via `GenerateAccessTokenForApp`) or an optional Steam Web API key; platform availability is fetched lazily from Valve's `store.steampowered.com/api/appdetails?filters=platforms`.
- **Install & Launch:**
  - Native macOS builds default to `steam://install/<appId>` (`install_owner = steam`) and launch via `steam://rungameid/<appId>` (or direct `.app` launch for DRM-free/overridden titles).
  - Windows builds install via SHA-256–verified arm64 `DepotDownloader` (`-os windows`, interactive QR/Steam Guard, child-only `HOME` in `0700` `SteamSession/` so credentials never appear in argv) into `<StorageRoot>/Library/Steam/<appId>/windows/` (`install_owner = lar`). Ambiguous executables resolve via ranked scanning or a first-launch picker persisted per installation.
- **ARM64 Windows Runtime Provenance:** Native ARM64 Wine + FEX requires Apple's restricted entitlements (`com.apple.developer.cross-architecture-support`, `com.apple.security.custom-x18-abi-toggle`) on the `wine` loader binary. Lar Games never modifies or re-signs it; it uses an intact managed `Protium.app` bundle or auto-detected `/Applications/Protium.app/Contents/SharedSupport/runtime` after verifying Team ID, required entitlements, `wineserver`, and `lsteamclient.so`.
- **Prefix Isolation:** Each Windows game runs in `<StorageRoot>/Prefixes/<gameId>/`. `WinePrefixIsolator` and `WinePrefixPreparer` (`WinePrefixManager.swift`) finish prefix bootstrap before launch, repair half-initialized prefixes in place while preserving saves, and replace any external symlinks under `drive_c/users/<user>/` with real in-prefix directories.

### 3. Runners, Runtimes & Post-Install Configuration (`Runners/`, `Runtimes/`)

- Every backend implements `GameRunner` (`runtimeStatus()`, `displayPolicySupport(for:)`, `install(request:progress:)`, `prepareLaunch(...)`, `savePathSpecs(...)`).
- **Runners:** `NativeMacOSRunner`, `WindowsProtonRunner`, `RetroArchRunner`, `PPSSPPRunner`, `DolphinRunner`, `SwitchRunner` (`MacGlantine`), and `StandaloneEmulatorRunner` covering curated Apple Silicon native emulators defined in `EmulatorSuggestionCatalog` (zero Rosetta/x86-only builds). Resolution order: per-game override > build variant > per-system preference > installed suggestion > catalog recommendation.
- **Trust Chain & Managed Installs (`RuntimeManager`, `RuntimeUpdateService`):**
  - Update checks run on demand and when checking missing dependencies at startup (zero idle polling), restricting downloads to an exact allowlist of official HTTPS hosts with streaming progress, size caps, and cancellation.
  - Authenticity anchors required before promotion: Protium (Developer ID Team signature + Apple FEX entitlements, plus GitHub SHA-256 when published), RetroArch and Dolphin (Developer ID Team signatures), standalone emulators (GitHub Release SHA-256 `digest`, falling back to an official releases link when no digest is published), and DepotDownloader (GitHub Release or pinned SHA-256, selecting a verifiable release or reporting failure). Nightly arm64 libretro cores lack upstream hashes/signatures and are confined by host allowlist, 64 MB cap, and safe archive validation.
  - Archives and silent DMG mounts validate every entry against path traversal, hardlinks, and symlink escapes before atomic `renamex_np` swap into `Runtimes/<id>/current` (preserving `previous` for rollback). Active sessions pin their managed runtime path so updates/uninstalls cannot mutate in-use runtimes.
- **Unified Storage & Modular Configurators (`Runtimes/Configurators/`):**
  - `<StorageRoot>` (default `~/Library/Application Support/Lar Games` or a user-chosen folder/external SSD) holds `Runtimes/`, `Cores/`, `EmulatorData/<id>/`, `SaveVault/`, `Prefixes/`, `Library/`, and `ArtworkCache/`, keeping only minimal machine-local state (`library.sqlite`, `RestoreRecovery/`, `RunTmp/`, `SteamSession/`, `Auth/`) on the Mac.
  - Per-runtime configurators run after install/update and when relevant settings change, merging Lar-managed keys while preserving user keys and enforcing symlink confinement. Emulators with verified CLI/env isolation (`RetroArch`, `Dolphin`, `PPSSPP 2.0+`, `Ryubing`, `Vita3K`, `xemu`, `ares`, `mGBA`) isolate into `EmulatorData/<id>/` once configured (never hijacking unmanaged `/Applications` installs or legacy macOS saves); others are labeled `Emulator-Managed Data`. Unavailable custom storage roots fail closed for managed launches/installs and isolated saves.
- **Strict Exact-Key `EnvironmentAllowlist`:** Precedence is `Sanitized Host Baseline < Runner Defaults < Per-Game Override < Runner-Owned Isolation Vars Last`. Broad wildcards (`WINE*`, `SDL_*`) are forbidden; only explicitly allowlisted graphics, Wine/Proton (`WINEDLLOVERRIDES` syntax-validated), and SDL controller keys are accepted.

### 4. Display Policy, Window Control & Launch Screen (`Runners/DisplayPolicyEngine.swift`, `Presentation/`)

| Runner | Desktop Window | Fullscreen + Menu Bar | Couch Fullscreen | Entire Screen |
| --- | --- | --- | --- | --- |
| **RetroArch** | Supported | Supported (borderless below menu bar) | Supported | Approximate |
| **Dolphin** | Supported | Approximate (sized window below menu bar) | Supported | Approximate |
| **PPSSPP** | Supported | Approximate (`--appendconfig` window bounds) | Supported | Supported (`SDL_VIDEO_MAC_FULLSCREEN_SPACES=0`) |
| **Windows Proton/FEX** | Approximate | Approximate | Approximate | Approximate (borderless windows) |
| **Native macOS** | Approximate | Approximate | Approximate | Approximate (direct SDL titles) |
| **Switch / Standalone** | Approximate | Approximate | Supported (when fullscreen flag exists) | Approximate |

- `GameWindowPlanner` maps `(DisplayPolicy, window, screen)` to a concrete window action using public macOS Accessibility APIs (never resizing before macOS fullscreen so Wine preserves client sizing).
- `FullscreenMenuBarPreference` journals and temporarily sets per-app `AppleMenuBarVisibleInFullscreen` when window control is enabled, restoring on exit or next startup after a crash.
- `GameStage` overlays the launch screen in the main window (or borderless fullscreen cover from a fullscreen library/Couch Mode), brings pre-game message boxes forward, and waits for the game's Space to close on return.
- `GamePresentationController` samples windows only in bounded bursts during launch/arrange/event changes — never during steady gameplay or while idle.

### 5. Zero-Polling Telemetry (`Telemetry/`)

- Each `LaunchPlan` declares a kernel/event-driven `CompletionStrategy`: `.childProcess` (`DispatchSource` exit), `.appBundle(bundleIdentifier:appURL:)` (`NSWorkspace` launch/terminate), `.steamHandoff(appID:expectedBundleID:)` (bundle + install-path handoff with launcher-exit reattachment), or `.winePrefix(wineserverPath:prefixPath:)` (child `DispatchSource` + `wineserver -w` after confirming server startup).
- `NSWorkspace.willSleepNotification` / `didWakeNotification` exclude Mac sleep from playtime.
- **Pre-dispatch intent & restart reattach:** `play_sessions` is persisted as `launching` with strategy, `LAR_SESSION_ID`, bundle/exe/prefix identity, pinned runtime path, and protected save roots *before* process dispatch, then updated to `running` with `(pid, processStartTime)`. On startup, Lar Games reconciles all unfinished sessions (using `PROC_PIDTBSDINFO` start time and session identity to defeat PID reuse) before admitting launches, running Save Vault recovery, or sweeping `RunTmp/`. Ambiguous `.steamHandoff` sessions (including cold Steam starts or after dismissing the launching banner via **Hide**) keep their save-protection locks until definitively resolved or explicitly cleared via **Unlock Saves…**.

### 6. Credentials & Achievements (`Security/`, `Achievements/`)

- Signed builds with an embedded provisioning profile store secrets in macOS Data Protection Keychain (`works.lar.games`, verified via `SecTaskCopyValueForEntitlement`); all other builds fall back to `Auth/vault.enc` (AES-256-GCM via `CryptoKit` + `HKDF<SHA256>` mixed with `IOPlatformUUID`, `0600` in `0700`), never prompting via legacy Login Keychain.
- Steam achievements sync via `IPlayerService/GetGameAchievements` + `GetUserAchievements` (or `ISteamUserStats` with an API key). RetroAchievements exchanges password once (`r=login2`) for `cheevos_token`, discards the password, and hashes supported cartridge ROMs (NES, SNES, N64, GB/GBC/GBA, Genesis, SMS, Game Gear, PCE) and PSP ISOs natively in Swift.
- `RetroArchRunner` isolates every session in `RunTmp/<sessionId>/` (`0700`), stripping Lar-managed keys and `#include` directives from a copy of the user's `retroarch.cfg`, prepending `config_save_on_exit = "false"`, redirecting `rgui_config_directory` and `core_options_path` into the session dir, passing `cheevos_username`/`cheevos_token` (`0600`), and recursively deleting the session dir on exit/reconciliation.

### 7. Safe, Journaled Save Vault (`SaveVault/`)

- Combines curated Ludusavi filesystem paths (Windows registry entries explicitly flagged as unsupported), runner-declared emulator save paths, and per-game custom paths. Every `SavePathSpec` carries an order-independent `rootID`, symlink-resolved `expectedResolvedPath`, and deduplicated availability paths.
- Snapshots wait for writes to settle, verify target volumes are mounted (recording `unavailable` instead of `empty` for offline volumes/dangling symlinks), deduplicate blobs at `<vaultRoot>/blobs/<ab>/<sha256>`, and hash sorted `(rootID, status)` + file entries. Launches, restores, and recovery lock both the game ID and any canonical `.sharedDirectory` containers.
- **Journaled multi-root restore & recovery (`DurableFileIO` + `SaveVaultManager`):**
  1. Verifies plan/game match, approved roots/globs, non-nil `volumeUUID`, and local SHA-256 integrity of every referenced blob (rejecting evicted `.icloud` stubs).
  2. Walks roots from `/` with `O_NOFOLLOW` to hold open directory descriptors and performs all I/O and `F_FULLFSYNC` (fallback `fsync`) strictly descriptor-bound (`openat`/`mkdirat`/`renameat`/`unlinkat`/`fstatat`).
  3. Writes a local `preRestore` backup and `restore-journal.json` in `RestoreRecovery/<restoreId>/` (`0700`) with exact `(createdPaths, overwrittenPaths, prunedPaths)` and phase progression: `preparing` -> `applying` -> `promotingPreRestore` | `committingUndo` -> `committed` | `rolledBack`. Only `.gameScoped` roots are auto-pruned during restore; unscoped `.sharedDirectory` roots are never pruned and surface a UI warning.
  4. Mid-apply errors roll back only the journaled write-set (deleting a `createdPath` only if its hash matches the planned write) when `volumeUUID` + `st_ino` match, or upgrade to a persistent `pendingRecovery` lock if a volume detached/changed.
  5. Transitioning to `promotingPreRestore` (or `committingUndo`) after flushing live files, changed directories, and undo metadata is the durable commit point: crashes after this point finish forward idempotently and never roll back live saves. Corrupt recovery journals engage a recovery barrier rather than deleting backups.

### 8. Artwork, UI & Release Pipeline (`Artwork/`, `LarGames/`, `.github/`, `scripts/`)

- **Artwork:** Multi-slot (`cover`, `hero`, `logo`, `icon`) pipeline combining local sources, Steam CDN, Libretro Thumbnails, RetroAchievements media, and optional SteamGridDB/ScreenScraper/IGDB; `CGImageSource` off-main-actor downsampling into a bounded local `ArtworkCache/` + `NSCache`; stretched 8×8 color swatches instead of live blurs; original minimalist Lar vector platform glyphs.
- **UI:** Shared `DesignSystem` tokens/components and floating sidebar pane (`LarSidebarPane`), pre-derived `LibraryIndex` shelves, unified `GamePlayState`, and `GCController` navigation for desktop and Couch Mode.
- **Updates & Releases:** Sparkle 2 (`SPUStandardUpdaterController`, disabled on unsigned local builds) verifies EdDSA signatures against build-injected `SUPublicEDKey`. CI (`.github/workflows/ci.yml`), conventional-commit checks, and manual `release.yml` (`nightly` -> `nightly-feed`, `stable` -> latest) use `scripts/build-release.sh` and `.github/scripts/release-plan.cjs`.
