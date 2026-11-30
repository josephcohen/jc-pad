# JC Pad

Joe's copy of Eddie's EC Pad, with its own backend and a self-driving feedback loop (see `NOTES.md`, `docs/backend-api.md` and `selfdrive/PLAYBOOK.md`).

A quiet Markdown writing app. Notes are plain `.md` files in a folder on disk; folders are subfolders. The native app is one drawer (folders + recent notes) and the note; the web app keeps three panes. Two front ends share one library folder: a local web app and a native macOS + iOS app.

```sh
pnpm install && pnpm dev   # web app on http://localhost:3715
```

Web environment (`.env.local`, see `.env.example`):

- `APP_PASSWORD`: shared password for the login gate (unset = gate disabled, with a startup warning)
- `LIBRARY_DIR`: library folder, default `~/Documents/Writing` (created and seeded on first run)

Native app (SwiftUI, needs Xcode 27 + XcodeGen). On first launch the Mac app asks for the library folder; the iPhone app can use a folder in iCloud Drive:

```sh
cd apple && xcodegen generate && open ECPad.xcodeproj
xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -derivedDataPath build build
xcodebuild -project ECPad.xcodeproj -scheme ECPad -destination 'platform=macOS,arch=arm64' -derivedDataPath build test
```

Redesigning? Start with `DESIGN.md`. Web tokens live in `src/styles/theme.css`; native tokens live in `apple/ECPad/Theme/Theme.swift`.

One-time import of an older Markdown XL library into `~/Documents/Writing/Imported/` (read-only on the source; refuses to overwrite):

```sh
python3 apple/tools/import_legacy_library.py --dry-run   # convert + verify only
python3 apple/tools/import_legacy_library.py             # convert, verify, move into place
```
