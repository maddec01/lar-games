# Lar Games — Architecture & Implementation Plan

## Vision & Principles

Lar Games is a pure native Apple silicon macOS application (SwiftUI + AppKit, zero Electron/webviews) that unifies native macOS Steam games, Windows Steam games (via an intact signed ARM64 Proton + FEX + Metal runtime), standalone macOS apps, and console/handheld emulators into a single lightweight launcher.

Design invariants:
1. **Lightness first:** Fast startup, minimal idle RAM, **zero Lar-owned polling loops** and negligible quiescent CPU (~0%) while idle (with configurable Sparkle 2 automatic update checks enabled by default in signed builds and toggleable in Settings, plus launch/user-triggered dependency checks). Minimal third-party dependencies: Sparkle 2 for app self-updates (and optionally `rcheevos` hashing C sources if disc-image RA hashing is added later, documented in `THIRD_PARTY_NOTICES.md`); Apple system frameworks (`libsqlite3`, `CryptoKit`, `Security`, `GameController`, `AppKit`, `SwiftUI`) for everything else.
2. **Zero Steam hacks:** Never modify macOS Steam's `config.vdf`, never reverse-engineer AppInfo V42 binary caches, never install background launch guards. Local Steam library discovery is strictly read-only (`libraryfolders.vdf` + `appmanifest_*.acf`).
3. **Local-first, sync-ready:** All state lives in a strictly local SQLite database (`WAL` mode, never stored in iCloud Drive) and a content-addressed Save Vault (local by default, or user-chosen iCloud Drive / custom sync folder for immutable blobs & manifests only). Synced tables separate logical identity from machine-local paths and carry `sync_id`, `updated_at`, `deleted_at`, `revision`, and `device_id`.
4. **Zero-config by default, power-user accessible:** Smart defaults backed by a safe, strictly allowlisted JSON compatibility database, with per-game overrides tucked cleanly behind each game's detail view.
5. **Lar visual identity:** Matches `lar-brand/brand/SPEC.md` and `lar-brand/tools/build.mjs` exact geometry (flat bar ends, square inner corner, `CORNER = 3 / 27.52`, `BLOCK_R = 0.14`, `#355292` accent, light `#0B0B0C` / dark `#F4F4F5` mark inks, and a dedicated unused OKLCH hue `345` for Games).
6. **Distribution & signing model:** Non-sandboxed Developer ID + Hardened Runtime macOS app (required to launch external apps, read external Steam/ROM volumes, and snapshot saves across `~/Library/Application Support`), with minimal notarization-safe entitlements.

---

## Repository & Module Structure

```
lar-games/
├── LarGames.xcodeproj/              # Native macOS arm64 app project (macOS 26+ target, Sparkle 2 SPM)
├── LarGames/                        # Native SwiftUI + AppKit macOS application
│   ├── LarGamesApp.swift            # App entry point, main and Settings windows, commands
│   ├── AppDelegate.swift            # Sparkle 2 SPUStandardUpdaterController, lifecycle
│   ├── Brand/                       # Lar mark/lockup SwiftUI shapes matching lar-brand geometry
│   ├── Controller/                  # GCController navigation (DualSense, Xbox, Nintendo)
│   ├── Presentation/                # Window control, launch screen, Couch Mode fullscreen
│   ├── DesignSystem/                # Spacing, metrics, semantic colors, motion, shared components and the floating
│   │                                # sidebar pane, matching lar-apple's LarDesignSystem
│   ├── State/                       # AppState, LibraryIndex (derived shelves), play state shared by every page
│   ├── Views/                       # Sidebar, Home, Search, Grid, Detail, Overrides Sheet, Settings + Display Previews,
│   │                                # Achievements Feed, Save Vault, Runtimes & Updates, Couch Mode
│   ├── Assets.xcassets/             # AppIcon generated from lar-brand geometry (hue 345)
│   ├── Info.plist                   # Bundle metadata + Sparkle 2 SUFeedURL / SUPublicEDKey
│   └── LarGames.entitlements
├── Packages/
│   └── LarGamesCore/                # SwiftPM core library (macOS 26+, Swift 6 strict concurrency)
│       ├── Package.swift
│       ├── Sources/LarGamesCore/
│       │   ├── Models/              # Domain models & sync metadata
│       │   ├── Persistence/         # Direct SQLite3 store, migrations, minimal sync hooks
│       │   ├── Discovery/           # Read-only VDF/ACF parser, Steam, Standalone & ROM scanners
│       │   ├── DisplayPolicy/       # DisplayPolicy + Runner × Mode capability matrix & translator
│       │   ├── Presentation/        # Window planner, per-game menu bar preference, session process identity
│       │   ├── Compatibility/       # Strict allowlisted bundled + user JSON compatibility profiles
│       │   ├── Runtimes/            # Modular RuntimeRegistry, RuntimeConfiguration + Configurators/ (ConfigFileUtilities, RetroArch, Dolphin, PPSSPP, Switch/Ryubing, Windows, Vita3K, Xemu, Ares, MGBA, AppManaged), RuntimeConfigurationService, RuntimeManager, RuntimeUpdateService, EmulatorSuggestionCatalog
│       │   ├── Runners/             # GameRunner protocol, DisplayPolicyEngine, CompatibilityProfileEngine, ExecutableResolver, WinePrefixManager, and per-runner implementations (NativeMacOS, WindowsProton, RetroArch, PPSSPP, Dolphin, Switch, StandaloneEmulator, RunnerRegistry)
│       │   ├── Security/            # KeychainStore (works.lar.games)
│       │   ├── Steam/               # Owned-games Web API + appdetails platforms, managed DepotDownloader installer (QR/Steam Guard), read-only Steam bridge
│       │   ├── Telemetry/           # Event-driven zero-polling session monitor (pre-dispatch intent, wineserver -w, NSWorkspace, DispatchSource, sleep exclusion, restart reattach)
│       │   ├── Achievements/        # Steam Web API, RetroAchievements + ROM hasher, unified feed
│       │   ├── SaveVault/           # Logical-root Ludusavi + emulator resolver, journaled multi-root restore with promoted preRestore & volume-verified recovery
│       │   ├── Artwork/             # Multi-slot artwork providers (local, Steam CDN, Libretro, RA, optional SteamGridDB/ScreenScraper/IGDB), CGImageSource downsampling cache, Lar console glyphs
│       │   └── Resources/
│       │       ├── CompatibilityProfiles.json
│       │       ├── RuntimeCatalog.json
│       │       └── LudusaviManifestSubset.json
│       └── Tests/LarGamesCoreTests/
├── docs/
│   ├── ARCHITECTURE.md
│   └── SPEC.md
├── scripts/
│   ├── build-release.sh             # arm64 Release build, sign/notarize/staple, DMG/ZIP, Sparkle appcast, SHA256SUMS
│   ├── release-secrets.sh           # Interactive GitHub release environment secrets wizard
│   ├── release-secrets.test.sh
│   └── generate-app-icon.swift      # Reproducible Lar Games AppIcon generator copying lar-brand/tools/build.mjs constants
├── .github/
│   ├── workflows/{ci,conventional-commits,release}.yml
│   ├── scripts/{release-plan,conventional-commits}.{cjs,test.cjs}
│   ├── ISSUE_TEMPLATE/{bug_report,feature_request,compatibility_profile}.yml
│   └── PULL_REQUEST_TEMPLATE.md
├── AGENTS.md
├── CONTRIBUTING.md
├── THIRD_PARTY_NOTICES.md
└── README.md
```

---

## Core Subsystems

### 1. Persistence & Sync-Ready Schema (`Persistence/`)
- Uses Apple's system `SQLite3` C API through a thread-safe Swift actor `SQLiteDatabase` inside a single transaction boundary for catalog and session writes.
- `PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;`.
- **SQLite is strictly local** (`~/Library/Application Support/Lar Games/library.sqlite`) and is NEVER placed inside an iCloud Drive sync folder.
- Versioned forward-only schema migrations (`schema_migrations` table).

#### Table Separation: Synced Identity vs. Machine-Local State

Synced tables carry `sync_id TEXT UNIQUE NOT NULL`, `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL`, and `device_id TEXT NOT NULL`. For `games`, `sync_id` is derived deterministically (UUIDv5 over `canonical_key`, with canonical-key merge on sync import; `rom-provisional:*` rows are excluded from sync export until hashed and promoted, recomputing `sync_id` on promotion) so two Macs scanning the same Steam AppID or ROM hash never collide. Similarly, `game_overrides` and `achievements` merge by natural key (`(game_sync_id)` and `(game_sync_id, provider, account_id, external_id)`) on sync import. Cross-device sync payloads reference titles by `games.sync_id` and exclude machine-local columns (such as `play_sessions.installation_id` and live-tracking columns). Conflict resolution uses last-writer-wins on `(revision, updated_at, device_id)` for mutable records and set-union for append-only `play_sessions` and `save_snapshots`.

