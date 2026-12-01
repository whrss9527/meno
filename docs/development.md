# Developing Meno

[← Back to the README](../README.md) · [简体中文](development.zh-CN.md)

## Development

Building needs Xcode 16 or later (Xcode 26 for Liquid Glass).

### Build and run

```bash
git clone https://github.com/whrss9527/meno.git
cd meno
make run        # builds build/Meno.app and opens it
make install    # copies Meno.app to /Applications
make test       # unit tests
```

`make app` builds a release app bundle in `build/`. Set `UNIVERSAL=1` for an arm64 + x86_64 binary and `SIGN_IDENTITY="Developer ID Application: …"` to sign with your certificate.

The default build is signed ad hoc. macOS ties privacy permissions to the signature, so after rebuilding you may have to remove Meno from *System Settings › Privacy & Security › Accessibility* and add it again. Signing with a real certificate avoids this.

You can also open `Package.swift` in Xcode to edit and debug. When Meno runs outside an app bundle, macOS attributes permissions to Xcode instead of Meno, so use `make run` to try permission-related features.

### Distribution and App Sandbox

Meno ships through Developer ID signing and Apple notarization. There is no Mac App Store edition: preserving the current full feature set is incompatible with a sandboxed build. Apple's [review guidelines §2.4.5](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility) require Mac App Store apps to be sandboxed and use the store for updates; [App Sandbox documentation](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox) describes its restrictions.

The current implementation relies on:

- Reading other apps' Accessibility trees in `MenuBarScanner.swift` and `AX.swift`.
- Posting synthetic clicks and drags to other processes in `EventSynthesizer.swift`.
- Looking up `CGWindowListCreateImage` with `dlsym` in `WindowCapture.swift` to capture off-screen windows. This is an unavailable former public API, not a private symbol.
- Running `tccutil` to reset Accessibility authorization in `PermissionCenter.swift`.
- Writing current-host global preferences and terminating or relaunching other processes in `SpacingController.swift`.
- Replacing its own installed app bundle in `UpdateInstaller.swift`.

These are current implementation dependencies, not a claim that every API listed is categorically private or forbidden in every sandboxed app. A store edition would require a separate reduced product and update path; adding a sandbox entitlement to this target does not preserve Meno's behavior.

### Strict concurrency

The package requires Swift 6 (Xcode 16 or later). `MenoCore` uses Swift 6 language mode; the app and tests retain Swift 5 mode. `scripts/check-concurrency.sh` builds in a fresh temporary directory with complete concurrency checking, so cached builds cannot hide warnings. CI records the core and app warning counts in its job summary.

The core must have zero warnings. The app baseline in `scripts/concurrency-baseline.json` records four existing diagnostics at four source locations, measured with Swift 6.3.3 / Xcode 26.6. Toolchains may report fewer; new locations, additional diagnostics at an existing location, or a larger total fail CI. Fixing warnings can reduce the baseline. When moving source lines, review the diagnostics before updating their recorded locations; do not raise the budget to make a change pass.

### Settings compatibility

`settings.json` writes `schemaVersion: 1`; files without a version use the same schema. Add keys with defaults, keep existing names and types, and avoid repurposing values. A breaking schema needs an explicit migration and a backup before replacement.

When a file has a higher schema version, Settings shows a notice. Meno reads supported values, retains the higher version number, and writes unrecognized keys back, including nested fields and fields attached to records by identity. Records that cannot be decoded remain inert and are retained in their original positions. Editing supported values takes precedence; deleting a recognized record or a name still deletes it. Existing fallback handling for unsupported values in recognized enum fields remains unchanged. Import, export, backups, delayed saves and quit-time flushes all use `MenoSettings.decode(from:)` / `encoded()`; use these entry points rather than encoding the model directly.

### Project layout

```
Sources/MenoCore   Platform-independent logic: models, settings, rules, planning, matching
Sources/Meno       The app: status items, scanning, reveal logic, glass UI, settings
Tests              Unit tests for MenoCore (run on macOS and Linux)
Resources          Info.plist, app icon, localizations
scripts            App bundling, icon generation, localization check
```

### Tests and scripts

