# Lar Games

All your games, native on Mac.

Lar Games is a native Apple silicon Mac app for playing your entire Steam library (macOS and Windows) alongside your console and handheld emulators in one consistent interface — with unified playtime, Steam and RetroAchievements, automatic save backups, and a single display policy across everything you play.

Install one app, sign in to Steam, point at your ROMs, and press Play.

## What you get

- **One library for everything you play.** Browse your native macOS Steam games, Windows Steam games, Nintendo Switch, PSP, Game Boy, and other emulated systems side by side with consistent artwork, filtering, and search.
- **Zero-setup runtimes.** You never install Wine, CrossOver, or standalone emulators by hand, and Lar Games never hacks or patches your Mac Steam installation. Managed runtimes and emulator cores are downloaded, SHA-256 verified, and updated automatically on demand.
- **Mac native first, Windows when needed.** Uses a game's native Apple silicon macOS build by default when available, and runs the Windows build through a managed native ARM64 Proton/FEX + Metal runtime when it isn't — with a per-game switch if you prefer the other version.
- **Consistent display and windowing.** Pick how you want to play once:
  - **Desktop Window** — clean resizable macOS windows.
  - **Fullscreen + Menu Bar** — borderless fullscreen that keeps the macOS menu bar visible and reachable across games and emulators.
  - **Couch Fullscreen** — edge-to-edge, controller-first mode built for a gamepad or TV.
- **Unified playtime and achievements.** Every session is tracked the same way whether it runs natively, through the Windows runtime, or in an emulator. **Steam Achievements** and **RetroAchievements** (including Hardcore mode) appear together in one feed and per-game progress view.
- **Unified Save Vault.** Automatically snapshots your saves when a game exits across macOS app folders, Wine prefixes, and emulator save directories. Browse timestamped history, roll back any save in one click, and keep everything locally on your Mac or synced via iCloud Drive (or Lar Server).
- **Controller-ready everywhere.** Navigate the library and launch games with DualSense, Xbox, or Nintendo controllers, with consistent bindings carried into every runner and emulator.

## Supported platforms

| Platform | Runner | Achievements | Save Vault |
| --- | --- | --- | --- |
| **Steam (macOS)** | Native Apple silicon | Steam Achievements | Local + Ludusavi paths |
| **Steam (Windows)** | Managed ARM64 Proton + FEX + Metal | Steam Achievements | Wine prefix + Ludusavi paths |
| **Nintendo Switch** | Managed Switch emulator (Metal) | — | NAND save directory |
| **PlayStation Portable** | Managed PPSSPP (Metal) | RetroAchievements | `PSP/SAVEDATA` |
| **Game Boy / GBC / GBA** | Managed mGBA / libretro core | RetroAchievements | `.sav` / battery saves |

Additional emulated systems plug into the same runner interface.

## How it works

Lar Games keeps the user experience simple by separating the native macOS app from the execution backends it orchestrates:

### 1. Managed runtimes and emulator cores
Runtimes live in `~/Library/Application Support/Lar Games/Runtimes/`, pinned by version and verified against SHA-256 digests before use:
- **Windows runtime:** Native ARM64 Proton + FEX (no Rosetta) paired with a modern Metal graphics stack (`DXMT` for Direct3D 10/11, `mtld3d` for Direct3D 9, Mesa `KosmicKrisp` + `vkd3d-proton` for Vulkan and Direct3D 12, and `Zink` for OpenGL 4.6).
- **Emulators:** Pinned standalone emulators and libretro cores fetched on demand the first time you add or launch a game for that system, preconfigured with your controller, RetroAchievements credentials, and display policy.

### 2. Steam integration without Steam hacks
Lar Games connects directly to Valve's official depot and account protocols (supporting Steam Guard and QR sign-in) so it can list your library and download either the macOS or Windows build with a native progress UI.

At launch, Steamworks DRM, achievements, and stats are handled cleanly through a standard background Steam bridge (`lsteamclient` or a managed headless Steam session) — never by patching macOS Steam's `config.vdf`, reverse-engineering its AppInfo cache, or installing background launch guards.

### 3. Runner protocol and compatibility profiles
Every platform backend implements the same small `Runner` contract:
- `discover()` — find installed titles or ROMs.
- `install()` — fetch depots or verify ROMs and prepare the prefix or core.
- `launch(game, displayPolicy)` — apply environment variables, install scripts, controller bindings, and windowing rules, then run.
- `savePaths(game)` — report the exact directories and files watched by the Save Vault.

Per-game fixes (graphics overrides, adapter spoofing, install script fallbacks, frame caps, emulator shaders) live in a plain, community-maintained JSON compatibility database so fixing a specific game doesn't require shipping a new app build.

### 4. Display policy engine
Before launching any game, Lar Games translates your chosen display mode (**Desktop Window**, **Fullscreen + Menu Bar**, or **Couch Fullscreen**) into the exact launch flags, emulator INI overrides, and Wine/Metal presentation settings for that runner. Individual games can override the global policy when a title needs special handling.

### 5. Save Vault and session tracking
A single process monitor tracks active gameplay time uniformly across native apps, Windows processes, and emulators. When a session ends, Lar Games hash-diffs the game's save locations (using the open-source Ludusavi manifest database for PC titles and known paths for emulators) and writes a deduplicated snapshot to your Save Vault.

## Privacy and local-first design

Lar Games follows the same principle as the rest of [Lar](https://lar.works): **software that stays home.**

- Your library database, playtime history, compatibility overrides, and save snapshots stay on your Mac.
- Steam and RetroAchievements credentials are stored in the macOS Keychain.
- Network requests go only to the services you connect (Valve/Steam, RetroAchievements, artwork providers, and pinned runtime/emulator releases). There is no analytics, no tracking, and no Lar relay.

## Get started

1. Download **Lar Games** for Apple silicon from [GitHub Releases](https://github.com/maddec01/lar-games/releases).
   - Native macOS games and emulators require macOS 15+.
   - Windows Steam games via the native ARM64 FEX runtime require macOS 27+.
2. Open Lar Games and sign in with your **Steam** account (and optionally **RetroAchievements**).
3. Add any folders containing your console or handheld ROMs.
4. Choose your default display mode (**Desktop Window**, **Fullscreen + Menu Bar**, or **Couch Fullscreen**).
5. Pick a game and click **Install** or **Play** — Lar Games fetches the required runtime automatically on first launch.

## Contributing

Lar Games is open source. Report bugs, suggest improvements, or contribute per-game compatibility profiles in [Issues](https://github.com/maddec01/lar-games/issues).

## Credits and licence

[MIT](LICENSE).

Lar Games builds on the work of the open-source Mac gaming and emulation communities, including Valve's Proton, Wine, FEX, DXMT, mtld3d, Mesa KosmicKrisp, vkd3d-proton, Protium/Mach9, Ludusavi, RetroAchievements, and upstream emulator projects.
