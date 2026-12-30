# Testing hyprMac

The tiler's input is the live desktop and its output is other apps' windows, so it's hard to test directly. Most of hyprMac runs without a desktop. The part that can't is tested by an end-to-end harness on a real Mac.

```
                  real Mac, needs Accessibility, minutes
            ┌───────────────────────────────────────────┐
            │ E2E: hyprmac-e2e + fixture app            │
            ├───────────────────────────────────────────┤
            │ install scripts in a fake HOME            │
            ├───────────────────────────────────────────┤
            │ Swift + FakeAX simulated desktop          │
            ├───────────────────────────────────────────┤
            │ property tests: 10,000 random steps       │
            ├───────────────────────────────────────────┤
            │ C++ unit tests (doctest)                  │
            └───────────────────────────────────────────┘
                  no permissions, seconds
```

`make test` runs the bottom four layers. CI (`.github/workflows/ci.yml`) runs `make test` and `make test-asan` on every PR that changes more than docs; the e2e layer never runs there. None of them needs a permission or touches the real system.

## 1. C++ core (doctest)
`make core-test` runs `core/tests/*` with [doctest](https://github.com/doctest/doctest), vendored in the repo. It covers the layout tree, BSP geometry, geometry helpers, the engine (reconcile, ghost slots, multiple Spaces), the workspace model, the C API, and config validation and the Lua loader.

The Lua loader tests check:
- syntax and runtime errors report the file and line;
- NaN and out-of-range values;
- unknown keys, with "did you mean" hints;
- binary chunks and files over 256 KB;
- infinite loops, including ones hidden behind `pcall` or `__close`;
- memory bombs (the 8 MB cap);
- attempts to reach `io`, `os`, `require`, `load` or `debug`.

`make test-asan` runs the same tests under AddressSanitizer and UBSan.

## 2. Property tests
`core/tests/property_tests.cpp` builds a simulated world of windows on three Spaces and mutates it for 10,000 steps. It opens and closes windows, changes their state (minimized, hidden, fullscreen, floating), moves them between Spaces, adds minimum-size hints and switches configs.

After each step it checks that the tree's invariants hold, the tiled leaves match the world's tiled windows, plan revisions only increase, the plan matches the layout, and tile and gap areas add up to the usable area. A second test runs the same walk through the C API and checks for leaked nodes.

## 3. Swift and FakeAX
`make swift-test` runs the Swift Testing suites in `macos/Tests/`. The platform layer only talks to macOS through protocols (`AXBackend`, `SpaceProvider`, `DisplayProvider`, …). `HyprPlatform/Fakes/FakeDesktop.swift` implements them as an in-memory desktop.

Fake windows can have the quirks hyprMac has to survive:
- `minSize`, and `exposesMinSize` for the rare app that reports it;
- `clampToDisplay`, for apps that need size → position → size;
- `notReadyCalls`, where the first K Accessibility calls fail;
- `closesOnWrite`, a window that disappears mid-write;
- `snapsBack`, an app that reverts its own size;
- `titlebarRegions`, tabs and buttons under the titlebar that the drag trick must avoid.

**Coordinator tests** (`macos/Tests/HyprKitTests/`) run the real coordinator and C++ engine against the same fake desktop. They cover exact layouts and reflow, ghosts returning to their rectangle, per-Space trees and two displays, min-size relayout, floating after 3 fights, echo filtering, a hung app not blocking another, every throw result, Stage Manager, Rectangle, lost permission, config reload, and re-entrancy.

## 4. Install scripts in a sandbox
`make scripts-test` runs `scripts/tests/run.sh`. Each scenario gets a fresh fake `HOME` and a fake `hyprMac.app`. Every system command goes through a variable (`DEFAULTS`, `LAUNCHCTL`, `TCCUTIL`, `LSREGISTER`, …), and the tests point each one at a shim in `scripts/tests/shims/`. Scenarios run in parallel, one per core (`JOBS=1 make scripts-test` runs them one at a time).

A guard (`HYPR_SANDBOX=1`) refuses to run if any command points at a real system path, or if `HOME` is the real home.

The scenarios cover a clean install and uninstall with zero snapshot diff, upgrades (preserving older manifests and printing a note if they predate the new steps), a failure injected via `HYPR_FAIL_AT` at **every** install step (including `press_and_hold` and `keybindings`, each must roll back), ⌥1–⌥9 (`118–126`) bindings (adding absent ones, backing up and replacing non-matching ones, leaving matching ones alone, and preserving unrelated shortcut changes on uninstall), `ApplePressAndHoldEnabled` (absent, `true`, int, `false`), `DefaultKeyBinding.dict` (create, XML/OpenStep merge, symlink/unparseable skip, custom bindings preserved), `hyprMac.lock` cleanup, pre-existing `launchd` disabled override and preloaded LaunchAgent restore, pre-existing config and app data, Stage Manager on and off, notification settings, dry runs, uninstalling from inside the bundle, `verify-rollback` catching a deliberate change, and the opt-in signing identity (`make sign-identity`, with shimmed `security`, `codesign` and `openssl`, never the real keychain). `scripts/tests/release.sh` covers the release-notes and Homebrew cask helpers.

### macOS VM on Linux
`compose.macos.yml` runs macOS 15 in a VM ([dockur/macos](https://github.com/dockur/macos), needs KVM). Apple's license only allows macOS on Apple hardware.

One-time setup:
1. `docker compose -f compose.macos.yml up -d`, then open http://127.0.0.1:8006.
2. In Disk Utility, erase the largest "Apple Inc. VirtIO Block Media" disk as APFS. Then choose Reinstall macOS and create a user.
3. In the VM, turn on System Settings → General → Sharing → Remote Login, and run `xcode-select --install`.

Run the tests from the repo root on Linux (`USER_IN_VM` is the user you created):

```sh
rsync -a --delete --exclude .git --filter=':- .gitignore' -e 'ssh -p 2222' ./ USER_IN_VM@127.0.0.1:hyprMac/
ssh -p 2222 USER_IN_VM@127.0.0.1 'cd hyprMac && make test'
```

The VM is an Intel Mac, so scenarios 41 and 42 fail there: the curl installer refuses Intel. CI on Apple silicon stays the reference.

## 5. End-to-end on a real Mac
Two extra executables are built with the app:
- **`hyprmac-fixture`** is a small scriptable AppKit app. Flags control its windows: count, minimum size, non-resizable, native tabs, sheets, panels, dialogs, snapping back, slow resizes, late opening, hanging, fullscreen and titlebar style (`--titlebar standard|transparent|tabs|toolbar|hidden`). It reads commands on stdin (`open`, `close i`, `minimize i`, `fullscreen i`, `hide`, `focus i`, `quit`) and reports each action as JSON lines.
- **`hyprmac-e2e`** launches the real `hyprMac.app` and a fixture for each scenario. It reads the real frames through Accessibility, checks them against `CGWindowList`, and compares them with a **geometry oracle**: an independent Swift dwindle implementation that shares no code with the C++ engine. Frames must match within ±1 pt after 300 ms of stillness.

### Event log contract
The harness launches `hyprMac.app/Contents/MacOS/hyprMac --config <file> --event-log <file>`. The app appends one JSON object per line:

| Event | When |
|---|---|
| `started` | at launch |
| `config_loaded` / `config_error` | after every config load, including reloads |
| `paused` | with `reason` `stage_manager`, `accessibility` or `user` |
| `plan_applied` | each layout written (`space`, `revision`, `count`) |
| `missing_space` | ⌥N for a Desktop that doesn't exist |
| `focus_direction`, `move_direction`, `center_window`, `toggle_float`, `toggle_fullscreen`, `rotate_split`, `resize_step`, `toggle_zoom`, `move_display` | the matching action ran |
| `throw` | each ⌥⇧N attempt, with `result` (`moved`, `alreadyThere`, `noSuchSpace`, `refusedFullscreen`, `noGrabPoint`, `timedOut`, `transitionInFlight`, `failed`, `noFocusedWindow`) |
| `separate_spaces_off` | 2+ displays while "Displays have separate Spaces" is off (once per run) |
| `floated` | with `reason` `fights` or `small` |
| `stopped` | clean shutdown |

`SIGHUP` reloads the config. A bad config logs `config_error` and the app keeps running. `SIGTERM` and `SIGINT` quit with status 0.

### Scenarios
```
tile-1 tile-2 tile-3 tile-5 tile-8         exact layouts against the oracle
close-reflow reopen                        closing and reopening reflows
min-size min-size-accommodate min-size-unsatisfiable
non-resizable-floats float-small           size constraints
sheet-ignored panel-ignored dialog-ignored tabs-dedupe
minimize-restore hide-restore fullscreen-restore
hung-app-isolation snap-back-no-loop late-window
user-resize                                a real drag on an edge (+200, then −150)
throw-to-space-2 throw-held-modifiers
throw-titlebar-variants                    transparent, tabbed and toolbar titlebars
throw-no-space throw-already-there
throw-rapid                                two throws 150 ms apart
missing-space-notice
display-cache                              needs 2+ displays (manual)
config-reload bad-config-survives
custom-keys                                toggle_float = ctrl+alt+t
focus-left-right move-swap center-window
fullscreen-hotkey rotate-split
pause-hotkey                               a dragged window stays put while paused
resize-zoom                                bound resize and zoom keys
throw-and-back
throw-no-titlebar                          nothing to grab: the Dock carry
move-desktop                               needs macOS 27, 3+ Desktops, 1 display
window-switcher
focus-across-displays                      needs 2+ displays
```

Each scenario's config ignores the frontmost app at start, so the terminal running the tests is never tiled. Every Space-switching scenario returns to its starting Desktop in a `defer`, and the whole run does too.

`hyprmac-e2e --list` prints them with a one-line description.

### Checks that need no permissions
```sh
make swift-build
BIN=$(swift build --package-path macos -c release -Xlinker -L$PWD/build/release --show-bin-path)
$BIN/hyprmac-e2e --oracle-selftest    # oracle vs hand-computed layouts: 47/47
$BIN/hyprmac-e2e --fixture-selftest   # fixture windows, commands, titlebar variants: 21/21
```

### E2E runbook
The full run moves real windows and posts real keystrokes, so leave the Mac alone for a few minutes.

1. **Check the preconditions.**
   - Stage Manager is off for real. `defaults read com.apple.WindowManager GloballyEnabled` must print `0`. The install writes it, but macOS keeps Stage Manager running until you toggle it in Control Center or log out. Check Control Center yourself. The harness exits 2 otherwise.
   - ⌥1–⌥9 are bound to "Switch to Desktop N".
   - At least 2 Desktops exist. With fewer, the throw scenarios are skipped. With 3 or more, `throw-rapid` throws to Desktop 3.
   - The terminal has Accessibility. The app inherits it. Without it, the harness prints instructions and exits 2.
2. **Quit the installed hyprMac.** The harness refuses to run while another `dev.codesmith28.hyprmac` is running.
3. **Quit other window managers** such as Rectangle. The harness warns about them.
4. **Save your work.** By default the harness hides every other app so only fixture windows get tiled, and it unhides them at the end. Ctrl-C restores them too. `--no-hide-others` skips this, but then your own windows get tiled and layout checks may fail.
5. **Run it:**
   ```sh
   make test-e2e E2E_ARGS="--keep-going"
   ```
   - One scenario: `--scenario tile-2`. Several: `--scenario a b` or `--scenario a,b`.
   - Stop at the first failure: leave out `--keep-going`.
   - Time limit per scenario: `--timeout S` (default 60).
6. **Read the results.** Output is TAP, ending in `# summary:`. Exit 0 means everything passed or was skipped, 1 means a scenario failed, and 2 means a preflight failure. Each scenario's files are in `$TMPDIR/hyprmac-e2e-<pid>/<scenario>/`: the config, `events.jsonl`, `hyprmac.out.log`, and the fixture's stderr. A failed layout prints an expected-versus-actual table.
7. **Afterwards**, the harness returns to your starting Desktop and re-activates the app that was in front. Start the installed hyprMac again if you want it back.

Known caveats:
- `hung-app-isolation` is sometimes a few tens of ms over its 500 ms limit.
- `minimize-restore` is skipped if macOS won't minimize the fixture. That happened with Stage Manager on.
- `tile-8`'s smallest tile is about 85 × 50 pt on a 1512 × 982 screen, close to AppKit's minimum window size. The scenario prints a note when that matters.

## v0.3.6 manual checklist
Only a real Mac can check these. Run `make test` and `make test-e2e E2E_ARGS="--keep-going"` first.

1. Throw with ⌥⇧2: an ordinary window, Zen Browser (no titlebar), Chrome. The cursor doesn't move.
2. ⌃⌥⇧N on a middle Desktop of 5, both directions. Windows and layouts follow. Check the numbers in Mission Control.
3. With two displays: the Desktop numbers, ⌥⇧N to the other display, focus and move across displays.
4. Fresh install: Desktops are created once (macOS 27 and, if you can, older). Update: none are added.
5. `hyprmac --update` when current, and from 0.3.5: the app restarts and permissions behave as described.
6. Turn Accessibility off while running: the menu says so. Turn it on: tiling resumes.
7. Pause, drag windows, turn Stage Manager on and off: nothing moves while paused.
8. `hyprmac --doctor` with the app running and quit; **Copy Diagnostics**.
9. Save `init.lua` from your editor, and through a symlink: it reloads.
10. Zoom a tile and drag it: it snaps back. Leave fullscreen: nothing gets floated.
11. Uninstall, then `make verify-rollback`.

## v0.3.7 manual checklist
Only a real Mac can check these. Run `make test` and `make test-e2e E2E_ARGS="--keep-going"` first.

1. Tap ⌥Tab: it goes to the previous window, also on another Desktop. Tap again: back.
2. Hold ⌥: Tab, ⇧Tab, desktop letters, 1–9, arrows, Home/End. Release, Return and Space switch.
3. Esc and a click outside cancel. Focus doesn't change.
4. Click a window and a Desktop card. Pick an empty Desktop.
5. A fullscreen Space, more than 6 Desktops (two rows), and a second display.
6. While tiling is paused, and with an app in `rules.ignore`.
7. Turn a "Switch to Desktop N" shortcut off and pick that Desktop.
8. With a password field focused (Secure Input), open the switcher: no key gets stuck.
9. An older config that uses `alt+tab` still loads, with no switcher.
10. No Screen Recording or Input Monitoring prompt appears.
11. Minimize a window and hide an app (⌘H): both are dimmed at the bottom of their card. Pick each, also from another Desktop: it comes back.
12. Desktops with 0, 1 and 5 windows: the cards get wider, are equally high, and nothing is cut off.
13. Tile Ghostty beside another app. Open a tab (⌘T), switch tabs, close tabs, drag a tab out: only the last one changes the layout. Then open, switch and close tabs in fullscreen: it returns to the same tile.
14. ⌥⇧/: the cheatsheet has two columns and fits the screen.

## v0.3.8 manual checklist
Only a real Mac can check these. Run `make test` first.

1. Three tiles, one left and two right. Drag the bottom-right window by its titlebar to the top of the left tile: it takes the top half there, and the top-right window grows to full height. Repeat on the bottom half, then near the left and right sides: the tiles end up side by side.
2. Two tiles side by side: drag one onto the other. Near the far side they trade places; near the top or bottom they stack.
3. Drop a window on its own tile or in a gap: it snaps back.
4. Repeat 1 with a fast flick, and with Chrome, Ghostty and an Electron app.
5. Drag a tiled window to a second display: it splits the tile under the cursor there. Drag a floating window over tiles: nothing changes.
6. While dragging, the highlight follows the cursor, matches where the window lands, and is gone after the drop. Check it on a second display too.
7. No highlight while resizing by an edge, selecting text across tiles, or paused.
8. Hold a window and switch Desktops with ⌥N: the highlight disappears and the window is tiled on the new Desktop.
9. Drag a tile somewhere else, then put the cursor on another tile and press ⌘N: the tile under the cursor splits. With the cursor in the menu bar, the newest tile splits.
10. ⌥Tab, then open and close a few windows and press it again each time: the overlay gets bigger and smaller, and nothing is cut off with many windows.
11. Close a Chrome, a Teams and a LocalSend window on Desktop 2, go to Desktop 1 and press ⌥Tab twice: none of them is listed. Windows still open on Desktop 2 are, also one you threw or dragged there.
12. Minimize one window, then six or more on one Desktop: the card doesn't get wider, the icons wrap into rows, every card gets taller, and ↓ ↑ reach each row.
