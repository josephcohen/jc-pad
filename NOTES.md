# NOTES

Decisions and what the owner still provides. Newest sections at the bottom. The self-driving
agent reads this file at the start of every wake.

## Origin

- JC Pad started on 2026-12-01 as a copy of Eddie's EC Pad (eddieinfinitemachine/ec-pad at
  1c1621b, his build 195) with a fresh history. `tasks/todo.md`, `tasks/lessons.md` and
  `DESIGN.md` are Eddie's and still describe the app accurately; read them before UI work.
- Kept from EC Pad: target, scheme and module names (`ECPad`), file names, UserDefaults keys
  (`ecpad.*`). Renamed: bundle IDs (`com.jmc.jcpad`, `.tests`, `.phonetests`, `.phoneuitests`),
  team `R85U92Y3T5` (Panther's), display name "JC Pad", iCloud container
  `iCloud.com.jmc.jcpad`, UTTypes `com.jmc.jcpad.note` / `.project`, Keychain services.
- Build numbers restart at 1 (`CURRENT_PROJECT_VERSION` in `apple/project.yml` is the last
  shipped build; the changelog's newest entry is the next one).

## Backend

- One Supabase project in the owner's personal account. Contract: `docs/backend-api.md`.
  No sign-in: an app key (in iCloud Keychain on the owner's devices) gates the `pos` function,
  and a separate runner token gates the queue. Only their SHA-256 hashes are in the database.
- The app still calls the backend "Personal OS" in places; that is Eddie's name for his own
  server, kept to keep the diff small.
- Eddie's other Personal OS features (dating journal export, people and activities, open-loop
  sends, therapy notes sync) are switched off for JC Pad.

## Self-driving loop

- Same design as Panther (github.com/josephcohen/panther, `selfdrive/README.md`).
  Procedure: `selfdrive/PLAYBOOK.md`. Pipeline: `.github/workflows/ship.yml`.
- Eddie's version of the loop depended on a `SelfDriveKit` package and a server on his own
  network. `apple/Packages/SelfDriveKit` is a rewrite with the same API against JC Pad's backend.
- The changelog is `selfdrive/Changelog.json` (bundled in the app; `"items"` per build).
  `selfdrive/check-changelog.sh` is the gate in CI.

## Owner setup (once)

1. **Supabase.** Create a project in the personal account (not the Infinite Machine org).
   Note its ref, URL and publishable key. Follow `supabase/README.md` to make the app key and
   the runner token and add the two hash migrations.
2. **Fill in the placeholders** (or tell Claude the ref and publishable key; neither is secret):
   `apple/ECPad/Config/Release.xcconfig` (`JCPAD_API_BASE`) and the defaults in
   `selfdrive/queue.sh`.
3. **Apple.** In the developer portal, register the App ID `com.jmc.jcpad` with iCloud
   (iCloud Documents, container `iCloud.com.jmc.jcpad`). In App Store Connect, create the app
   record for `com.jmc.jcpad` on iOS and macOS. The App Store name must be unique; if
   "JC Pad" is taken, the store listing can use a longer name.
4. **GitHub, josephcohen/jc-pad → Settings → Secrets and variables → Actions.** Secrets:
   `ASC_KEY_P8`, `ASC_KEY_ID`, `ASC_ISSUER_ID` (Panther's App Store Connect key works),
   `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`. Variables: `SUPABASE_REF`, and
   `SHIP_ENABLED=true` once a test-only run is green.
5. **Cloud environment for the agent.** Add `JCPAD_RUNNER_TOKEN`, and allow
   `<ref>.supabase.co` in the network policy. Then a scheduled task every two hours,
   08:00 to 22:00 New York time: "Work the feedback queue by selfdrive/PLAYBOOK.md."
6. **On each device**, after installing from TestFlight: Settings → Personal OS → paste the
   app key → Save Key → Test Connection. iCloud Keychain carries the key to the other devices.

## Toolchain

- Eddie builds with Xcode 27. The app targets iOS 26 / macOS 26, and one feature, the markup bar
  for PDFs and pictures (PaperKit shapes: `MarkupPaper`, `MarkupPaperSession`,
  `PaperAnnotatorView`, `MacMarkupView`), uses iOS 27 / macOS 27 APIs. GitHub's macOS runners
  only have Xcode 26.x, so that code is behind the Swift condition `SDK27`, which
  `apple/project.yml` sets only when the SDK is 27. Without it, documents open in the Pencil
  annotator (what iOS 26 devices get anyway) and the Mac has no Mark Up button. CI switches to
  an `Xcode_27*.app` automatically once the runner image has one.
- CI's runner is macOS 26; Eddie developed on macOS 27. Six Mac tests that measure macOS 27
  layout skip below 27 (sidebar glass pixels, footer vs scroller width, PDF swap position,
  the project rail beside a wide table (two tests), system sidebar row sizes). On a macOS 26
  Mac those layouts are unverified; report anything off through feedback.
- CI's Mac is shared and virtualized: the same suite took 14 to 20 minutes on different runs,
  and tests that wait on timing failed on slow runs only. CI runs tests with
  `-retry-tests-on-failure -test-iterations 3` (a test passes if one of three tries passes; a
  real bug fails all three) and `JCPAD_PERF_SCALE=2`, which doubles every absolute timing
  ceiling in the tests. On a Mac on a desk neither applies.
- The iPhone test targets (`ECPadPhoneTests`, scheme `ECPadPhoneUITests`) are not run in CI.
  Their markup bar tests are behind `SDK27` too.

## Verified

- 2026-12-01, Ship run 46561497280 (test-only, `SHIP_ENABLED` off): backend tests (pgTAP and
  both functions), SelfDriveKit (54 tests), the Mac app tests (2355 run, 11 skipped, 0 failures,
  no compiler warnings) and the iPhone build, all with Xcode 26.6 on macos-26.
- Not yet: archive, signing and TestFlight upload (they need the owner setup above), the iCloud
  entitlement surviving distribution signing, and the hosted backend.