- `scripts/check-image-cache.sh` compiles the production artwork cache with a suspended in-memory capture dependency. It checks pruning, obsolete results, re-enabling, the 30-second reuse/retry boundary, renewals that an item change interrupts and artwork a renewal cannot capture, without capturing real windows or changing permissions. CI runs it on macOS 15 and 26.
- `scripts/check-command-checks.sh` compiles the production command watcher with isolated shell fixtures. Ten slow commands verify that pause stops the current owned group and starts none of the remaining commands; replacements and already queued callbacks verify request ownership. The same driver runs with zsh on macOS and sh on Linux. Command cancellation is observed in the existing 20 ms wait loop; the five-second per-command timeout and discarded output remain. Each round has a five-second monotonic budget with a rotating cursor; a command cut short by the remaining round budget is retried with a full slot next round rather than reported as failing. Completed observations expire after 60 continuous seconds, including sleep. Unknown command conditions neither activate a new rule nor alone deactivate an active one; known conditions still short-circuit AND/OR, disabling a rule still ends it immediately, and unknown time resets a pending minimum-duration interval. Legacy boolean Core snapshots retain their original semantics. The production driver also checks ten-command fairness, partial-round admission and the freshness boundary; Core tests cover unknown-state transitions.
- `scripts/check-hiding-lifecycle.sh` runs real status items with the production controllers in a disposable bundle and storage directory. It checks one-click Zen exit, both hiding engines, repeated reveal, a reveal requested during a layout operation, invisible dividers and saved sections across separate processes. `check-moving.sh` also restarts Meno and the helper to verify a saved Visible item stays visible. These checks use isolated fixtures; a real second display still needs device verification.
- The same lifecycle script checks the production Shelf's automatic hiding, pointer and menu holds, Escape, clicks into another Meno window, timer cancellation and failed activation cleanup. `scripts/check-item-activation.sh` runs the production item activator with controlled AX and mouse dependencies to check direct opens, stale elements, replacements in another section, popups that appear late, an app that was already in front, fresh coordinates, missing items, repeated clicks and cancellation without sending events to other apps.
- `scripts/check-hiding-lifecycle.sh toggles` checks synchronous expansion, canceled updates, engine switching and 20 immediate Shelf open/close cycles without relying on another app's icon visibility. The full script includes this phase. Request generations are separate from window-layout generations, so a window move cannot cancel its own growth. The Shelf disables its own fade and the panel's system window animation.
- `scripts/check-single-instance.sh` starts two disposable bundles with the production single-instance arbitration. Both wait at a shared launch barrier, then exactly the lower-PID copy must survive after three seconds, repeated three times. It does not start menu-bar controllers or change user settings. CI runs it on both macOS versions.
- `scripts/check-updating.sh` compiles a test entry point with the production updater and toast UI. Disposable ad hoc bundles and a unique preferences domain verify 0.0.1 → 0.0.2 installation, download cleanup, early-exit rollback and its visible notice, without starting menu-bar controllers or changing Meno settings. CI runs it on main and manual runs. `MENO_UPDATE_URL` can point at loopback release JSON; local archive URLs must use the same origin, and normal installer verification still applies.
- `swift test` runs the MenoCore tests. CI runs them on Linux with Swift 6 as well as on both macOS runners. Linux also checks localizations. Main pushes and all pull requests, including forks, run the checks with read-only permissions and no release credentials. Use `workflow_dispatch` to check a branch before opening a PR. Pushes to other branches do not start a second suite alongside the PR. PRs, main pushes and manual dispatches have separate concurrency groups; a new run replaces only an older run of the same PR or event/ref, so dispatching a branch cannot cancel its required PR checks. Inventory building, reveal counters and divider repair decisions are pure core logic; Accessibility payloads, timers and system effects stay in the app.
- `scripts/check-secure-input.sh` tests waiting and cancellation with real Secure Keyboard Entry, then measures the production window and pointer drag paths on two disposable helper items. It needs Accessibility and a test Mac without another secure-input holder; CI runs it on macOS 15 and 26.
- `scripts/build-ui-fixture.sh <absolute directory>` builds `MenoUIFixture.app` there. It opens the production Quick Open palette with synthetic items and commands, no permissions and disposable storage, so layout, keyboard use, VoiceOver labels and smaller usable areas can be checked without reading or operating other apps' menu bar items.
- `scripts/check-localization.py` lists user-facing strings and checks the translations in `Resources/*.lproj`.
- `scripts/generate-icon.py` renders `Resources/AppIcon.icns` (needs Pillow and numpy).
- `scripts/measure-footprint.sh` measures what the built app costs while idle, as set up and with 20 other apps' items, hover and a rule, and fails above its limits, `scripts/check-hiding.sh` checks with a menu bar item of its own that hiding and showing work, and that a Hidden divider right of the Meno icon is put back on its left, and `scripts/check-moving.sh` that Meno moves an item of its own by its window, to Visible and back. CI runs hiding and moving on macOS 15 and 26 for every checked commit; footprint runs only on main or manual runs. A run started by hand can add another runner, such as a new macOS, with the *runner* input; they need a Mac where Meno has not been set up, and Accessibility for the app that runs them. With `MENO_DIAG=1` in its environment Meno prints its scans and its diagnostic report to standard error, and the report again on `SIGUSR1`.

### Releases

