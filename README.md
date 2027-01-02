# Lar Games

All your games, native on Mac.

Lar Games is a pure native Apple silicon Mac app (SwiftUI + AppKit, zero Electron/webviews, zero idle polling) for playing your entire Steam library (macOS and Windows) alongside your console and handheld emulators in one consistent interface — with unified playtime, Steam and RetroAchievements, crash-safe journaled save backups, and a single display policy across everything you play.

Install one app, point at your libraries or sign in to Steam, and press Play.

## What you get

- **One library for everything you play.** Browse your native macOS Steam games, Windows Steam games, standalone macOS games, Nintendo Switch, PSP, Game Boy, GameCube/Wii, and other emulated systems side by side with consistent artwork, filtering, and search.
- **Opt-in Apple Silicon native emulator suggestions.** Lar Games never bundles or auto-installs emulators. For every supported console, Lar Games suggests strictly native Apple Silicon (`arm64` / Universal) emulators with one clearly marked **Recommended** — pick the option you want (for example, MacGlantine for Switch 1 & 2, or Ryubing for Switch 1; Azahar or Panda3DS for 3DS; ARMSX2 or Play! for PS2; DuckStation, RetroArch, or ares for PS1) and install & verify it directly inside the app (or auto-detect copies in `/Applications`).
- **Mac native first, Windows when needed.** Uses a game's native Apple silicon macOS build by default when available, and runs the Windows build through an intact signed native ARM64 Proton/FEX + Metal runtime when it isn't — with a per-game switch if you prefer the other version.
- **Consistent display and windowing.** Pick how you want to play once, with interactive visual previews in Settings:
  - **Desktop Window** — clean resizable macOS windows.
  - **Fullscreen + Menu Bar** — borderless/sized fullscreen below the macOS menu bar so the menu bar stays visible and reachable where supported (with transparent fallback badges when a runner approximates it).
  - **Couch Fullscreen** — fullscreen with no menu bar, built for a gamepad or TV.
  - **Entire Screen** — the whole display, including beside a MacBook's camera, for games that support it.
- **Unified playtime and achievements.** Every session is tracked the same way (excluding Mac sleep) whether it runs natively, through the Windows runtime, or in an emulator. **Steam Achievements** and **RetroAchievements** (including Hardcore mode) appear together in one feed and per-game progress view.
- **Unified Save Vault.** Automatically snapshots your saves when a game exits across macOS app folders, isolated Wine prefixes (using Ludusavi filesystem manifests), and emulator save directories. Browse timestamped history, roll back any save safely in one click (with automatic pre-restore safety snapshots and rollback protection), and keep everything locally on your Mac or synced via iCloud Drive (or Lar Server in the future).
- **Controller-ready everywhere.** Navigate the library and launch games with DualSense, Xbox, or Nintendo controllers, with consistent bindings carried into every runner and emulator.

## Supported platforms

| Platform | Suggested Apple Silicon Emulators / Runners | Achievements | Save Vault |
| --- | --- | --- | --- |
| **Steam (macOS)** | Native Apple silicon | Steam Achievements (Web API) | Local + Ludusavi paths |
| **Steam (Windows)** | Intact signed ARM64 Proton + FEX + Metal (Protium) | Steam Achievements (Web API) | Isolated Wine prefix + Ludusavi paths |
| **Nintendo Switch (1 & 2)** | **MacGlantine** (Recommended, Switch 1 & 2), Ryubing (Switch 1), Lichii, Eglantine | — | Custom / emulator save paths |
| **Wii U / Wii / GameCube** | **Cemu** (Wii U), **Dolphin** (Recommended, GC/Wii), RetroArch | RetroAchievements (Dolphin) | Cemu / Dolphin save folders |
| **Nintendo 3DS / DS** | **Azahar** (Recommended), Panda3DS, **melonDS** (Recommended), RetroArch | RetroAchievements (DS) | Emulator save directories |
| **PlayStation 1 / 2 / 3 / PSP / Vita** | **DuckStation** (PS1), **ARMSX2** / Play! (PS2), **RPCS3** (PS3), **PPSSPP** (PSP), **Vita3K** (Vita), RetroArch, ares | RetroAchievements (PS1/PSP) | Memory cards & save containers |
| **Xbox** | **xemu** (Recommended) | — | Custom save paths |
| **Retro Consoles & Handhelds** | **RetroArch** (arm64 cores), **ares**, **Mesen**, **mGBA**, **SameBoy**, **Flycast** (NES, SNES, N64, GB/GBC/GBA, Virtual Boy, Genesis, Sega CD, 32X, Saturn, Dreamcast, Master System, Game Gear, PC Engine, Atari 2600/7800/Lynx, Neo Geo, Neo Geo Pocket, WonderSwan, Arcade) | RetroAchievements (automatic token handoff in RetroArch) | Core save files & states |

Additional emulated systems plug into the same `GameRunner` interface.

## How it works

Lar Games keeps the user experience simple by separating the native macOS app from the execution backends it orchestrates:

### 1. Managed runtimes and emulator cores
Runtimes live in `~/Library/Application Support/Lar Games/Runtimes/`, pinned by version in the signed app bundle's catalog and verified against SHA-256 digests (and code signatures where required) before use:
- **Windows runtime:** Uses an intact signed native ARM64 Proton + FEX + Metal runtime (auto-detected from `/Applications/Protium.app/Contents/SharedSupport/runtime` or a verified managed install) paired with `DXMT` (D3D10/11), `mtld3d` (D3D9), Mesa `KosmicKrisp` + `vkd3d-proton` (Vulkan / D3D12), and `Zink` (OpenGL 4.6). Each game runs in an isolated Wine prefix.
- **Emulators:** Automatically detects local RetroArch + cores, PPSSPP, Dolphin, and Switch emulators, and downloads pinned standalone emulators/cores on demand (Switch emulators are detection-only; users supply their own keys and firmware).

