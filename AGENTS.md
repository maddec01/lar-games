# Lar Games

The product spec is `docs/SPEC.md` and the architecture is `docs/ARCHITECTURE.md`; keep them in step with behaviour changes.

- Lightness comes first: pure native SwiftUI + AppKit on Apple silicon, zero Electron/webviews, zero polling loops while idle. Every new third-party dependency needs a clear reason in the PR.
- Zero Steam hacks: never mutate macOS Steam's `config.vdf` or reverse-engineer its binary AppInfo V42 cache.
- Brand: part of the Lar family. The mark, colours, and app icons follow `lar-brand` (`brand/SPEC.md` and `tools/build.mjs`).
- Safety: never modify, overwrite, or delete a user's real game saves, ROMs, or Steam config files during development or testing. Always test destructive operations in isolated temporary directories.
- This repo is public: nothing secret, no signing material, no personal paths.
- Conventional commits (scopes: `app`, `core`, `runners`, `saves`, `achievements`, `ui`, `ci`, `icon`, `docs`). Never push `main`; the maintainer merges every PR.
