# Lar Games — Product Specification

All your games, native on Mac.

## Goals

- One lightweight, native Apple silicon macOS app (SwiftUI + AppKit, zero Electron/webviews, zero idle polling) for native macOS Steam games, Windows Steam games, standalone macOS apps, and console/handheld emulators.
- Zero Steam hacks: read local Steam libraries read-only and never modify macOS Steam's `config.vdf` or reverse-engineer its binary AppInfo cache.
- Local-first storage that stays on the user's Mac (or a chosen external SSD), structured for future Lar Account / Lar Server sync.

## Onboarding, Accounts & Storage

- **Setup Assistant** tailors first-run setup to the user's game types, systems, and **App Storage Location**.
- **App Storage Location** (**This Mac** or a custom folder/external SSD) holds everything Lar Games downloads or manages: runtimes, RetroArch cores, isolated emulator configs and saves, Save Vault, Windows prefixes, Lar-managed Windows Steam games, and artwork cache. Changing locations copies Save Vault (when following App Storage) and custom artwork overrides, switches active paths live, and offers a confirmed switch-without-copying path if a previous external drive is permanently gone.
- **Steam sign-in:** native Steam Mobile App QR code sign-in (with automatic token refresh) or optional Steam Web API key.
- **RetroAchievements:** username + password sign-in exchanged once for a session token (raw password discarded; works without a Web API key).
- **ScreenScraper:** optional username + password sign-in in signed releases with build-injected developer credentials (hidden when developer credentials are absent; never exposes developer key fields to end users).

## Window, Navigation & Couch Mode