### 2. Steam integration without Steam hacks
Lar Games discovers local Steam libraries strictly read-only (`libraryfolders.vdf` and `appmanifest_*.acf`) and supports installing macOS or Windows builds via a managed, SHA-256–verified Apple silicon `DepotDownloader` (supporting Steam Guard and QR sign-in) with native progress UI.

At launch, Steamworks DRM and achievements bridge cleanly to standard unmodified macOS Steam (`steam://` for native Steamworks titles, `lsteamclient` IPC for Windows titles) — never by patching macOS Steam's `config.vdf`, reverse-engineering its AppInfo cache, or installing background launch guards.

### 3. Runner protocol and allowlisted compatibility profiles
Every platform backend implements the same `GameRunner` contract:
- `install()` — fetch depots or prepare the runtime/core.
- `prepareLaunch()` — deterministically build launch flags, allowlisted environment variables, display policy overrides, and exit tracking strategy.
- `savePathSpecs()` — declare logical save roots watched by the Save Vault.

Per-game fixes (Metal/DXMT/`MTLD3D_CONFIG` tuning, frame caps, emulator core mappings) live in a plain, community-maintained JSON compatibility database with strict environment allowlisting so fixing a game never requires shipping a new app build.

### 4. Display policy engine
Before launching any game, Lar Games translates your chosen display mode (**Desktop Window**, **Fullscreen + Menu Bar**, **Couch Fullscreen**, or **Entire Screen**) into the exact launch flags, temporary emulator config overrides, and Wine/Metal settings supported by that runner — and transparently shows when a runner uses an approximate fallback. Individual games can override the global policy in **Per-Game Overrides**.

### 5. Save Vault and zero-polling session tracking
An event-driven session monitor (`NSWorkspace`, `DispatchSource`, and `wineserver -w`) tracks active gameplay time with zero idle polling and excludes Mac sleep. When a session ends and writes settle, Lar Games hash-diffs the game's save locations and writes a deduplicated SHA-256 snapshot to your Save Vault (ignoring unmounted external volumes so saves are never misread as deleted). Restoring any snapshot verifies all blobs, takes a pre-restore safety snapshot, and uses a crash-recoverable journal with automatic rollback on failure.

## Privacy and local-first design

Lar Games follows the same principle as the rest of [Lar](https://lar.works): **software that stays home.**

- Your SQLite library database, playtime history, compatibility overrides, and save snapshots stay on your Mac (only immutable Save Vault blobs and manifests are written to an optional iCloud Drive or custom sync folder).
- Steam Web API and RetroAchievements credentials are stored in the macOS Keychain (RetroAchievements passwords are exchanged once for a session token and discarded). When launching RetroArch with RetroAchievements enabled, `cheevos_username` and `cheevos_token` are passed via an isolated ephemeral `0600` `--config` file with `config_save_on_exit = "false"` that is deleted immediately on exit — leaving your real `retroarch.cfg` untouched even on manual save.
- Network requests go only to GitHub Releases for configurable Sparkle 2 app updates (enabled by default in signed builds, toggleable in Settings) and the services you connect (Valve/Steam, RetroAchievements, artwork providers, and pinned runtime/emulator releases). There is no analytics, no tracking, and no Lar relay.

## Get started

1. Download **Lar Games** for Apple silicon from [GitHub Releases](https://github.com/maddec01/lar-games/releases).
   - Native macOS games and emulators require macOS 26+.
   - Windows Steam games via the native ARM64 FEX runtime require macOS 27+.
2. Open Lar Games — your existing local Steam libraries and emulators are detected automatically, or add your ROM folders and connect Steam / RetroAchievements in Settings.
3. Choose your default display mode (**Desktop Window**, **Fullscreen + Menu Bar**, **Couch Fullscreen**, or **Entire Screen**) and grid layout (**Adaptive Shelf** or **Uniform 2:3 Posters**).
4. Pick a game and click **Install** or **Play**.

## Building & testing from source

Requires Xcode 26+ on Apple silicon macOS 26+ (Swift 6).

```bash
# Run the core SwiftPM test suite (persistence, discovery, artwork, runners, achievements, Save Vault)
swift test --package-path Packages/LarGamesCore

# Build an unsigned arm64 macOS release bundle (.app, .dmg, .zip, SHA256SUMS)
bash scripts/build-release.sh --unsigned

# Run CI governance & release script tests
node --test .github/scripts/*.test.cjs
bash scripts/release-secrets.test.sh
```

See [docs/SPEC.md](docs/SPEC.md) for the product specification and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the system architecture.

## Contributing

Lar Games is open source. See [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md). Report bugs, suggest improvements, or contribute per-game compatibility profiles in [Issues](https://github.com/maddec01/lar-games/issues).

## Credits and licence

[MIT](LICENSE).

Lar Games builds on the work of the open-source Mac gaming and emulation communities, including Valve's Proton, Wine, FEX, DXMT, mtld3d, Mesa KosmicKrisp, vkd3d-proton, Protium/Mach9, DepotDownloader, Ludusavi, RetroAchievements, Sparkle, and upstream emulator projects. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