1. **`games` (synced logical title identity — no machine-local paths)**
   - `id TEXT PRIMARY KEY`
   - `sync_id TEXT UNIQUE NOT NULL` (deterministic UUIDv5 of `canonical_key`)
   - `canonical_key TEXT UNIQUE NOT NULL` — deterministic cross-device key:
     - Steam: `steam:<appId>`
     - ROM (hashed): `rom:<system>:<contentHash>`
     - ROM (provisional before hashing): `rom-provisional:<system>:<sha256(libraryFolderID + ":" + relativePath)>` (scoped to both library folder and relative path so two folders with identically named ROMs never collide; promoted cleanly in-place or merged into `rom:<system>:<contentHash>` once hashed)
     - Standalone macOS app: `macos:<bundleIdentifier>` (fallback `macos:name:<normalizedName>`)
   - `title TEXT NOT NULL`, `source TEXT NOT NULL`, `platform_system TEXT NOT NULL`
   - `steam_app_id INTEGER` (nullable)
   - `supported_builds_json TEXT` (cached first-party platform availability, e.g. `["macos","windows"]`)
   - `is_favorite INTEGER NOT NULL DEFAULT 0`
   - `preferred_build TEXT` (`macos` | `windows` | `auto`)
   - `steam_playtime_seconds INTEGER` (optional read-only baseline imported from Steam)
   - `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL DEFAULT 1`, `device_id TEXT NOT NULL`
   - *Note:* Total Lar playtime and `last_played_at` are **derived via SQL aggregation from `play_sessions`** rather than stored as mutable counters, preventing cross-device conflicts. Multi-slot artwork (`cover`, `hero`, `logo`, `icon`) lives in the dedicated `game_artwork` table.

2. **`game_artwork` (multi-slot artwork metadata; cached files stay strictly local)**
   - `id TEXT PRIMARY KEY`
   - `game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `slot TEXT NOT NULL` (`cover` | `hero` | `logo` | `icon`)
   - `provider_id TEXT NOT NULL` (`local` | `steam_cdn` | `libretro` | `retroachievements` | `steamgriddb` | `screenscraper` | `igdb` | `user_custom`)
   - `source_url TEXT` (remote URL or local source reference)
   - `local_cache_path TEXT` (machine-local relative path inside `ArtworkCache/`, never synced)
   - `is_user_override INTEGER NOT NULL DEFAULT 0` (automated scrapes never overwrite user-selected art)
   - `width INTEGER`, `height INTEGER`
   - `source_fingerprint TEXT` (SHA-256 content digest for local artwork so in-place image replacements refresh mounted views regardless of mtime or dimensions)
   - `updated_at REAL NOT NULL`
   - `UNIQUE(game_id, slot)`

3. **`game_installations` (machine-local ONLY — never synced)**
   - `id TEXT PRIMARY KEY`
   - `game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `build_variant TEXT NOT NULL` (`macos` | `windows` | `rom`)
   - `install_owner TEXT NOT NULL` (`steam` | `lar` | `user`) — tracks whether macOS Steam, Lar Games (`DepotDownloader`), or the user's ROM/app folder owns the installation
   - `install_path TEXT NOT NULL`
   - `executable_path TEXT`
   - `installed_build_id TEXT`
   - `update_required INTEGER NOT NULL DEFAULT 0` (for `steam`-owned installs: derived consistently from local ACF `StateFlags` bit `0x2` OR non-empty non-zero `TargetBuildID != buildid`; for `lar`-owned installs: refreshed/updated on demand via `DepotDownloader`)
   - `wine_prefix_path TEXT` (local isolated prefix path or custom local override)
   - `custom_executable_path TEXT`
   - `rom_hash TEXT`
   - `provisional_key TEXT` (records the folder-scoped provisional ROM key so promoted ROMs match cleanly on rescan)
   - `last_verified_at REAL`
   - Partial unique indexes: `UNIQUE(game_id, build_variant, install_owner) WHERE build_variant != 'rom'` (so macOS & Windows builds and Steam-managed & Lar-managed copies coexist cleanly with default precedence `steam` over `lar` for macOS and `lar` over `steam` for Windows) and `UNIQUE(game_id, build_variant, install_owner, install_path) WHERE build_variant = 'rom'` (so multi-copy ROM merges preserve every path and `play_sessions.installation_id` link).

4. **`game_overrides` (synced portable overrides)**
   - `id TEXT PRIMARY KEY`, `sync_id TEXT UNIQUE NOT NULL`
   - `game_id TEXT UNIQUE NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `preferred_build TEXT`, `runner_id TEXT`, `display_policy TEXT`
   - `launch_args_json TEXT`, `env_vars_json TEXT` (validated against strict exact-key allowlist at launch)
   - `custom_save_paths_json TEXT` (logical/portable save path specs)
   - `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL DEFAULT 1`, `device_id TEXT NOT NULL`

5. **`play_sessions` (append-only, synced; local tracking fields excluded from sync)**
   - `id TEXT PRIMARY KEY`, `sync_id TEXT UNIQUE NOT NULL`
   - `game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `installation_id TEXT REFERENCES game_installations(id) ON DELETE SET NULL` *(local-only, excluded from sync)*
   - `runner_id TEXT NOT NULL`, `device_id TEXT NOT NULL`
   - `started_at REAL NOT NULL`, `ended_at REAL`, `sleep_excluded_seconds INTEGER NOT NULL DEFAULT 0`
   - `duration_seconds INTEGER NOT NULL DEFAULT 0`
   - `exit_code INTEGER`, `status TEXT NOT NULL` (`launching` | `running` | `completed` | `interrupted`)
   - Local live-tracking fields *(excluded from sync, persisted BEFORE process dispatch for crash/restart reattach)*: `launch_strategy TEXT NOT NULL` (`child_process` | `app_bundle` | `steam_handoff` | `wine_prefix`), `tracked_pid INTEGER`, `tracked_pid_start_time REAL`, `tracked_bundle_id TEXT`, `tracked_executable_path TEXT`, `tracked_wine_prefix TEXT`, `pinned_runtime_path TEXT`, `protected_save_roots_json TEXT`
   - `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL DEFAULT 1`

6. **`achievements` (synced, account-scoped, separate softcore/hardcore timestamps)**
   - `id TEXT PRIMARY KEY`, `sync_id TEXT UNIQUE NOT NULL`
   - `game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `provider TEXT NOT NULL` (`steam` | `retroachievements`)
   - `account_id TEXT NOT NULL` (SteamID64 or RA username — prevents mixing accounts)
   - `external_id TEXT NOT NULL`
   - `title TEXT NOT NULL`, `description TEXT`, `icon_url TEXT`, `points INTEGER NOT NULL DEFAULT 0`
   - `unlocked_at REAL` (standard/softcore unlock timestamp)
   - `hardcore_unlocked_at REAL` (separate Hardcore unlock timestamp so upgrading Softcore → Hardcore preserves history)
   - `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL DEFAULT 1`, `device_id TEXT NOT NULL`
   - `UNIQUE(game_id, provider, account_id, external_id)`

7. **`save_snapshots` (synced metadata)**
   - `id TEXT PRIMARY KEY`, `sync_id TEXT UNIQUE NOT NULL`
   - `game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE`
   - `device_id TEXT NOT NULL`, `created_at REAL NOT NULL`
   - `trigger TEXT NOT NULL` (`autoExit` | `manual` | `preRestore`)
   - `content_hash TEXT NOT NULL` (deterministic SHA-256 over sorted per-root `(rootID, status)` headers AND captured `(rootID, relativePath, blobSHA256)` entries — ensuring an `unavailable` root never hashes identically to an `empty` root)
   - `file_count INTEGER NOT NULL`, `total_bytes INTEGER NOT NULL`
   - `manifest_json TEXT NOT NULL` (includes per-root `status`: `captured` | `unavailable` | `empty`), `note TEXT`
   - `updated_at REAL NOT NULL`, `deleted_at REAL`, `revision INTEGER NOT NULL DEFAULT 1`

8. **`library_folders`, `rom_aliases` & `sync_state` (machine-local)**
   - `library_folders(id, path UNIQUE, kind, system_hint, created_at)` (deterministic UUIDv5 `id` from `kind + path`)
   - `rom_aliases(provisional_key PRIMARY KEY, game_id REFERENCES games(id) ON DELETE CASCADE, install_path)` (preserves promoted ROM associations across folder removal and re-add)
   - `sync_state(provider_id PRIMARY KEY, last_cursor, last_synced_at)`

---

### 2. Steam Integration, Installation & Windows Runtime Provenance

#### Zero-Hack Steam End-to-End Flow
- **Local Library Discovery (zero sign-in required):** Read-only parsing of `~/Library/Application Support/Steam/steamapps/libraryfolders.vdf` (plus user-added Steam roots) and `appmanifest_*.acf`. Detects macOS `.app` bundles, Windows `.exe` targets, `InstallScript.vdf`, and pending updates (`StateFlags` bit `0x2` OR non-empty non-zero `TargetBuildID != buildid`). Never reads binary AppInfo V42 caches, never writes `config.vdf`, and never queries third-party metadata proxies.
- **Owned-Library & Platform Availability Discovery (uninstalled games):**
  - Users sign in via native **Steam Mobile App QR Code** (`IAuthenticationService/BeginAuthSessionViaQR` + `PollAuthSessionStatus` + automatic `GenerateAccessTokenForApp` refresh, storing `steamAccessToken`, `steamRefreshToken`, `steamAccountName`, and JWT-extracted `steamID64` in `KeychainStore`) — or optionally via a Steam Web API key. Local `loginusers.vdf` is read strictly read-only as a setup hint.
  - `IPlayerService/GetOwnedGames` lists owned installed and uninstalled titles (with playtime and last-played timestamps) in both the library and the dedicated **Steam** page.
  - Platform availability (`mac` vs. `windows`) for uninstalled titles is fetched lazily (one app per request with local caching, throttling, and backoff) from Valve's first-party Store API (`https://store.steampowered.com/api/appdetails?appids=<appId>&filters=platforms`, requires no API key). If offline/unknown, the install sheet lets the user pick macOS or Windows explicitly.
