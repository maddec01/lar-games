# Lar Games — Product Specification

All your games, native on Mac.

## Product Goals
- One native Apple silicon macOS app for native macOS Steam games, Windows Steam games, standalone macOS apps, and console/handheld emulators.
- Zero-friction onboarding & sign-in: guided Setup Assistant tailored to the game types, systems, and runtime location (**This Mac** or a custom folder such as an external drive carrying managed runtimes, RetroArch cores, and optional Save Vault cleanly across Macs), native **Steam QR Code** sign-in (`IAuthenticationService` using `MobileApp` tokens for reliable silent refresh and `IPlayerService/GetGameAchievements` + `GetUserAchievements` for Steam Achievements), **RetroAchievements** username + password sign-in (works with `cheevos_token` alone for both achievements and media, filtering synthetic `CLIENT_WARNING_ID` entries, no Web API key required), and **ScreenScraper** username + password sign-in (build-injected developer credentials in signed CI releases; never exposes developer key UI to end users).
- Zero-setup defaults: automatically detects local signed runtimes and emulators (or existing runtimes & cores in a custom runtime location), checks latest upstream versions on demand, silently downloads/installs missing managed tools & libretro cores (`RetroArch` + arm64 cores, `PPSSPP`, `Dolphin`, Windows Steam Downloader) in the background with zero external popups (`hdiutil -nobrowse -noverify -noautoopen`, anti-popup RetroArch/Dolphin launch flags), and supports pin-safe **Uninstall** and download-first atomic **Reinstall** of Lar-managed runtimes (never touching user `/Applications`). Switch emulators remain strictly detection/suggestion-only (recommending **MacGlantine** for Switch 1 & 2 alongside Ryujinx, Eden, and Sudachi).
- Never modifies macOS Steam's `config.vdf` or reverse-engineers its binary AppInfo cache.
- Unified playtime tracking (excluding Mac sleep, with pre-dispatch launch intent, bundle + executable-path Steam handoff tracking with launcher-exit reattachment, monotonic non-double-counted Steam playtime baselines + `rtime_last_played` persistence, and live-process reattachment across app restarts), unified achievements hub (**By Game** completion overview + **Achievement Feed** across Steam & RetroAchievements including Hardcore mode, strict account isolation across all shelves and Couch Mode, surfaced in Game Details and as a Lar Video–style punched-slot progress bar on game thumbnails), exact **Runtime & Display** transparency in Game Details, macOS toolbar **Display Mode** control, dedicated **Systems** and **Steam Library** browser with plain-English Mac vs. Windows install cards, and **Save Vault** (Ludusavi filesystem manifests + emulator saves) — all local-first and architected for future Lar Account / Lar Server sync.
- Consistent Display Mode across every runner with interactive visual previews in a modern Lar Video–style searchable sidebar Settings window, live-verified RetroArch borderless below-menu-bar presentation, PPSSPP `--appendconfig=<path>` sizing (1.19+/2.x compatible), and Dolphin `RenderToMain=False` window geometry.
- Full gamepad support (DualSense, Xbox, Nintendo) for Couch Fullscreen mode.

## Display Modes
1. **Desktop Window** — Standard resizable macOS window with title bar and macOS window controls.
2. **Fullscreen + Menu Bar** — Borderless/sized window filling the display frame below the macOS menu bar so Control Center, clock, and menus remain reachable. RetroArch is live-verified **Supported** (borderless below menu bar); PPSSPP and Dolphin apply per-session window geometry and remain transparently labeled **May Vary** where OS title bars or game-controlled windowing apply.
3. **Couch Fullscreen** — Edge-to-edge fullscreen with controller-first navigation and zero desktop chrome.

Settings displays interactive visual mockups illustrating each display mode on a Mac display. Individual games may override the global mode inside **Game Options**, and each game's detail view transparently displays if a runner falls back to an approximate mode.