New versions are published by pushing a `v*` tag or by running the *Release* workflow with a version number. The workflow uses the shared release workflow in [Frit](https://github.com/whrss9527/frit): with the Developer ID secrets set (see Frit's [docs/release.md](https://github.com/whrss9527/frit/blob/main/docs/release.md)) it signs, notarizes and staples the app. The notes come from `.github/releases/<tag>.md`.

Periodic catch-up scans on macOS 26 and earlier reuse completed scans only when status-window IDs, owners and bounds are unchanged, for up to two minutes. A full scan then retries temporarily missing AX items even if their windows have not moved. Explicit refreshes still scan, and macOS 27 keeps its existing behavior. Diagnostic scan lines distinguish `mode=full` from `mode=skipped`. The footprint summary includes skipped-check percentage and CPU across surviving processes; background runner activity affects this measurement. Manually dispatch CI with `compare_scans` to measure both disabled and enabled gating, or set `MENO_SCAN_GATE=0` for a local baseline.

CI requires a nonempty release notes file for `VERSION`. The release workflow checks the requested version or tag against `VERSION` before building; a mismatch or missing notes stops publication.

### Shared release archive verification

The release workflow and `frit-ref` pin Frit 0.4.1 to `2291523e16c91afae06868d7c4e188efc36cd70b`. Notarization remains required. Before publication, the final ZIP is re-extracted and checked for all-architecture signatures, validated ticket coverage for each root architecture, and enabled Gatekeeper policy with a notarized Developer ID. Failures keep the original archive; public releases are not overwritten. The existing `dry_run` input builds and verifies the current source without creating tags or releases, even for an already public version. Workflow-only adoption keeps Meno's version and Swift package dependency unchanged.

## App Intents metadata probe

Before adding Shortcuts actions to the SwiftPM app, run the **App Intents metadata probe** workflow. It builds an isolated fixture with Xcode 16.4 and the newest stable Xcode, tries metadata extraction from its ordinary SwiftPM executable, and compares a native Xcode application build of the same source. It also tries explicit SwiftPM constant emission using the selected SDK’s actual compiler protocol contract, preserving that contract and the separate extraction result. The fixture never initializes Meno or accesses its settings or accessibility APIs.

The artifact preserves command exit codes, complete logs, toolchain details and generated metadata. `report.json` distinguishes `swiftpm_metadata`, `swiftpm_explicit_constants_metadata` and `native_metadata`; a successful workflow requires both the native control and explicit-constant SwiftPM path to contain the Intent and AppShortcut. It does not mean the SwiftPM attempt succeeded, prove that every possible SwiftPM configuration is unsupported, or verify real Shortcuts/Spotlight indexing. Keep the production packaging path unchanged until an actual integration passes the complete app and signed-distribution gates.

Verified with Xcode 16.4 and 26.3: ordinary SwiftPM compilation and extraction exit successfully but produce zero constant-value files and no Intent metadata; the native control and explicit-constant SwiftPM build both produce valid metadata. Continue with SwiftPM by enabling constant emission and running metadata extraction with the matching, verified compiler protocol configuration. The fixture result is not a production integration: validate the actual Meno app, universal packaging, localization, signatures and runtime actions before shipping Zen/scene actions.

## App Intents and Shortcuts

Meno 0.13 adds **Set Zen Mode** (Boolean input and current-state output) and **Apply Saved Scene** (saved UUID entity, Boolean success output). In Shortcuts, add an action from Apps → Meno, choose the Boolean or saved scene, and connect the result to the next action. Both actions open the owning Meno app. Enabling Zen and applying scenes require Accessibility; disabling Zen remains available to leave that mode. Deleted scenes, failed layouts, cancellation and unavailable/secondary instances report failure. Renaming a scene preserves its UUID. Scene queries use current in-memory settings, or read saved settings without creating folders or repairing files before app startup.

The production app remains a SwiftPM/AppKit build. `scripts/build-app.sh` emits constants using the selected Xcode 16/26 compiler contract verified in #80, then runs the native metadata processor for each actual Mach-O architecture. Packaging fails on unknown SDK contracts, absent constants, missing required actions/parameters/shortcuts or missing three-language phrase resources. Validated metadata is copied into the actual app before signing. `build/app-intents/` retains extraction logs and per-architecture reports; no fixture metadata is substituted. Ordinary `swift build` alone does not assemble an indexed app.

Core regressions hold operations across suspension to check readiness, owner handoff, cancellation, scene deletion/editing, rename identity, failed moves and awaited completion. CI additionally checks the actual packaged metadata and existing native menu-bar/update behavior. Shortcuts/Spotlight indexing and actions against a person's saved scenes require a real session: launch the installed signed app, add both actions, run each, rename/delete the selected scene and verify the result/error. Package metadata and simulated lifecycle tests do not by themselves prove system indexing.

Manual installation uses `Meno.dmg`. The release workflow sets `dmg-archive: build/Meno.zip`, creates the DMG from the notarized ZIP, signs and notarizes it separately, and verifies that both contain the same app. In-app updates continue to download `Meno.zip`.