- **Depot Installation & Build Selection (`install()` → `InstallOutcome`):**
  - `install()` returns `InstallOutcome`: `.installed(GameInstallation)` | `.handedOffToSteam(appID: Int)` | `.cancelled`.
  - *Native macOS build (default when `platforms.mac == true`):* Triggers `steam://install/<appId>` returning `.handedOffToSteam(appID)` so macOS Steam installs into its own library with full Steamworks DRM & automatic Steam updates (and library rescan picks up the new ACF once Steam finishes). Users can alternatively choose a Lar-managed depot download via `DepotDownloader -os macos` (`install_owner = lar`).
  - *Windows build:* Downloads via managed arm64 `DepotDownloader` (pinned in bundled `RuntimeCatalog.json`, SHA-256 verified) using `-os windows`, `-remember-password`, and interactive QR (`-qr`) / Steam Guard login (never passing passwords/tokens via CLI argv visible in `ps`). A child-only `HOME` environment override routes `DepotDownloader`'s .NET `IsolatedStorage` session data strictly inside an app-private `0700` directory (`~/Library/Application Support/Lar Games/SteamSession/`), writing game files into `~/Library/Application Support/Lar Games/Library/Steam/<appId>/windows/` (`install_owner = lar`) — without Rosetta and without ever touching macOS Steam's `config.vdf`. Updates for `lar`-owned installs re-run `DepotDownloader` on user request.
- **Launch Target & Argument Resolution (for `lar`-owned installs without local AppInfo):**
  1. User `custom_executable_path` / `GameOverride.launchArgs`
  2. Bundled or user `CompatibilityProfile` (`launchTarget`, `launchArgs`)
  3. Ranked executable scanner inside `install_path` (excluding redistributables, uninstallers, and crash handlers such as `vcredist*`, `dxsetup*`, `CrashHandler*`, `unins*`)
  4. First-launch executable picker sheet persisted to `game_installations.custom_executable_path` when ambiguous or multi-binary.
- **Launch Path by `install_owner`:**
  - `install_owner == steam` (native macOS): Launches via `steam://rungameid/<appId>` when Steamworks is present (or direct `.app` bundle launch for DRM-free/overridden titles).
  - `install_owner == lar` (native macOS): Launches directly via resolved executable/bundle with `SteamAppId`/`SteamGameId` set (note: DRM titles calling `SteamAPI_RestartAppIfNecessary` require a `steam`-owned install, which is why `steam://install/<appId>` is the default for native macOS builds).
  - Windows (`install_owner == lar` or `steam`): Launches via the intact signed ARM64 Proton/FEX + Metal runtime inside an isolated per-game `WINEPREFIX`, setting `SteamAppId`, `SteamGameId`, and `STEAM_COMPAT_CLIENT_INSTALL_PATH` so the runtime's bundled `lsteamclient.so` bridges to standard unmodified macOS Steam's IPC.
- **Steam Achievements:** Uses Keychain-stored Steam QR `access_token` (auto-refreshed via `refresh_token`) or optional Steam Web API key (`IPlayerService/GetGameAchievements` + `ISteamUserStats/GetSchemaForGame` + `GetPlayerAchievements`), surfaced in the Unified Achievements feed, inside Game Details, and as a Lar Video–style punched-slot progress bar (`larArtworkProgress`) on game thumbnails.

#### ARM64 Windows Runtime Provenance & Entitlements
- On Apple silicon (macOS 27+), native ARM64 Wine + FEX requires Apple's restricted entitlements (`com.apple.developer.cross-architecture-support` and `com.apple.security.custom-x18-abi-toggle`) on the `wine` loader binary. Re-signing or rebuilding from source without Apple's entitlement grant will not execute x86_64 Windows code.
- Therefore, Lar Games **never modifies or re-signs** the Wine loader binary. It resolves the Windows runtime in order:
  1. **Managed intact upstream Protium bundle** installed directly by Lar Games under `~/Library/Application Support/Lar Games/Runtimes/proton-arm64/current/Protium.app/Contents/SharedSupport/runtime` (or direct `Runtimes/proton-arm64/current`), downloaded from `0xLeathery/protium` GitHub Releases with pre-mount SHA-256 verification and individual `codesign --verify` checks on `bin/wine` (Team `922Z3D8FB9` + Apple FEX entitlements), `bin/wineserver`, and `lib/wine/aarch64-unix/lsteamclient.so`.
  2. **Auto-detected signed local Protium runtime** at `/Applications/Protium.app/Contents/SharedSupport/runtime`, individually verifying `codesign --verify` on the `wine` loader binary (confirming Team ID `922Z3D8FB9` and `com.apple.developer.cross-architecture-support` + `com.apple.security.custom-x18-abi-toggle`), `wineserver`, and `lsteamclient.so`.
  3. If neither is present, Lar Games installs Protium directly in-app from Runtimes & Updates or automatically via the **Preparing to Play** sheet when launching a Windows game.
- **Wine Prefix Isolation Hygiene:** Each Windows game gets its own prefix at `~/Library/Application Support/Lar Games/Prefixes/<gameId>/`. On prefix bootstrap, Lar Games scans **all** symlinks under `drive_c/users/<user>/` and replaces any symlink pointing outside the prefix with an isolated real directory inside the prefix so Windows games cannot pollute the user's macOS home directory and Ludusavi prefix save paths remain cleanly isolated.

---

### 3. Runner Protocol, Runtime Trust Boundary & Allowlisted Profiles

#### `GameRunner` Protocol
```swift
public protocol GameRunner: Sendable {
    var id: RunnerID { get }
    var displayName: String { get }
    var supportedSystems: Set<PlatformSystem> { get }
    func runtimeStatus() async -> RuntimeStatus
    func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport
    func install(
        request: InstallRequest,
        progress: @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome
    func prepareLaunch(
        game: Game,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan
    func savePathSpecs(
        for game: Game,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec]
}
```

#### Runners & Apple Silicon Native Emulator Suggestions
1. **`native-macos`**: Native macOS Steam `.app` builds and standalone macOS apps.
2. **`windows-proton`**: Windows Steam/PC games via intact signed ARM64 Proton/FEX + Metal runtime (macOS 27+ verified at runtime).
3. **Suggested Apple Silicon Native Emulators (`EmulatorSuggestionCatalog`)**: Strictly opt-in third-party `arm64` / Universal macOS emulators (zero Rosetta 2 / x86-only builds, never bundled or auto-installed in the background). Each of the 35 emulated consoles lists all compatible native Apple Silicon choices with one marked **Recommended**:
   - **Specialized runners**: `retroarch` (universal Metal + arm64 libretro cores across NES, SNES, N64, GB/GBC/GBA, Virtual Boy, DS, 3DS, GameCube/Wii, PS1, PSP, Sega Master System/Genesis/CD/32X/Saturn/Dreamcast/Game Gear, PC Engine, Atari 2600/7800/Lynx, Neo Geo, Neo Geo Pocket, WonderSwan, Arcade), `ppsspp` (PSP), `dolphin` (GameCube & Wii), `switch-metal` (`MacGlantine` for Switch 1 & 2 via `glantine-cli`).
   - **Standalone Apple Silicon runners (`StandaloneEmulatorRunner`)**: `ryubing` (Switch 1), `lichii` & `eglantine` (Switch 1 & 2), `cemu` (Wii U), `azahar` & `panda3ds` (3DS), `melonds` (DS), `duckstation` (PS1), `armsx2` & `play-ps2` (PS2), `rpcs3` (PS3), `vita3k` (PS Vita), `xemu` (Xbox), `flycast` (Dreamcast), `mgba` (GBA/GBC/GB), `sameboy` (GB/GBC), `ares` (Multi-System Metal), and `mesen` (Multi-System arm64).
   - Runner resolution precedence: per-game `GameOverride.runnerID` > build variant (macOS/Windows) > compatibility profile > per-system user preference (`preferredEmulatorBySystem`) > already-installed suggested emulator > `EmulatorSuggestionCatalog.recommendedRunnerID(for:)`.