- Floating glass sidebar matching Lar Music and Lar Video: **Search** and **Home**, **Library** (All Games, Recently Played, Favorites, Steam, Achievements), **Manage** (Save Vault, Runtimes & Updates), and a collapsible **Systems** section. Background activity sits above the account footer, which opens Settings (⌘,); clicking an active install reopens its sheet. One game installs at a time. Beside a game's detail page (dark in every appearance), the sidebar is dark too.
- Keyboard shortcuts: ⌘1–⌘9 for sidebar pages, ⌘F to search, ⌘[ to go back, ⌘R to rescan the library, ⇧⌘F for Couch Mode.
- A game's page puts key art, play state, and primary action first, then playtime, achievements, and saves, then **Runs With** (runner, build variant, display mode, custom options) and install path.
- **Couch Mode** fills the window (and can optionally launch at startup or use fullscreen — both off by default), hides window chrome, and is driven by controller (DualSense, Xbox, Nintendo) or keyboard with prompts matching the connected controller. Holding a direction repeats; game actions require a distinct press. Tabs cover Home, All Games, Favorites, and each system; opening a game shows its own detail page with Play, Favorite, Display Mode, Achievements, activity, runtime health, and saves.

## Display Modes & Launch Screen

1. **Desktop Window** — standard resizable macOS window with title bar and window controls.
2. **Fullscreen + Menu Bar** — fills the screen below the macOS menu bar with no title bar so system menus stay reachable.
3. **Couch Fullscreen** — fullscreen with no menu bar (sits below the camera housing on MacBooks).
4. **Entire Screen** — covers the whole display including beside the camera where supported.

Settings shows interactive previews of all four modes. Individual games can override the global mode in **Game Options**, and Game Details shows an inline note where applicable when a runner approximates the selected mode.

- **Launch screen** (on by default): pressing Play turns the app window into the game's artwork until the game's window is ready, then hands focus directly to the game and returns to the library on exit. From fullscreen library or Couch Mode, it covers the display with a black surround behind games that cannot fill the screen. Esc or controller B returns to the library; a slow start offers **Show Steam** and **Back to Library** (or **Show Desktop** in the fullscreen backdrop). Message boxes that appear before the game are brought forward; games that exit before showing a window are reported.
- **Arrange game windows** (on by default): uses macOS Accessibility (requested once before the first game that needs it) to place games in the chosen display mode without changing their internal resolution or graphics settings.
- Steam starts with `-silent` and stays in the background.

## Emulators & Runtimes

- Emulators are strictly opt-in and never bundled or installed silently. Every supported console presents curated native Apple Silicon (`arm64` / Universal, zero Rosetta) options with one marked **Recommended**, plus auto-detection of copies in `/Applications` and `~/Applications`.
- Launching a game whose chosen emulator or RetroArch core is missing opens an integrated, controller-accessible **Choose an Emulator / Preparing to Play** sheet with live download, verification, install, and configuration progress (speed, ETA, sidebar Downloads popover, and full cancellation).
- Managed runtimes and emulators require an upstream authenticity check (Developer ID Team signature + Apple FEX entitlements — plus GitHub SHA-256 when published — for Protium; Developer ID Team signature for RetroArch and Dolphin; GitHub Release SHA-256 digest for standalone emulators, falling back to an official releases link when no digest is published; GitHub Release or pinned SHA-256 for DepotDownloader, selecting a verifiable release or reporting failure) and verify archives against path/symlink escapes.
- **Runtimes & Updates** supports pin-safe **Uninstall** (with optional managed-data removal, never touching `/Applications`), **Roll Back**, atomic **Reinstall**, and expandable **Configuration Details** per runtime showing storage isolation mode, applied settings, influencing app settings, managed config files, and **Reapply Config**. Changing **Settings → Storage**, Display Mode, or Arrange Game Windows refreshes managed configs automatically (RetroAchievements Hardcore is applied per session in RetroArch's ephemeral launch config).

## Game Options

- Sensible defaults out of the box (macOS build first when available, recommended Apple Silicon emulators, no bundled per-game compatibility database).
- **Game Options** lets power users override build variant (macOS vs. Windows), runner, display mode, custom launch arguments, allowlisted environment variables (strict exact-key allowlist; runner isolation variables always win), and local save/prefix/executable paths.
- Active custom arguments or environment variables appear under **Runs With** in Game Details with a direct **Edit…** shortcut.

## Playtime, Achievements & Save Vault

- **Playtime:** unified tracking across native, Windows, and emulated launches excluding Mac sleep, surviving app restarts and Steam handoffs without double-counting.
- **Achievements:** unified **Games** completion overview and **Activity** feed across Steam and RetroAchievements (with separate Softcore/Hardcore tracking, strict per-account isolation, Game Details view, and punched-slot thumbnail progress bars).
- **Save Vault:** automatic post-exit snapshots (plus manual snapshots) for isolated Windows prefixes, emulators with a known save folder (such as RetroArch, Dolphin, PPSSPP, DuckStation, and RPCS3), and known Mac titles — plus any custom save folders added in **Game Options** (needed for standalone Mac apps and emulators without a default save folder, such as MacGlantine, melonDS, and SameBoy). Supports timestamped history, crash-safe multi-root restore and undo (with confirmation), unavailable-volume protection (never misreading unmounted drives as deleted saves), and optional iCloud Drive or custom sync folder for immutable blobs and manifests.

## Game & Console Artwork

- Four independent slots per game (`cover`, `hero`, `logo`, `icon`) with a per-game **Change Artwork** picker for candidate browsing, re-scraping, and custom local image overrides.
- Grid layout switches between **Adaptive Shelf** (default, preserving natural box proportions) and **Uniform 2:3 Posters** in Settings → Appearance or the grid filter menu.
- Configurable provider order in Settings → Artwork: local sources, Steam, Libretro Thumbnails, and RetroAchievements media by default, plus optional Keychain-authenticated SteamGridDB, ScreenScraper, and IGDB.
- Ships clean Lar-styled vector console glyphs (no trademarked logos), optional local custom console art packs, procedural fallback sleeves, and a strictly local bounded disk + memory cache.

## Privacy & Security

- Signed builds with an embedded provisioning profile store credentials in macOS Data Protection Keychain (`works.lar.games`); other builds fall back to an app-private AES-256-GCM encrypted vault (never prompting via legacy Login Keychain).
- RetroArch receives `cheevos_username` and `cheevos_token` only via an isolated per-session `0600` config with `config_save_on_exit = "false"`, deleted on exit so the user's real `retroarch.cfg` stays untouched.
- SQLite stays strictly local; only immutable Save Vault blobs and manifests may live in a sync folder.

## Lightness Budget & Distribution

- Native SwiftUI + AppKit with minimal dependencies (Sparkle 2 for app updates; Apple frameworks for everything else) and ~0% quiescent CPU with zero Lar-owned idle polling.
- Apple silicon (`arm64`), non-sandboxed Developer ID + Hardened Runtime, macOS 26+ (macOS 27+ for Windows ARM64 FEX runtime).
- Sparkle 2 automatic update checks with EdDSA signature verification over GitHub Releases (`nightly` from CI-green `main`, `stable` rebuilding latest nightly).
