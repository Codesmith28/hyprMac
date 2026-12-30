# hyprMac checkpoint: resume here

> Read this first when you pick the project up again.
> Update it at each milestone: releases, merges, real-Mac runs.
> Last updated: 2026-12-25.

## Goal
A Hyprland-style BSP tiler for macOS that uses **native** Spaces:
- automatic tiling with gaps;
- ⌥1–9 switch Spaces with macOS's own shortcuts (hyprMac only listens);
- ⌥⇧1–9 throw the focused window (the Dock carries it; titlebar drag as fallback);
- ⌃⌥⇧1–9 move the current Desktop to position N (macOS 27+);
- fullscreen, minimized and hidden windows keep their tile and return to it;
- each display is tiled independently.

`make install` and `make uninstall` must restore the **exact** pre-install state. `make verify-rollback` proves it.

## Decisions (agreed with the user; don't re-ask)

| Topic | Decision |
|---|---|
| Throwing (⌥⇧N) | Changed 2026-12-25 at the user's request for a more reliable, SIP-safe mechanism: the Dock carries the window (`CoreDockSendDragWindowMessage`), titlebar drag as fallback. No SIP change, no injection |
| ⌥N | Native symbolic hotkeys stay. Install sets all 9 (⌥1–⌥9, ids 118–126), backing up and replacing non-matching bindings and leaving matching ones alone. Uninstall restores the exact prior dicts (or deletes ones that didn't exist) |
| Special chars | Install sets `ApplePressAndHoldEnabled` to false and maps `~a`–`~z`, `~A`–`~Z`, `~0`–`~9` to `"noop:"` in `~/Library/KeyBindings/DefaultKeyBinding.dict` (Cocoa/AppKit only; keeps Option+Left/Right/Delete; skips symlinks/unparseable files). Does not touch keyboard layouts, `mru-spaces`, or `spans-displays`. Uninstall restores or deletes both |
| Stage Manager | Install records the value and sets it off. Uninstall restores the recorded value. The user turned it off by hand on 2026-10-31, so the recorded original is OFF. The pref write doesn't apply live: toggle it in Control Center or log out |
| Signing | Ad-hoc by default. Install and upgrade both reset the Accessibility entry (`tccutil reset`), since the cdhash changes each build. Opt-in stable identity: `make sign-identity` (see [limitations](LIMITATIONS.md#accessibility-permission-resets-on-reinstall)) |
| Insertion | Dwindle: split the tile under the cursor (since v0.3.8; else the focused or newest one) along its longer side; the new window goes second |
| Login | LaunchAgent `~/Library/LaunchAgents/dev.codesmith28.hyprmac.plist` |
| Rectangle | Warn once, never touch it |
| Stack | C++20 core (`core/`), Swift/AppKit shell (`macos/`), vendored Lua 5.4.7, GNU make. Command Line Tools only, no Xcode |

## Build and test (always through make)
- `make test`: core doctest, `swift test` and the sandboxed install tests. No permissions needed. **Never run plain `swift test`**; `mk/swift.mk` passes the Swift Testing plugin paths.
- `make test-asan`, `make app` (→ `build/hyprMac.app`).
- CI (`.github/workflows/ci.yml`) runs `make test` and `make test-asan` on every PR that changes more than docs. Merging a `release/vX.Y.Z` PR makes `release.yml` check the branch, `Info.plist` and `CHANGELOG.md` agree, tag the merge `vX.Y.Z`, build, zip with `ditto` and publish a GitHub release with the CHANGELOG section as notes; `pr-body.yml` puts the same section in the release PR body. A `v*` tag push does the same build+release, and the workflow can be dispatched with an existing tag to re-publish one (the recovery path when the macOS runner is never acquired). `release-audit.yml` checks weekly that the newest CHANGELOG version is tagged, released and `releases/latest`. Homebrew cask template: `packaging/homebrew/`.
- `make install [DRY_RUN=1]`, `make uninstall`, `make verify-rollback`.
- `make test-e2e E2E_ARGS="--keep-going"` is the real-Mac run. It posts real keys and switches Spaces, so run it only with the user watching. The runbook is in `docs/TESTING.md`.

## Status (as of 2026-12-25)
v0.3.7 adds the ⌥Tab window switcher, keeps native tabs in their tile and removes ⇧-drop. `make test` and the changed features were checked on a Mac on 2026-12-25; the e2e suite was not run.

v0.3.6 (Desktop moves, Dock carry, focus across displays, safer updates, audit fixes) is merged and tagged, but its release was never published because no macOS runner was available. v0.3.7 contains all of it.

Real-Mac history: the latest recorded e2e run (2026-10-31) was 32 passed, 2 failed, 1 skipped of 35. The open items below were last seen then.

### Open items
- **`hung-app-isolation`** is flaky. SIGHUP → `config_loaded` takes 517–546 ms against a 500 ms limit. Raise the limit to 750 ms, or load config off the coordinator queue.
- **`fullscreen-restore`**: window A1 got floated for "fights" when leaving fullscreen. v0.3.6 changes fight counting; re-run to confirm.
- **Known gap:** re-tiling with ⌥⇧F inserts at the most recently inserted leaf, not the focused leaf. Fixing it needs an engine and C API change.
- **Known gap:** the source Space can't be resized while hidden, so it retiles when next shown.

### Release steps
1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `macos/Resources/Info.plist` and add the CHANGELOG section (template: `.github/CHANGELOG_TEMPLATE.md`).
2. `make test` and `make test-asan`. On a real Mac, `make test-e2e` and a manual ⌥⇧2 throw.
3. Open a `release/vX.Y.Z` PR from a branch cut off `main`; merging it tags the merge commit and publishes the release from the CHANGELOG section (the PR body gets the same section). No manual tag. If the macOS runner is never acquired, the tag exists but the release does not: run **Actions ▸ Release ▸ Run workflow** with that tag, or wait for `Release audit` to flag it.
4. Optional: update your Homebrew tap (`packaging/homebrew/README.md`).

### Deferred findings (list as known gaps)
- **Rollback review:** H3 (the snapshot is too narrow, so collateral changes to other keys go undetected), H4 (the sandbox guard can be bypassed; tests only), M5 (TCC reset is lossy, and a BTM disabled override persists), M6 (an already-running app isn't detected), L1–L8. C1, H1, H2, M2 (preloaded LaunchAgent and `launchd` override are now recorded and restored), M4, M7 (an edited config now goes to the Trash), M8 and M9 are fixed. M3 (an interrupted install is now undone and started over) is fixed in v0.3.6, not yet run.
- **Live review:** #8 (Carbon can't detect ⌥⇧N clashes), #9 (NSScreen read off main), #11 (thread leak per restart, executor queue pruning). #1–7, #10 and #11 are mostly fixed.
- **Performance:** dwindle insertion of N windows arriving at once is O(n²) (1.3 ms for 200). Doesn't matter in practice.

## Working notes
- Each workstream owns disjoint paths. The frozen C API is `core/include/hypr/hypr_core.h`.
- Work happens on `feat/*` or `fix/*` branches, merged with `--no-ff` after `make test`.
- Only one run of the real e2e suite at a time. It stops the installed hyprMac (`launchctl kill`) while it runs.