#### Runtime Trust Chain, In-App Managed Installer, Streaming Progress, Uninstall & Rollback
- **Live Version & Update Checker (`RuntimeUpdateService`):** On user request (or initial Runtimes view load — zero idle polling), queries official upstream HTTPS release endpoints for Lar Games, PC tooling (`DepotDownloader`, `Protium`), and **currently installed** emulators (avoiding GitHub API rate-limit exhaustion across dozens of uninstalled optional emulator suggestions). Uninstalled emulator suggestions are checked on demand when the user selects one to install, strictly rejecting x86_64/Intel-only assets so Rosetta binaries are never downloaded.
- **Opt-In In-App Managed Installer, Emulator Choice & Authenticity Anchors:** Emulators are never installed automatically in the background. When launching a game whose chosen emulator or RetroArch core is missing, Lar Games presents the **Choose an Emulator / Preparing to Play** sheet (`GameLaunchPreparationView`, controller-accessible in Couch Mode with D-pad Up/Down selection) showing every compatible Apple Silicon native emulator for that console with one **Recommended** option. Once the user picks an emulator and clicks **Install and Play**, Lar Games downloads, verifies, and installs it directly in-app using a high-speed `URLSessionDownloadDelegate` streamer emitting real-time stage, percentage, byte, speed, and ETA progress with end-to-end `Task` + subprocess (`hdiutil`/`ditto`) cancellation, strictly constrained to an exact allowlist of official HTTPS hosts (`github.com`, `api.github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`, `buildbot.libretro.com`, `dl.dolphin-emu.org`). If an upstream emulator does not publish a verifiable SHA-256 digest on GitHub (or hosts releases externally, such as `Ryubing`), Lar Games falls back cleanly to an **Official Releases…** link and detects the `.app` automatically once placed in `/Applications` or `~/Applications`. Every managed install requires an independent authenticity anchor inside `RuntimeManager.installVerifiedArchive` / `RuntimeManager.installVerifiedDMG` (refusing unverified installs):
  - **Windows Runtime (Protium)**: Pre-mount GitHub Release SHA-256 `digest` (when published) PLUS Apple Developer ID Team ID `922Z3D8FB9` and Apple FEX entitlements (`com.apple.developer.cross-architecture-support`, `com.apple.security.custom-x18-abi-toggle`) verified via `codesign` on `Protium.app`, `bin/wine`, `bin/wineserver`, and `lib/wine/aarch64-unix/lsteamclient.so` inside the intact `Protium.app` bundle.
  - **RetroArch**: Apple Developer ID Team ID `UK699V5ZS8` verified via `codesign` after symlink-safe DMG staging.
  - **Dolphin**: Apple Developer ID Team ID `97835T4369` verified via `codesign` after symlink-safe DMG staging.
  - **PPSSPP**: Official GitHub Release asset SHA-256 `digest` (falls back to the newest verifiable release or reports an in-app verification error if no digest is published).
  - **MacGlantine (Switch)**: Official GitHub Release asset SHA-256 `digest` (falls back to the newest verifiable release or reports an in-app verification error if no digest is published).
  - **DepotDownloader**: Official GitHub Release asset SHA-256 `digest` or pinned SHA-256 digest in `RuntimeUpdateService` (falls back to the newest verifiable release or reports an in-app verification error if no digest is published).
  - **RetroArch Nightly Cores (`buildbot.libretro.com`)**: Upstream nightly cores publish neither SHA-256 manifests nor Developer ID signatures; Lar Games confines them via exact HTTPS host allowlisting, 64 MB size cap, anchored destination confinement (`anchoredRetroArchCoresDirectory`), pre-extraction `RuntimeManager.extractArchiveSafely` validation, and preserves any concurrently installed user core.
- **Unified App Storage Location (`LarGamesPaths.storageRoot`) & Modular Post-Install Configuration (`Runtimes/Configurators/`):** Users choose a single **App Storage Location** in **Settings → Storage** (or during Setup Assistant): **This Mac** (`~/Library/Application Support/Lar Games`) or a dedicated folder / external SSD (e.g. `/Volumes/<Drive>/LarGames`). Everything Lar Games downloads or manages lives inside that storage root (`Runtimes/`, `Cores/`, `EmulatorData/<id>/`, `SaveVault/`, `Prefixes/`, `Library/`, `ArtworkCache/`), leaving only minimal machine-local files on the internal Mac drive (`library.sqlite`, `RestoreRecovery/`, `RunTmp/`, `SteamSession/`, `Auth/`, `compatibility-overrides.json`). Immediately after installing, updating, or reinstalling a managed runtime — and whenever relevant app settings (`Storage Location`, `Display Mode`, `Arrange Game Windows`) change — `RuntimeConfigurationService` runs that runtime's decoupled `RuntimeConfigurator` (`RetroArchConfigurator`, `DolphinConfigurator`, `PPSSPPConfigurator`, `WindowsProtonConfigurator`, `DepotDownloaderConfigurator`, `RyubingConfigurator`, `Vita3KConfigurator`, `XemuConfigurator`, `AresConfigurator`, `MGBAConfigurator`, or honest `AppManagedEmulatorConfigurator`), safely merging Lar-managed keys (Metal graphics, isolated data/save dirs, anti-popup flags, display defaults) while preserving unrelated user keys, refusing to overwrite unreadable/non-UTF-8 config files, and enforcing strict symlink path confinement inside `<StorageRoot>` across both roots and nested save subdirectories. Emulators with verified macOS CLI/env isolation (`RetroArch`, `Dolphin -u`, `PPSSPP 2.0+ --memstick`, `Ryubing --root-data-dir`, `Vita3K -c`, `xemu -config_path`, `ares --settings-file`, `mGBA XDG_CONFIG_HOME`) isolate configs and saves inside `<StorageRoot>/EmulatorData/<id>/` once configured (never hijacking unmanaged `/Applications` installs or pre-upgrade legacy saves without explicit user opt-in; updates/reinstalls of unconfigured legacy installs with existing macOS saves preserve those saves); emulators whose upstream macOS builds do not honor data-dir overrides (`RPCS3`, `Flycast`, `Cemu`, `Azahar`, `Panda3DS`, `melonDS`, `DuckStation`, `ARMSX2`, `Play!`, `SameBoy`, `Mesen`, `MacGlantine`, `Lichii`, `Eglantine`) are honestly labeled `Emulator-Managed Data` in the expandable Configuration Details panel next to each runtime in **Runtimes & Updates** (with standard macOS save folders tracked in Save Vault where known, and custom save paths supported for native Switch emulators). Changing Storage Location validates the target folder, copies Save Vault (when following App Storage; explicit custom vaults stay put) and custom artwork overrides (while leaving previous runtimes, emulator data, prefixes, and games untouched in the previous folder), switches Artwork Cache (with storage-anchor symlink confinement) and runners live, and re-applies configurations for configured runtimes present in the target root; if a previous external drive is permanently disconnected, Settings → Storage offers a confirmed switch-without-copying escape hatch. Before launching a managed RetroArch or Dolphin bundle, `RuntimeManager.verifyManagedEmulatorIntegrity` re-verifies Developer ID Team signatures (`UK699V5ZS8` / `97835T4369`). When a configured custom storage location is unavailable, managed launches, installs, and isolated emulator save-root resolution fail closed with clear reconnect guidance instead of falling back to personal macOS emulator folders (`.appManaged` emulators still resolve their standard macOS save folders when offline). Uninstalling a Lar-managed runtime preflights both `Runtimes/<id>/` and `EmulatorData/<id>/` against protected Save Vault overlap before deleting anything, so switching or removing runtimes leaves zero trash behind while keeping protected vaults safe.
- **Silent Background Installs & Anti-Popup Launches:** DMG staging uses `hdiutil attach -nobrowse -readonly -noverify -noautoopen` (preserving stderr diagnostics while keeping DiskImageMounter/Finder completely silent, followed by independent Developer ID Team signature verification). RetroArch suppresses online updater/autoconfig prompts in its isolated session config, and Dolphin passes `Analytics.Enabled=False`, `Analytics.PermissionAsked=True`, and `AutoUpdate.UpdateTrack=` to suppress first-run dialogs.
- **Safe Staging, Atomic Swap, Rollback & Pin-Safe Uninstall/Reinstall:** Downloads extract into `Runtimes/.staging/<uuid>` via `extractArchiveSafely` (pre-validating every archive entry against `..`, absolute paths, hardlinks, and symlink escapes), verify required SHA-256 digests and/or `codesign` Team IDs, and atomically swap `Runtimes/<id>/current` (using `renamex_np(..., RENAME_SWAP)` on APFS/HFS+ with full 3-step rollback across both directory swaps and symlink updates) while keeping `previous` for one-click rollback. `RuntimeManager.uninstallManagedRuntime(runtimeID:)` removes only Lar-managed `Runtimes/<id>/` (never `/Applications`), refusing with `.runtimeInUse` if any active session pins a path under that runtime, enabling clean A–Z uninstall and reinstall testing.
- **Active Session Pinning (Managed Runtimes):** A running game pins the exact resolved **managed** runtime version directory at launch; managed runtime updates and uninstalls never mutate or delete an in-use version. (External user-installed apps like Protium manage their own upgrades outside Lar Games.)