## Game & Console Artwork
- Every game has four distinct artwork slots: `cover` (grid), `hero` (detail & Couch backdrop), `logo` (transparent overlay), and `icon` (compact rows / macOS apps), plus a per-game **Change Artwork** picker for candidate browsing, re-scraping, and custom local image overrides.
- Users can switch grid layout in Settings (or the toolbar View menu) between **Adaptive Shelf** (default — equal-row-height shelf preserving each cover's natural box proportions without cropping) and **Uniform 2:3 Posters** (consistent poster frames with fitted blurred backdrops for mismatched art).
- Settings → Artwork lets users enable/disable and prioritize artwork providers: zero-login local sources (Steam librarycache/custom grid, ROM sidecars, embedded ROM art, macOS `.icns`), Steam, Libretro Thumbnails, and RetroAchievements media by default, plus optional Keychain-authenticated SteamGridDB, ScreenScraper, and IGDB providers.
- Ships clean Lar-styled minimalist monochrome/tinted vector console glyphs (no trademarked logos committed in the public repo), optional local custom console art packs, procedural fallback cover cards, and a strictly local bounded `CGImageSource`-downsampled disk + `NSCache` memory cache.

## Compatibility Profiles & Game Options
- Default experience is clutter-free: bundled JSON compatibility profiles automatically supply per-game Metal/DXMT/`MTLD3D_CONFIG` tuning, launch flags, and emulator core mappings using a strict exact-key environment allowlist (runner-owned isolation variables are always applied last and cannot be overridden).
- Power users can open **Game Options** from any game's detail view to override:
  - Build variant (Native macOS vs. Windows build)
  - Runner selection
  - Display policy
  - Custom launch arguments and allowlisted environment variables
  - Custom save paths (and local-only Wine prefix / executable path overrides)

## Security, Privacy & Safe Save Restore
- Credentials live in macOS Data Protection Keychain (`works.lar.games`, enabled by the embedded Developer ID provisioning profile with `keychain-access-groups` — zero `SecurityAgent` password prompts across launches or Sparkle updates), falling back on unsigned local builds to an app-private AES-256-GCM encrypted vault (`~/Library/Application Support/Lar Games/Auth/vault.enc`, `0600` inside `0700`, never touching legacy Login Keychain). RetroAchievements passwords are exchanged once for `cheevos_token` and discarded. When launching RetroArch with RetroAchievements, `cheevos_username` and `cheevos_token` (never raw password) are placed in an isolated per-session `0700` directory (`RunTmp/<sessionId>/retroarch.cfg`, `0600`) with `config_save_on_exit = "false"` and `rgui_config_directory` redirected inside the session directory — recursively deleted on exit and swept on startup, leaving the user's real `retroarch.cfg` and config directories untouched even on manual Save Current Configuration or Save New Configuration.
- Managed runtime downloads require an independently trusted authenticity anchor before activation: Developer ID Team signature verification (`RetroArch` Team `UK699V5ZS8`, `Dolphin` Team `97835T4369`), GitHub Releases official SHA-256 asset `digest` (`PPSSPP`), or pinned SHA-256 digests (`DepotDownloader`). All archives are pre-inspected against path traversal, hardlinks, and symlink escapes before extraction, and bounded by strict HTTPS host allowlisting and download size caps. Nightly arm64 libretro cores from `buildbot.libretro.com` do not publish upstream hashes or Developer ID signatures; Lar Games confines them via strict HTTPS host allowlisting, download size cap, and `extractArchiveSafely` pre-extraction validation.
- Save Vault restores acquire both per-game and shared-container locks, skip unavailable snapshot roots, verify every target root is mounted with a non-nil `volumeUUID` bound via open directory descriptors during apply/rollback and verify every blob passes SHA-256 locally, store a strictly local `preRestore` safety backup and exact write-set journal with a durable `fsync` commit point (`applying` -> `promotingPreRestore`) so startup recovery never rolls back a committed restore, and promote `preRestore` (including `createdPaths` for clean shared-root undo) into the vault before marking `committed` and deleting staging.
- SQLite stays strictly local; only immutable Save Vault blobs and snapshot manifests may be placed in iCloud Drive or a custom sync folder.

## Lightness Budget
Measure and record in PRs:
- Native SwiftUI + AppKit (zero webviews/Electron).
- Zero Lar-owned polling loops and negligible quiescent CPU (~0%) while idle (including any Lar-owned helpers), with wakeups limited to configurable Sparkle 2 automatic update checks (enabled by default in signed builds, toggleable in Settings) and launch/user-triggered dependency checks.
- Minimal dependencies: Sparkle 2 for app updates; Apple system frameworks for everything else.

## Distribution & Updates
- Apple silicon (`arm64`), non-sandboxed Developer ID + Hardened Runtime, minimum macOS 15.0 (Windows ARM64 FEX runtime requires macOS 27+).
- Sparkle 2 automatic updates verifying EdDSA archive signatures against embedded `SUPublicEDKey` over HTTPS GitHub Releases. Manual `Release` workflow (`nightly` from CI-green `main`, `stable` rebuilding latest nightly) matching `lar-awake`.
