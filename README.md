<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/lar-games-on-dark.png">
    <img alt="Lar Games" src=".github/assets/lar-games-on-light.png" height="56">
  </picture>
</p>

<p align="center">All your games, native on Mac.</p>

<p align="center">
  <a href="https://github.com/maddec01/lar-games/releases"><strong>Download</strong></a> (Apple silicon, nightly builds) ·
  <a href="#get-started">Get started</a> ·
  <a href="CONTRIBUTING.md">Build from source</a>
</p>

Lar Games is a native Apple silicon Mac app for your whole library — macOS and Windows Steam games, standalone Mac apps, and console or handheld emulators — with one display mode, unified playtime and achievements, and automatic save backups.

Built in SwiftUI and AppKit with no Electron, no webviews, and no background polling while idle. It reads your Steam library read-only and never modifies Steam's configuration files.

## What you get

- **One library for everything you play.** Browse Mac games, Windows Steam games, standalone Mac apps, and emulated consoles side by side with multi-slot artwork, instant search, and **Adaptive Shelf** or **Uniform 2:3 Posters** grids.
- **Mac build first, Windows when needed.** Uses a game's native macOS build by default. When a Steam game is Windows-only — or when you pick the Windows version — Lar Games installs it into its own folder and runs it through a signed native ARM64 Proton/FEX + Metal runtime ([Protium](https://github.com/0xLeathery/protium)) in an isolated prefix.
- **Opt-in Apple Silicon emulators.** Lar Games never bundles or silently installs emulators. Each console lists curated native Apple Silicon options with one marked **Recommended**: pick what you want and install, verify, and configure most options right inside the app (or download from official releases / use copies already in `/Applications`).
- **One display mode everywhere.** Choose **Desktop Window**, **Fullscreen + Menu Bar**, **Couch Fullscreen**, or **Entire Screen** once — with interactive previews in Settings, an in-app launch screen that hides window setup until the game is ready, per-game overrides, and a clear note where applicable when a game or runner approximates a mode.
- **Couch Mode and full controller support.** Navigate your library, browse game pages, and launch games from the sofa with DualSense, Xbox, or Nintendo controllers, with prompts matching your connected controller.
- **Unified playtime and achievements.** Every session is tracked the same way (excluding Mac sleep), and **Steam Achievements** and **RetroAchievements** (including Hardcore mode) come together in one feed and on supported game pages.
- **Save Vault with safe rollback.** Automatically backs up saves when you exit for Windows prefixes, emulators with a known save folder (such as RetroArch, Dolphin, PPSSPP, DuckStation, and RPCS3), and known Mac titles — with timestamped history, crash-safe restore and undo, and optional iCloud Drive or custom folder sync. For other games (including MacGlantine, melonDS, and SameBoy), add a save folder in **Game Options**.
- **One storage folder, local-first.** Keep downloaded runtimes, isolated emulator data, Windows prefixes, games, artwork cache, and saves together on your Mac or on an external SSD. Credentials stay in macOS Keychain (with an encrypted local fallback when unavailable), with no analytics, tracking, or relay.

## Supported platforms

Recommended choices in **bold**.

| Platform | Runners & Apple Silicon Emulators | Achievements |
| --- | --- | --- |
| **Steam (macOS)** | **Native macOS build** | Steam Achievements |
| **Steam (Windows)** | **Signed ARM64 Proton + FEX + Metal ([Protium](https://github.com/0xLeathery/protium))** | Steam Achievements |
| **Standalone macOS** | **Native `.app` bundles** | — |
| **Nintendo Switch (1 & 2)** | **MacGlantine**, Ryubing (Switch 1), Lichii, Eglantine | — |
| **Wii U / Wii / GameCube** | **Cemu** (Wii U), **Dolphin** (GC/Wii), RetroArch | — |
| **Nintendo 3DS / DS** | **Azahar** / Panda3DS (3DS), **melonDS** (DS), RetroArch | Live sign-in in RetroArch (DS) |
| **Game Boy / GBC / GBA** | **SameBoy** (GB/GBC), **mGBA** (GBA), RetroArch, ares, Mesen | RetroAchievements (sync + live sign-in in RetroArch) |
| **NES / SNES / N64** | **RetroArch**, Mesen (NES/SNES), ares | RetroAchievements (sync + live sign-in in RetroArch) |
| **PlayStation 1 / 2 / 3 / Vita** | **DuckStation** (PS1), **ARMSX2** / Play! (PS2), **RPCS3** (PS3), **Vita3K** (Vita), RetroArch, ares | Live sign-in in RetroArch (PS1) |
| **PSP** | **PPSSPP**, RetroArch | RetroAchievements (ISO sync; live sign-in in RetroArch) |
| **Xbox** | **xemu** | — |
| **Sega (Master System–Dreamcast)** | **Flycast** (Dreamcast), **RetroArch** (SMS, Game Gear, Genesis, CD, 32X, Saturn), ares, Mesen | RetroAchievements (SMS/GG/Genesis sync + live sign-in in RetroArch) |
| **Classic & Arcade** (PC Engine, Atari 2600/7800/Lynx, Neo Geo, Neo Geo Pocket, WonderSwan, Virtual Boy, Arcade) | **RetroArch**, ares (PC Engine, Atari 2600, Neo Geo, Neo Geo Pocket, WonderSwan), Mesen (PC Engine, WonderSwan) | RetroAchievements (PC Engine sync + live sign-in in RetroArch) |

## Get started

Requires an Apple silicon Mac:
- **macOS 26+** for native macOS games and emulators.
- **macOS 27+** for Windows Steam games via the native ARM64 FEX runtime.

1. Download the latest build from [GitHub Releases](https://github.com/maddec01/lar-games/releases), open the `.dmg`, and drag **Lar Games** to **Applications**.
2. Open **Lar Games** — the Setup Assistant lets you pick your storage location (this Mac or an external SSD), add ROM folders, and sign in to Steam (via QR code) or RetroAchievements. Existing local Steam libraries and emulators are detected automatically.
3. Pick your default display mode in **Settings → Display** and grid style in **Settings → Appearance**.
4. Select any game and click **Install** or **Play**.

Signed releases check for updates automatically via Sparkle 2 (configurable in **Settings → Runtimes & Updates**).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) to build from source, run tests, and cut releases, or read [docs/SPEC.md](docs/SPEC.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for product and system details. Report bugs and ideas in [Issues](https://github.com/maddec01/lar-games/issues).

## Credits and licence

[MIT](LICENSE).

Lar Games orchestrates and builds on the work of the open-source Mac gaming and emulation communities, including Valve's Proton, Wine, FEX, DXMT, mtld3d, Mesa KosmicKrisp, vkd3d-proton, Protium, DepotDownloader, Ludusavi, RetroAchievements, Sparkle, and upstream emulator projects. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