#### Strict Exact-Key Environment Allowlist
- Deterministic precedence: `Runner Defaults < Bundled CompatibilityProfiles.json < User compatibility-overrides.json < Per-Game Override`.
- **No broad wildcards** (`WINE*`, `SDL_*`, etc. are forbidden because keys like `WINELOADER`, `WINESERVER`, `WINEDLLPATH`, `WINEPREFIX`, and `SDL_DYNAMIC_API` can execute arbitrary host binaries/dylibs or break prefix isolation).
- Only an **explicit exact-key allowlist** is accepted from profiles and user overrides, with value validation rejecting arbitrary file paths:
  - Graphics / Metal tuning: `MTLD3D_CONFIG`, `MTL_HUD_ENABLED`, `DXMT_CONFIG`, `DXMT_LOG_LEVEL`, `DXMT_METALFX_SPATIAL_SWAPCHAIN`, `VKD3D_FEATURE_LEVEL`, `VKD3D_SHADER_MODEL`, `MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS`, `MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS`, `MVK_CONFIG_FULL_IMAGE_VIEW_SWIZZLE`.
  - Wine / Proton tuning: `WINEDEBUG`, `WINEESYNC`, `WINEMSYNC`, `PROTON_NO_ESYNC`, `PROTON_NO_FSYNC`, `WINEDLLOVERRIDES` (validated semicolon-separated `dll[,dll2]=[b|n|d][,b|n|d]*` or empty disable `dll=` syntax only — rejecting `/`, `\`, `..`, whitespace, and control chars).
  - Controller / SDL runtime env vars: `SDL_GAMECONTROLLERCONFIG`, `SDL_JOYSTICK_HIDAPI`, `SDL_JOYSTICK_HIDAPI_PS5`, `SDL_JOYSTICK_HIDAPI_SWITCH`.
- **Runner-owned variables are always applied LAST** (`WINEPREFIX`, `WINELOADER`, `WINESERVER`, `VK_ICD_FILENAMES`, `SteamAppId`, `SteamGameId`, `STEAM_COMPAT_CLIENT_INSTALL_PATH`) so neither profiles nor user overrides can ever override runner isolation or runtime selection.

---

### 4. Display Policy Engine & Runner × Mode Capability Matrix

Global display modes:
1. **Desktop Window (`desktopWindow`)**: Standard resizable macOS window.
2. **Fullscreen + Menu Bar (`fullscreenWithMenuBar`)**: Fills the display frame below the macOS menu bar with no title bar (`screen.frame` minus top menu bar height, distinct from `visibleFrame` which also excludes the Dock).
3. **Couch Fullscreen (`couchFullscreen`)**: macOS fullscreen with the menu bar hidden. macOS keeps it below the camera housing.
4. **Entire Screen (`entireScreen`)**: the full panel, including beside the camera housing. Only a game that draws its own borderless window can do this.

Honest capability matrix (every `Fullscreen + Menu Bar` entry remains `Approximate` until live verification in PR 4 confirms the macOS menu bar stays visible and interactive):

| Runner | Desktop Window | Fullscreen + Menu Bar | Couch Fullscreen | Entire Screen |
| --- | --- | --- | --- | --- |
| **RetroArch** | Supported (`video_fullscreen="false"`, `video_window_show_decorations="true"`) | Supported (live-verified borderless below menu bar via `video_fullscreen="false"`, `video_window_show_decorations="false"`, `video_window_custom_size_enable="true"`, and explicit `video_windowed_position_*`) | Supported (`video_fullscreen="true"`, `video_windowed_fullscreen="true"`) | Approximate (falls back to fullscreen below the camera) |
| **Dolphin** | Supported (`Fullscreen=False`, `RenderToMain=False`, `RenderWindowAutoSize=False`, `1280×720`) | Approximate (sized windowed frame below menu bar via `RenderToMain=False`, `RenderWindowAutoSize=False`, and `RenderWindowXPos`/`YPos`/`Width`/`Height`) | Supported (`Fullscreen=True`, `RenderToMain=False`) | Approximate (falls back to fullscreen below the camera) |
| **PPSSPP** | Supported (`--windowed` + `--appendconfig=<path>` `1280×720`) | Approximate (live-verified sized desktop window below menu bar via `--windowed` + `--appendconfig=<path>` `WindowX`/`Y`/`Width`/`Height`; note PPSSPP 2.x may persist window bounds in its `ppsspp.ini`) | Supported (`--fullscreen` + `--appendconfig=<path>`) | Supported (live-verified `--fullscreen` with `SDL_VIDEO_MAC_FULLSCREEN_SPACES=0`) |
| **Windows Proton/FEX** | Approximate (games control their own windowing inside the ARM64 Wine runtime) | Approximate (games manage their own borderless/windowed presentation inside the ARM64 Wine runtime; configure in-game) | Approximate (games manage their own fullscreen presentation inside the ARM64 Wine runtime; configure in-game) | Approximate (live-verified for borderless windows; others fall back to fullscreen below the camera) |
| **Native macOS** | Approximate (native macOS apps control their own windowing) | Approximate (native macOS apps control their own windowing; configure in-game) | Approximate (native macOS apps control their own fullscreen mode; toggle in-game) | Approximate (SDL games started directly receive `SDL_VIDEO_MAC_FULLSCREEN_SPACES=0`; others fall back) |
| **Switch (MacGlantine / detected)** | Approximate (launches without `--fullscreen`) | Approximate (launches windowed so the menu bar stays reachable) | Supported (`--fullscreen`) | Approximate (falls back to fullscreen below the camera) |
| **Standalone emulators** | Approximate (launches with the emulator's windowed flag, if it has one) | Approximate (launches windowed so the menu bar stays reachable) | Supported with a fullscreen flag in `EmulatorSuggestionCatalog`, otherwise Approximate | Approximate (falls back to fullscreen below the camera) |

This table describes launch settings alone. With window control on, RetroArch, Dolphin, Switch, and standalone emulators start in a window for Couch Fullscreen and Entire Screen, and Lar Games takes them fullscreen as described below.

`LaunchPlan` returns `requestedDisplayPolicy`, `effectiveDisplayPolicy`, `displayPolicySupport`, and a concise `displayPolicyNote`. Settings displays **interactive visual previews** of all four modes on a Mac display, and the Game Detail view transparently surfaces any runner approximation/fallback before launch.

#### Window Control & the Launch Screen

`LarGames/Presentation/` owns the on-screen side of a session; its decisions live in `LarGamesCore/Presentation/` as pure, tested code. Only public APIs are used.

- **`GameWindowPlanner`** maps (mode, window, display) to one action. All fullscreen modes use macOS's own fullscreen, the only public way to remove another app's title bar: AppKit will not let a titled window sit under the menu bar. Windows without fullscreen are resized, or centered when their size is fixed. Desktop Window leaves a game alone unless its window hangs off the display. A window is never resized *before* fullscreen, because Wine keeps the earlier client size and leaves a black band.
- **`FullscreenMenuBarPreference`** sets `AppleMenuBarVisibleInFullscreen` in the game's own preference domain (`org.winehq.wine` for Windows games, and the executable's name for apps without a bundle identifier, such as Hades), the per-app form of the System Settings menu bar option. It writes only when the value would differ, journals the earlier value first, restores it when the session ends, and undoes crashes at the next start. It is used only with window control: an emulator that enters fullscreen by itself before it is active can leave its menu and title bars stuck open.
- **`GameProcessIdentity`** recognises a session's processes by PID, bundle ID, the inherited `LAR_SESSION_ID`, or the Steam install folder.
- **`GameStage`** shows the launch screen in the main window (`MainWindowView` overlays `GameLaunchScreen`). That window floats while it hides at least 85% of the game's, so a small window is arranged out of sight; a larger one takes over at once. A fullscreen library is on a Space of its own, so there the same view covers the display in a borderless window, which also serves as the black backdrop. Windows under 320×200 points never count as the game; one that is alone for 2.5 seconds is treated as a message box and brought to the front. A first window under 640×480 may be a placeholder and gets 1.5 seconds to grow.
- **Returning to a fullscreen library** waits under black until the game's Space has closed. macOS can otherwise leave the library's window on the desktop while still calling it fullscreen; that state is detected and repaired by leaving and entering fullscreen again.
- **`GamePresentationController`** samples the window list every 200 ms only in bounded bursts: while a game starts (up to 3 minutes), for 6 seconds after its window is arranged, and for 5 seconds after an Accessibility or `NSWorkspace` event reports a change. Nothing runs during play or while idle.
- **`WinePrefixPreparer`** (`Runners/`) finishes a game's Windows setup before the game starts. Wine marks a new prefix as done before it copies the 32-bit system files, so closing a game in those first seconds used to leave it unable to start again. Half-finished setups are detected and repaired in place; saves are kept.
- **RetroArch per-core settings:** core overrides (`.cfg`), options (`.opt`), and shader presets are copied into the session config, without the keys Lar Games manages or any save locations.
- **Limits:** `explorer /desktop=` is ignored by the current Windows runtime's Mac driver, so games cannot be contained in a fixed virtual desktop. Render resolution stays under each game's control.

---

### 5. Zero-Polling Process & Playtime Telemetry (`Telemetry/`)

Every `LaunchPlan` declares an explicit `CompletionStrategy`:
- **`.childProcess(pid)`** (RetroArch, PPSSPP, Dolphin, Switch): kernel event-driven `DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit)`.
- **`.appBundle(bundleIdentifier, appURL)`** (Native macOS `.app` & `steam://` launches): tracks via `NSWorkspace.didLaunchApplicationNotification` + `NSWorkspace.didTerminateApplicationNotification` (handling already-running apps cleanly without double-counting). Keeps listening for late `steam://` launches (e.g. cold Steam start or pre-launch update exceeding 45s) while giving the user a "Cancel Launch" action in the UI to dismiss the launching state (while retaining separate save-protection locks until the handoff is definitively resolved).
- **`.winePrefix(wineserverPath, prefixPath)`** (Windows Proton/FEX): monitors the spawned `wine` child PID via `DispatchSource` AND confirms the prefix's `wineserver` is active before invoking `wineserver -w` — preventing the race where `wineserver -w` returns immediately before the server starts, while accurately waiting until all Windows game child processes exit even after a launcher/bootstrapper closes.

