# Contributing to Pesty

Thanks for your interest. Pesty is a small, native macOS app with no third-party dependencies, so it's easy to get into.

## Prerequisites

- macOS 14 (Sonoma) or later
- Xcode 26.3+ / Swift 6 toolchain

## Build and run

```bash
git clone https://github.com/momenbasel/pesty.git
cd pesty
swift build          # compile
swift run            # run in place
swift run Pesty --demo   # run with sample clips and the strip open (for UI work)
```

To build a distributable bundle:

```bash
VERSION=1.0.0 BUILD=1 ./scripts/build_app.sh
open packaging/Pesty.app
```

## Architecture

- `ClipboardMonitor` polls `NSPasteboard` and turns new contents into `ClipItem`s.
- `ClipboardStore` is the single `@Observable` source of truth (history + pinboards + selection + search) and uses SwiftData for local persistence in `library.sqlite`. A new library imports local `store.json` once and removes the unchanged source after verifying the saved snapshot. Back up the JSON before upgrading if you need to downgrade. Previous iCloud Drive users import the shared library and referenced images once, leaving the shared files intact. Local-only entries in an existing database are retained. CloudKit sync requires the signed container entitlement. Sync metadata lives in SQLite. Images remain separate files.
- `AppController` wires the global hotkey, the menu-bar item, the sliding panel, and the paste flow.
- `BarWindowController` is a borderless `NSPanel` that slides up from the bottom; it hosts `BarView`.
- `PasteService` writes a clip back to the pasteboard and synthesizes `⌘V` into the previously-active app.

## Guidelines

- Keep it dependency-free. Prefer system frameworks (AppKit, SwiftUI, Carbon, ServiceManagement).
- Match the existing style. Small, focused changes; no unrelated refactors in the same PR.
- Test on both Apple Silicon and Intel where it matters (the release is universal).
- UI changes: include a before/after screenshot of the strip. If the change has no visual delta (refactor, accessibility labels, focus order), say so in the PR description instead.

## Pull requests

1. Fork and branch from `main`.
2. Make your change; ensure `swift build` is clean (no warnings).
3. Open a PR with a clear description and, for UI changes, before/after screenshots of the strip.

## Good first issues

- Large preview pane for the selected clip
- Drag-and-drop out of a card
- Resize handle on the strip (Paste-style)
- Richer renderers (RTF, link previews with favicons)

## Code of conduct

Be kind. We follow the [Contributor Covenant](https://www.contributor-covenant.org/).