Additional invariants:
- **Zero idle polling:** No timers or background threads exist while no game is running.
- **Sleep exclusion:** `NSWorkspace.willSleepNotification` / `didWakeNotification` pause active session timers during Mac sleep so sleep time is never counted as playtime.
- **Pre-Dispatch Launch Intent & Restart Reattachment:**
  - **Before** dispatching any process or `steam://` URL, Lar Games persists a `play_sessions` row in `status = launching` containing `launch_strategy`, `tracked_bundle_id`, `tracked_executable_path`, `tracked_wine_prefix`, `pinned_runtime_path`, and `protected_save_roots_json`. Direct child launches pass a unique `LAR_SESSION_ID=<sessionId>` environment marker (best-effort where macOS allows env inspection) plus session-specific launch identity (e.g., `RunTmp/<sessionId>/retroarch.cfg`, exact ROM path in argv, or per-game `WINEPREFIX`) paired with `process_start_time >= session.started_at` so startup never mis-matches a pre-existing or separate process running the same emulator binary. Once the process starts, Lar Games updates the row to `running` with `tracked_pid` and `tracked_pid_start_time` (`proc_pidinfo` `PROC_PIDTBSDINFO` to defeat PID reuse).
  - On app startup (including after a crash or Sparkle relaunch), Lar Games reconciles EVERY unfinished `launching` or `running` row **before** admitting new launches, running `RestoreRecovery`, or sweeping `RunTmp/`:
    - For `childProcess` / `winePrefix` rows: reattach if `tracked_pid` + `tracked_pid_start_time` is alive, OR a process started at/after `session.started_at` matches the session-specific identity (`LAR_SESSION_ID`, unique `RunTmp/<sessionId>` argv, or live `wineserver` in `tracked_wine_prefix`). If the match is ambiguous (e.g. `LAR_SESSION_ID` unreadable and process start time cannot confirm provenance), retain save-protection locks until resolved rather than blindly releasing them.
    - For `appBundle` / `steamHandoff` rows ONLY: reattach if `tracked_bundle_id` is running in `NSRunningApplication`. (Never apply `tracked_bundle_id` matching to `childProcess` emulator sessions.)
    - For `steamHandoff` rows where the target app is not yet running after a restart or after **Cancel Launch** (which dismisses only the UI launching indicator, separate from save-protection locks): keep save-protection locks through any ambiguous interval (including cold Steam startup when Steam is not yet running right after dispatch) until there is affirmative evidence the handoff ended (the app launches and exits cleanly, or the user explicitly confirms Steam aborted/cancelled the launch).
    - Only confirmed-dead direct child launches (or definitively resolved handoffs) are finalized as `interrupted` and have their locks/ephemeral session directories released.
- **Duplicate launch guard:** Active session locks prevent launching two simultaneous instances or running a Save Vault restore while the game (or another game sharing a save container) is running. Each tracked session records the exact canonical container lock keys acquired at launch so exiting releases those exact keys even if a symlinked save root goes offline or is retargeted mid-session.

---

### 6. Unified Achievements & Isolated Credential Handoff (`Achievements/`)

- **Zero-Prompt Credential Storage (Data Protection Keychain + Encrypted Local Fallback):** Official signed releases embed a Developer ID provisioning profile (`MACOS_PROVISIONING_PROFILE`, carrying `com.apple.application-identifier`, `com.apple.developer.team-identifier`, and `keychain-access-groups`), enabling macOS's modern **Data Protection Keychain** (`KeychainStore` with `kSecUseDataProtectionKeychain: true`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, verified via `SecTaskCopyValueForEntitlement`) — hardware-backed Keychain storage with **zero** `SecurityAgent` password prompts across launches and Sparkle updates. Unsigned local builds without the provisioning profile automatically use `LocalEncryptedSecretStore` (`~/Library/Application Support/Lar Games/Auth/vault.enc`, `0600` inside `0700`, AES-256-GCM via `CryptoKit` + `HKDF<SHA256>` mixed with `IOPlatformUUID`) instead of touching legacy Login Keychain. Both tiers consolidate secrets into a single cached vault serialized for Steam credentials via `SteamCredentialCoordinator`, and throw on corrupted/unreadable data rather than overwriting stored credentials. Stores Steam QR tokens (`access_token`, `refresh_token`, `account_name`, `steamID64`) / optional Steam Web API key, RetroAchievements username + `cheevos_token` (and optional Web API key), and ScreenScraper username + password (with developer credentials injected at release build time, never committed in the public repo or exposed in user UI). Steam QR achievement sync uses Valve's `IPlayerService/GetGameAchievements/v1/` + `IPlayerService/GetUserAchievements/v1/` (`internal_key` join with exact `unlock_time`, falling back to `GetTopAchievementsForGames/v1/`, and using `ISteamUserStats/GetPlayerAchievements/v1/` only when a Web API key is configured). When signing in to RetroAchievements, the user's raw password is exchanged once with RetroAchievements' `r=login2` login endpoint for `cheevos_token` and immediately discarded — never persisted in SQLite, logs, or disk configs. Syncing RetroAchievements works with `cheevos_token` alone (`dorequest.php?r=gameid`, `r=patch`, `r=unlocks`) as well as with an optional Web API key.
- **RetroArch Isolated Per-Session `--config` Directory (Zero Durable Config Leaks):**
  - Because RetroArch's **Save Current Configuration**, **Save New Configuration** (which writes to `rgui_config_directory`), and newer `retroarch-keychain.cfg` sidecar files serialize `cheevos_token` beside or into active config paths even when `config_save_on_exit = "false"`, AND because RetroArch's config parser keeps the **first** occurrence of any duplicate key, `RetroArchRunner` isolates every session in its own `0700` directory `~/Library/Application Support/Lar Games/RunTmp/<sessionId>/` (with pre-created `saved_configs/` seeded read-only with non-secret `.opt` core options AND a session copy of RetroArch's global `retroarch-core-options.cfg` referenced via `core_options_path`; in-session core option edits remain ephemeral unless changed in RetroArch directly).
  - Before launch, `RetroArchRunner` copies the user's base `retroarch.cfg` while **stripping ALL Lar-managed keys** (`cheevos_*`, `config_save_on_exit`, `rgui_config_directory`, `core_options_path`, and all display-policy keys) as well as `#include` directives, and writes Lar's managed keys **at the top** of `RunTmp/<sessionId>/retroarch.cfg` (`0600`):
    - `config_save_on_exit = "false"`
    - `rgui_config_directory = "<RunTmp>/<sessionId>/saved_configs"` (so **Save New Configuration** lands strictly inside the ephemeral session directory)
    - `core_options_path = "<RunTmp>/<sessionId>/retroarch-core-options.cfg"` (seeded from user's global core options file if present)
    - Display policy keys
    - `cheevos_enable = "true"`
    - `cheevos_username = "<username>"`
    - `cheevos_token = "<token>"` (the only secret handed off; never `cheevos_password`)
    - `cheevos_hardcore_mode_enable = "<true|false>"`
  - RetroArch is launched with `--config <RunTmp>/<sessionId>/retroarch.cfg` (stripping any user/profile `-c`, grouped `-…c`, `--config`, `--appendconfig`, or unambiguous `getopt_long` prefixes). On process exit (and on startup for confirmed-dead sessions), the entire `RunTmp/<sessionId>/` directory (including any saved configs or sidecar keychain files) is recursively deleted — leaving the user's real `retroarch.cfg` and `rgui_config_directory` untouched and free of `cheevos_token`.
- **ROM Identification:** Native Swift RetroAchievements hashing covers cartridge systems (GB, GBC, GBA, NES with 16-byte iNES/FDS header skip keeping trainer per `rcheevos v12.3.0`, SNES with 8 KiB SMC header handling, Genesis/MD, SMS whole-file, Game Gear, PCE, N64 byte/word-swap up to 64 MiB) plus PSP ISO/SFO (`PARAM.SFO` `DISC_ID` + `EBOOT.BIN`), rejecting compressed `.zip`/archive files rather than mis-hashing them.
- **Unified Feed:** Merges Steam and RetroAchievements unlocks chronologically per active account (failing closed to empty when disconnected), preserving both `unlocked_at` and `hardcore_unlocked_at` timestamps and computing exact SQL KPI aggregates.

---

### 7. Safe, Journaled Unified Save Vault (`SaveVault/`)

- **Save Path Resolution:** Combines bundled/updatable Ludusavi filesystem manifest entries (expanding `<winDocuments>`, `<winAppData>`, `<winLocalAppData>`, `<home>` inside the isolated Wine prefix for Windows builds, `<game>`, `<xdgConfig>`), runner-declared emulator paths (`PSP/SAVEDATA` narrowed by `PARAM.SFO` `DISC_ID` when readable, RetroArch saves/states with `fnmatch`-escaped GoodTools stems, Dolphin GC/Wii, Switch NAND), and per-game custom save paths.
  - *Ludusavi Registry Entries:* Windows Registry (`registry:`) entries are explicitly flagged as unsupported in v1 and surfaced in the game's Save Vault inspector rather than silently ignored.
  - *Steam Cloud:* When a Steam game uses Steam Cloud, Save Vault still keeps local timestamped safety snapshots and notes that Steam Cloud may prompt on conflict.
- **Logical Root IDs, Per-Root Availability & Shared Storage Locks:**
  - Every `SavePathSpec` carries a stable, order-independent `rootID` (`ludusavi-<variant>-<sha256_12>`, `custom-<sha256_12(tildeNormalizedSymlinkResolvedPath)>`, or runner-fixed ID) scoped to its `ResolvedSavePlan.gameID`, plus `expectedResolvedPath` (binding the symlink-resolved target for ALL root types: Ludusavi, Wine, Emulator, and Custom) and deduplicated `availabilityCheckPaths` (retaining symlink-alias mount/dangling checks even when a direct path and alias are both configured online). Reordering custom paths, switching Windows ↔ macOS builds, retargeting any symlink after resolution, deleting a leaf save folder, or cross-game mismatches can never cross-bind folders.
  - Manifests record per-root `status` (`captured` | `unavailable` | `empty`), triggers (`postExit` | `manual` | `preRestore` | `undo` audit record), and key every file by `(rootID, relativePath)`.
  - Before snapshotting, verify each target volume and every deduplicated alias path is mounted (resolving symlinks once in pre-flight so dangling symlinks to offline drives record `status: "unavailable"` and NEVER record an empty/deleted snapshot).
  - For `.sharedDirectory` roots, specs narrow to ROM-stem/title-ID globs wherever possible (using `FNM_CASEFOLD` on case-insensitive APFS); un-scoped `.sharedDirectory` roots are **never auto-pruned** during restore and display an explicit warning.
  - **Cross-game container locks:** Launches, restores, and crash recovery lock both the game ID AND the canonical path of every `.sharedDirectory` container involved.
- **Write Settling, Content-Addressed Deduplication & Safe Relocation:**
  - After session exit, wait for a short settle window (500ms + file mtime/size stability check) before snapshotting.
  - Blobs live at `<vaultRoot>/blobs/<ab>/<sha256>`.
  - Snapshot `content_hash` is the SHA-256 of sorted `(rootID, status)` headers + `(rootID, relativePath, blobSHA256)` entries so `empty` and `unavailable` roots never collide. Unchanged exits write zero duplicate snapshots.
  - `<vaultRoot>` defaults to `~/Library/Application Support/Lar Games/SaveVault` and can optionally be migrated to iCloud Drive or a custom sync folder (immutable blobs & manifests only; never SQLite). Migration requires the source vault to be mounted and readable, rejects evicted `.icloud` stubs, symlinks anywhere in source or destination vault trees, and I/O errors, and verifies every blob referenced by restorable SQLite snapshots in the destination before switching.
- **Journaled Multi-Root Restore with Promoted `preRestore` Undo & Phase-Safe Volume-Verified Recovery:**
  1. Acquire locks on the game ID AND all canonical shared-container paths (reject if any matching game is running, reattached after restart, in a pending launch handoff, or blocked by a global corrupt-recovery barrier).
  2. Verify `approvedSavePlan.gameID == snapshot.gameID`, reject non-restorable `.undo` audit rows and already-consumed `.preRestore` rows, and bind every manifest `rootID` strictly to an approved local `SavePathSpec` (validating every target file against the approved root's `globPatterns` before mutating). Skip any root with snapshot `status == "unavailable"`. In pre-flight, resolve symlinks **once** per root, verify all target volumes and deduplicated alias paths are mounted, confirm `expectedResolvedPath` (and `customRootID` for custom roots) still matches, and use that symlink-free resolved path for every subsequent operation so mid-operation symlink retargeting cannot redirect directory opens. Verify a non-nil `volumeUUID` (`URLResourceValues.volumeUUIDStringKey`; refuse restore on unidentifiable volumes — never treat `nil == nil`). Open (and atomically create if missing via `mkdirat` + `F_FULLFSYNC`) a held root directory descriptor by walking every path component from `/` with `openat(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW)` (falling back to `O_SEARCH | O_DIRECTORY | O_NOFOLLOW` on execute-only intermediate parents, preventing both parent and leaf symlink swaps), and perform live enumeration, write-settle checks, byte reads (`O_NONBLOCK` + `fstat` `S_IFREG` verification), writes, unlinks, and temp sweeps strictly via descriptor-bound POSIX `fdopendir`/`openat`/`mkdirat`/`renameat`/`unlinkat`/`fstatat`/`F_FULLFSYNC` across snapshot creation, restore, undo, and crash recovery (with iCloud materialization metadata queried via sibling `.icloud` `fstatat` plus `URLResourceValues` on the opened descriptor's `F_GETPATH`)!
  3. Validate every manifest entry's canonical path stays strictly inside its resolved approved root (reject `..`, absolute paths, and symlink escapes).
  4. Verify **every** referenced blob exists locally (rejecting evicted `.icloud` placeholders before glob filtering) and passes SHA-256 verification before creating missing directories or modifying any live file.
  5. Compute exact write-sets using filesystem `(st_dev, st_ino)` identity (handling case-insensitive APFS aliases cleanly) and create a durable `preRestore` safety snapshot stored in **strictly local** recovery storage (`~/Library/Application Support/Lar Games/RestoreRecovery/<restoreId>/`, `0700`) so iCloud can never evict rollback blobs during restore, flushing all `preRestore` blobs and their directory with `fcntl(F_FULLFSYNC)` (falling back to `fsync` if a volume returns `ENOTSUP`/`EINVAL`) before advancing.
  6. Write `restore-journal.json` (flushed with `F_FULLFSYNC`, fallback `fsync`, alongside its parent directory, preserving sub-second ISO-8601 timestamps) in `RestoreRecovery/<restoreId>/` recording `restoreId`, `gameId`, `preRestoreSnapshotId`, per-root `(rootID, canonicalPath, volumeUUID, rootInode, isolation)`, the **exact planned write-set** (`createdPaths` with their planned target SHA-256 hashes, `overwrittenPaths`, and `prunedPaths`), and phase (`preparing` -> `applying` -> `promotingPreRestore` | `committingUndo` -> `committed` | `rolledBack`).
  7. Transition journal to `applying` (`F_FULLFSYNC`, fallback `fsync`) inside the guarded recovery scope, re-verifying `volumeUUID` + `(st_dev, st_ino)` against the held directory descriptor before applying descriptor-bound file writes across all roots and pruning post-snapshot extra files strictly inside `.gameScoped` matched `SavePathSpec` globs (never pruning un-scoped `.sharedDirectory` roots). If any I/O error or volume-identity mismatch occurs mid-way:
     - If every root's `volumeUUID` + `st_ino` still matches the journal, roll back **only the journaled write-set**: restore `overwrittenPaths`/`prunedPaths` from local `preRestore` blobs, and for each `createdPath` apply the same **hash/provenance conflict check** as Undo Restore — delete it ONLY if its current content hash matches the restore's planned target hash (or it is confirmed to be a partial temp file written by this restore), preserving any file whose provenance is ambiguous or written externally! Flush affected files/dirs with `F_FULLFSYNC` (fallback `fsync`), write terminal phase `rolledBack` (`F_FULLFSYNC`, fallback `fsync`), and clean up ONLY if BOTH rollback AND terminal journal write succeed; if rollback fails, preserve `RestoreRecovery/<restoreId>/`, keep phase `.applying`, and atomically upgrade the live lock to a persistent `pendingRecovery` lock in a single actor turn.
     - If a volume was unmounted/swapped or a directory was replaced (inode mismatch), leave the journal in `applying` and atomically upgrade locks to `pendingRecovery` so recovery is deferred until the original volume/directory returns.
  8. **Durable Flush Order & Commit Points (`applying` -> `promotingPreRestore` / `committingUndo`):** Once all live writes and prunes succeed: (a) flush with `fcntl(F_FULLFSYNC)` (fallback `fsync`) every restored live file AND **every directory whose entries changed** (including parent directories of `prunedPaths` and newly created ancestor directories), (b) write and flush the local `preRestore` undo manifest recording the exact inverse write-set (`overwrittenPaths`, `prunedPaths`, and `createdPaths` with their restored SHA-256 hashes), and (c) atomically replace + flush `restore-journal.json` (and its parent directory) to phase `promotingPreRestore`. **This is the durable commit point of the restore:** live files, directory deletions, and local undo state are durable on disk, game/container locks are released, and the local `preRestore` copy is immediately available for one-click **Undo Restore**.
     - **Undo Restore semantics:** Selects the newest unconsumed restore across BOTH local recovery and promoted vault snapshots (by sub-second timestamp), enforces approved `rootID` + `expectedResolvedPath` + `globPatterns` + `volumeUUID` (and when called with `approvedSavePlan == nil`, rejects any symlink in the recorded canonical path and enforces the recorded `rootInode` on existing directories via `O_NOFOLLOW`), operates strictly on the recorded **inverse write-set** (preserving any files modified since restore), skips consumption if 0 files were reverted/deleted, and writes `undo-record.json` + transitions the undo journal to `.committingUndo` **before** inserting the consuming `.undo` audit row into SQLite (so crashes after `.committingUndo` finish forward and never roll back live saves, and consumption checks scan both SQLite and pending `.committingUndo` journals).
  9. **Promote `preRestore` to the Save Vault:** Idempotently copy, flush (`F_FULLFSYNC`, fallback `fsync`), and SHA-256–verify the `preRestore` blobs & undo manifest into `<vaultRoot>` and insert a user-visible `preRestore` row in `save_snapshots`. Once vault promotion verifies, atomically replace + flush the journal to `committed` FIRST, then delete `RestoreRecovery/<restoreId>/`. If `<vaultRoot>` is offline/unavailable, leave the journal in `promotingPreRestore` (keeping the local undo copy usable) and retry promotion on startup, vault change, and event-driven `NSWorkspace.didMountNotification` volume remounts.
  10. **Phase-Safe Serialized Crash Recovery on Startup & Remount (after live-session reattach):**
     - Serialized via a single-flight coalesced loop so overlapping mount notifications can never race on recovery directories.
     - Missing journal file inside `RestoreRecovery/<restoreId>/` or phase `preparing`: no live files modified -> discard `RestoreRecovery/<restoreId>/`.
     - Corrupt/unreadable `restore-journal.json` (or unreadable `RestoreRecovery/`): **NEVER delete** the backup directory; hold a per-game recovery lock when sibling `pre-restore-manifest.json` is intact and lock acquisition succeeds, or engage a **global vault recovery barrier** pausing all launches and vault mutations (with Finder reveal & Re-Check UI controls) until resolved.
     - `applying`: reacquire game + shared-container locks and verify every recorded root's current non-nil `volumeUUID` + `st_ino` (device-number-independent across macOS volume remounts!) matches the journal. If a volume is unmounted/swapped or directory replaced, leave recovery pending and block launches/restores for that game/container until the original volume/directory returns; otherwise roll back the exact journaled write-set with `createdPaths` hash/provenance conflict checks, write `rolledBack` (flushed), clean up, and release the lock.
     - `promotingPreRestore` / `committingUndo`: **NEVER roll back** (the operation already committed!). Finish idempotently forward into SQLite/vault and clean up once durable.
     - `committed` / `rolledBack`: delete leftover `RestoreRecovery/<restoreId>/` directory.

---

### 8. Game & Console Artwork System (`Artwork/`, dedicated PR 3)
- **Multi-Slot Artwork:** Every game supports four independent artwork slots persisted in `game_artwork`: `cover` (grid poster/box), `hero` (detail & Couch Mode backdrop), `logo` (transparent title overlay), and `icon` (compact list rows / macOS app icon).
- **Grid Aspect Ratio Setting:** Users choose between **Adaptive Shelf** (default — equal-row-height shelf preserving each cover's natural box proportions) and **Uniform 2:3 Posters** (consistent 2:3 poster frames with fitted blurred backdrops for mismatched art).
- **Configurable Provider Pipeline (Settings → Artwork):** Users enable/disable providers, reorder fallback priority, and configure optional credentials stored strictly in macOS Keychain (`works.lar.games`, never SQLite/plaintext):
  - *Zero-login defaults (enabled out of the box):* Local sources (Steam `appcache/librarycache` + custom `userdata/*/config/grid`, ROM sidecars, RetroArch/ES-DE media folders, embedded ROM art such as PSP `ICON0.PNG`/`PIC1.PNG` and GC/Wii banners, macOS `.icns`), Valve Steam CDN (`library_600x900_2x`, `library_hero`, `logo`, `header`), Libretro Thumbnails (`thumbnails.libretro.com`), and RetroAchievements media when RA is connected.
  - *Optional account / API-key providers:* SteamGridDB (API key), ScreenScraper (developer & user credentials), IGDB via Twitch (Client ID + Secret / in-memory OAuth token).
- **Per-Game Change Artwork Picker:** Browse candidates across enabled providers (routed strictly through the guarded HTTPS client), refresh artwork, or drag-and-drop / select a local custom image override per slot (`is_user_override = 1`).
- **Public-Repo-Safe Console Visuals & Procedural Fallbacks:** Ships clean Lar-styled minimalist monochrome/tinted vector console glyphs (original geometric hardware silhouettes — zero trademarked Nintendo/Sony/Sega/Valve logos committed in the repo), supports an optional local custom console icons folder, and renders crisp collector-sleeve fallback cover cards (console glyph + short badge + Lar studio palette) when art is missing or offline.
- **Lightness & Caching:** Strictly local bounded disk cache (`~/Library/Application Support/Lar Games/ArtworkCache/`, never in iCloud Drive) + `NSCache` memory cache; downsamples on decode via `CGImageSourceCreateThumbnailAtIndex` to display pixel size; zero idle polling (fetches on demand or user-triggered scrape).

### 9. Native UI, Controller Support, Sparkle 2 & Release Pipeline

- **UI:** Pure native SwiftUI + AppKit (`NavigationSplitView` sidebar, lazy artwork grid, Game Detail, unobtrusive Game Options sheet, Settings with interactive Display Mode Visual Previews, Achievements Feed, Save Vault timeline, Runtimes & Updates, Couch Mode).
- **Design system:** `LarGames/DesignSystem` holds the spacing scale, radii, semantic colors and shared components (cards, row groups, section headers, tags, notices, sheets). Views take every padding, color and animation from it rather than picking their own. Text uses the system's text styles. `larSidebarPane()` and `larSettingsWindow()` port lar-apple's floating sidebar and Settings window; Settings is a `Window` rather than a `Settings` scene, which would keep its sidebar narrow and flush.
- **Library index:** `LibraryIndex` derives the account-scoped shelves, platforms and lookups once per library change, so pages read stored arrays instead of filtering and sorting in `body`.
- **Play state:** `AppState.playState(for:)` and `performMainAction(for:)` decide what a game's main button says and does for Home, the game page and Couch Mode alike.
- **Images:** Covers are downsampled off the main actor and kept in a cost-limited memory cache. A cover that doesn't fit its frame sits on an 8×8 pixel sample of itself, stretched, instead of a live blur. That sample, and the trimming of a logo's clear margins, are made with the image off the main actor (`ArtworkTreatment`).
- **Controller Navigation:** Apple `GameController` (`GCController`) supporting DualSense, Xbox, and Nintendo controllers across the grid, detail view, and Couch Fullscreen.
- **Sparkle 2:** Identical lifecycle to `lar-awake` — `SPUStandardUpdaterController` disabled gracefully on unsigned local builds and enabled when `SUPublicEDKey` is injected at Release time. Sparkle verifies EdDSA archive signatures (`sparkle:edSignature`) against embedded `SUPublicEDKey` over HTTPS GitHub Releases (stable feed: `releases/latest/download/appcast.xml`, nightly feed: `releases/download/nightly-feed/appcast.xml`).
- **CI & Release:** Matches `lar-awake` exactly — `.github/workflows/ci.yml` (exact workflow name/file preserved for Release's exact-SHA CI gate), `conventional-commits.yml`, manual `release.yml` (`nightly` from CI-green `main`, `stable` rebuilding latest nightly), `scripts/build-release.sh` (arm64 Release build, sign, notarize, staple, DMG/ZIP, Sparkle appcast, SHA256SUMS), and `scripts/release-secrets.sh`.

---

## PR-Gated Milestone Plan (with Early Feasibility Gates)

1. **PR 1 (`feat/foundation`)**: Finalized architecture & spec docs, CI/CD & release pipeline (`ci.yml`, `conventional-commits.yml`, `release.yml`, release scripts + unit tests), open-source governance (`CONTRIBUTING.md`, `AGENTS.md`, `THIRD_PARTY_NOTICES.md`, issue/PR templates), `LarGames.xcodeproj` + `Packages/LarGamesCore` scaffold, Sparkle 2 integration, Lar brand icon & mark assets, and verified unsigned arm64 release build.
2. **PR 2 (`feat/library-and-ui`)**: Corrected SQLite schema (`games`, `game_artwork`, `game_installations`, `game_overrides`, `play_sessions`, `achievements`, `save_snapshots`, `library_folders`, `sync_state`) + migrations, read-only VDF/ACF Steam + Standalone + ROM scanners, multi-slot artwork & console glyph hooks, native SwiftUI + AppKit library UI (sidebar, grid with Adaptive Shelf vs Uniform 2:3 Posters layout toggle, game detail, per-game overrides sheet, interactive Display Policy visual previews in Settings, `GCController` navigation).
3. **PR 3 (`feat/artwork`)**: Dedicated Game & Console Artwork system — multi-slot (`cover`/`hero`/`logo`/`icon`) provider pipeline (local Steam cache/ROM sidecars/embedded art/`.icns`, Steam CDN, Libretro Thumbnails, RA media, optional Keychain-authenticated SteamGridDB / ScreenScraper / IGDB), Settings → Artwork provider priority & sign-in UI, per-game Change Artwork candidate browser & local drag-and-drop override picker, Lar-styled public-repo-safe vector console glyphs + optional local custom console art folder, procedural fallback cards, and strictly local bounded `CGImageSource`-downsampled `ArtworkCache` + `NSCache`.
4. **PR 4 (`feat/execution-engine`)**: `KeychainStore` (if not already introduced in PR 3), `GameRunner` implementations (Native macOS, Windows ARM64 Proton/FEX/Metal with intact Protium runtime reuse & full prefix symlink isolation, RetroArch with isolated `0600` `--config`, PPSSPP, Dolphin, detection-only Switch), Steam Web API owned-games + `appdetails` platform availability + managed `DepotDownloader` (`InstallOutcome`, child-only `0700` `HOME`, ranked exe/picker resolution), `DisplayPolicyEngine` with honest capability matrix, strict exact-key allowlisted `CompatibilityProfiles.json`, `RuntimeManager` (bundled catalog, SHA-256 + binary `codesign` verify, zip-slip guard, rollback, update checker), zero-polling `ProcessSessionMonitor` (pre-dispatch intent, restart reattachment, `wineserver` startup handoff), UI wiring (Launch/Stop, Couch Fullscreen, Runtimes & Updates) — **gated on live verification of owned-game platform resolution & install-to-launch path (macOS & Windows), native Steam launch, Windows/FEX launch in an isolated temp prefix verifying Steamworks/execution + unchanged `config.vdf` SHA-256, local emulator launches (including display policy checks), and crash-before-PID-persistence recovery**.
5. **PR 5 (`feat/achievements-and-saves`)**: Steam Web API Achievements + RetroAchievements (cartridge/PSP hasher, separate softcore/hardcore timestamps, one-time password-to-token exchange + isolated per-session `--config` directory stripping & prepending managed keys), Unified Achievements Feed UI, Safe Journaled Unified Save Vault (logical roots, per-root availability status, Ludusavi filesystem paths + explicit registry-unsupported reporting, shared-container cross-game locks, held-FD + non-nil `volumeUUID` checks, write settling, iCloud completeness check, path confinement, exact write-set rollback, durable `F_FULLFSYNC` flush order + phase-safe recovery, promoted user-visible `preRestore` inverse-write-set undo including empty shared-root `createdPaths`), Save Vault UI — **gated on populated conflicting-config RetroArch RA login (verifying normal exit, Save Current Configuration, AND Save New Configuration leave user `retroarch.cfg` and `rgui_config_directory` free of `cheevos_token`), recoverable multi-root restore, undoing a successful restore (including empty shared-root `createdPaths`), "vault goes offline before promotion -> play -> relaunch keeps new saves", and "kill during `promotingPreRestore` keeps the restore"**.
6. **PR 6 (`feat/live-verification-and-polish`)**: Broader compatibility profiles, full live smoke test across local Steam/ROM libraries & emulators, idle memory/CPU profiling recorded in PR, `README.md` / `SPEC.md` final sync, and UI polish.
