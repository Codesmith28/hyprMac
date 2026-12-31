# Changelog

All notable changes to hyprMac will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

---

## [0.3.9] - 2026-12-30

### 🐛 Fixed
- 🎯 **Focus after a Throw**: A window moved with `⌥⇧1–9` keeps focus when the target Desktop already has windows. A second press right after moves the same window, not the one that was there.

---

## [0.3.8] - 2026-12-27

### 🚀 Added
- 🎯 **Drop Preview**: While you drag a tile, a highlight shows where it will land.

### 🔄 Changed
- 🖱️ **Drag to Move**: Dropping a window on another tile now splits that tile, like Hyprland, instead of swapping. The side nearest the cursor (left, right, top or bottom) decides the half. `⌥⇧⌘H/J/K/L` still swaps.
- 🪟 **New Windows**: A new window splits the tile under the mouse cursor, instead of always the newest one, so windows no longer pile up in one corner.
- 📐 **Switcher Size**: The `⌥Tab` overlay grows and shrinks with the number of open windows.
- 🗄️ **Minimized Windows**: In the `⌥Tab` overlay they take about half the width and wrap into rows. They make the overlay taller, not wider.

### 🐛 Fixed
- 👻 **Phantom Windows**: `⌥Tab` no longer lists windows that were already closed, also of apps that keep running and only hide them (Teams, LocalSend).

---

## [0.3.7] - 2026-12-25

### 🚀 Added
- 🪟 **Window Switcher**: `⌥Tab` (`keys.window_switcher`) shows every Desktop and its windows, minimized and hidden ones too; let go to switch, or tap to go to the previous window.

### 🐛 Fixed
- 🗂️ **Native Tabs**: Opening, switching or closing a tab (Ghostty, Finder, Terminal) keeps the window's tile, also in fullscreen. It no longer moves to another place.

### 🔄 Changed
- ⌨️ **Cheatsheet**: The shortcuts are in two columns, so they fit on small screens.

### 🗑️ Removed
- ↔️ **⇧-Drop**: Dropping a window on another tile always swaps the two. Use `⌥⇧R` to flip a split.

---

## [0.3.6] - 2026-12-25

### 🚀 Added
- ↕️ **Move a Desktop**: `⌃⌥⇧1–9` (`keys.move_desktop`) moves the current Desktop to that position (macOS 27 or later).
- 🖥️ **Across Displays**: Focus and move shortcuts continue to the neighbouring display.
- 🩺 **`hyprmac --doctor`**: Prints a diagnostics report; the menu's **Copy Diagnostics** copies it. `--version` and `--check-config` work too.
- 📋 **Menu Details**: Shows why tiling is paused and how the focused window is managed, plus **Forget Saved Window States**.

### 🔄 Changed
- 🚚 **Throwing**: The Dock carries the window, with the titlebar drag as fallback, so windows without a titlebar can be thrown.
- 🔢 **Desktop Numbers**: Numbered across all displays, like macOS's own shortcuts.
- 📦 **Updates**: The new copy is checked before the old one is replaced, and an up-to-date install is left alone.
- 🧰 **Make Targets**: Fewer commands; `make sign-identity REMOVE=1` replaces `sign-identity-remove`.
- 🖱️ **Desktop Setup**: Desktops are created on a fresh install only, and the helper now looks where macOS 27 keeps Mission Control.
- 🍎 **Prebuilt App**: Apple silicon only.
- 🔲 **Menu Bar Icon**: Larger, to match the icons around it.

### 🐛 Fixed
- ⏸️ **Pause**: Nothing moves while paused, and a failed permission check shows in the menu.
- 🪟 **Saved States**: Only your own float and tile choices are remembered.
- 🔍 **Zoom**: Dragging or resizing a zoomed window snaps it back.
- ⚔️ **False Fights**: Throws, fullscreen exits and size-limited windows no longer get windows floated.
- 🔄 **Config Reload**: Saving reloads for in-place saves and a symlinked `init.lua` too.
- ⌨️ **Shortcut Checks**: Duplicate and clashing chords are config errors, and shortcuts macOS refuses are listed by name.
- 💬 **Failed Throws**: Always say why.
- 🏁 **Start-up**: The first layout no longer races with the rest of start-up.
- 👀 **Missed Apps**: Apps that were not ready at launch are picked up when you switch to them.
- 🛡️ **Config Hangs**: A runaway `init.lua` can no longer freeze the app.
- 🧹 **Install & Uninstall**: Fixes for shared folders and for Launch at Login turned off.

### 🧹 Maintenance
- 🧪 **Release Gate**: Tests run before a release is built, with new real-Mac scenarios.

---

## [0.3.5] - 2026-12-23

### 🚀 Added
- ⚙️ **CLI `--config` Flag**: Added `hyprmac --config` to open `~/.config/hyprmac/init.lua` in the macOS default text editor (`open -t`), failing with an error if the file does not exist.
- 🖥️ **Default Multiple Desktops**: Added `SpaceCreator` (best-effort Mission Control + Dock Accessibility helper) to ensure 5 user desktops exist when hyprMac starts.

### 🔄 Changed
- 📐 **Default Gaps**: Updated default gaps to `inner = 6, outer = 6` across core defaults, config template, and documentation.

---

## [0.3.4] - 2026-12-21

### 🐛 Fixed
- 🎙️ **Input Monitoring Status & Relaunch**: Status now reflects live `SpaceKeyObserver` state, retries starting the observer automatically once authorized, and switches the menu action to **Relaunch hyprMac for Input Monitoring** after requesting access (since macOS caches `ListenEvent` per process until relaunch). Ad-hoc upgrades now also reset `ListenEvent` alongside `Accessibility` so stale System Settings toggles don't linger.
- 💬 **OSD Visibility**: Raised the HUD panel to `.statusBar` level with `.fullScreenAuxiliary` and `.stationary` collection behavior so it appears over fullscreen apps and stays anchored during Space switches, fixed the 9-slice capsule mask interior (`2r + 1`), guarded fade-out completion with a generation counter, and added info-level OSD logging.
- 🪟 **Echo Filter Race**: Ignore intermediate clamped frames as echoes while window geometry writes are in flight.
- 📥 **Installer Download**: Stop `curl` waiting a minute on a single unreachable GitHub address.

### 🔄 Changed
- 📐 **Default Gaps**: Tightened default gaps from `inner = 8, outer = 12` to `inner = 3, outer = 6`.

---

## [0.3.3] - 2026-12-20

### 🚀 Added
- ⌨️ **Desktop Shortcuts**: Installer configures `⌥1–⌥9` Mission Control desktop-switch shortcuts (`com.apple.symbolichotkeys` IDs `118–126`) automatically with exact backup and restore.
- 🔤 **Disable Special Characters**: Installer disables press-and-hold accents (`ApplePressAndHoldEnabled`) and maps `⌥` letters/digits and `⌥⇧` letters (`~a–z`, `~A–Z`, `~0–9`) to `noop:` in `DefaultKeyBinding.dict` for Cocoa/AppKit apps, preserving word navigation.
- 🧭 **Clickable Status Menu**: Every `Status` row now opens its matching System Settings pane (`Accessibility`, `Input Monitoring` with prompt, `Stage Manager`, `Displays have separate Spaces`, `Keyboard Shortcuts`, and `Disable special characters…` → `Input Sources`).

### 🔄 Changed
- 🧹 **Full Revert on Uninstall**: Restores exact pre-install hotkeys `118–126`, `ApplePressAndHoldEnabled`, `DefaultKeyBinding.dict` (removing an empty `KeyBindings` dir), `hyprMac.lock`, and `launchd` override / preloaded LaunchAgent state.
- 🔍 **Status Diagnostics**: Shows compact missing desktop-switch ranges (e.g. `Set Desktop shortcuts (⌥1–⌥4)`), adds a `Status (N)` issue-count badge (excluding the neutral `Disable special characters…` row), and wires `Stage Manager` / `Displays have separate Spaces` notifications to Settings.

---

## [0.3.2] - 2026-12-01

### 🚀 Added
- 🎨 **Logo**: a plain 2×2 window grid. The app icon follows macOS light, dark, tinted and clear styles.
- 📥 **One-line install**: `curl -fsSL https://raw.githubusercontent.com/Codesmith28/hyprMac/main/install.sh | sh`.
- ⌨️ **`hyprmac` command**: `--update`, `--uninstall`, `--reload`.

### 🔄 Changed
- ⚡ **`make dev`**: a debug build that installs and reloads in a few seconds after a small edit.

### 🧹 Maintenance
- 🔧 **CI**: GitHub Actions moved to Node 24, so the deprecation warning is gone.
- 📝 **Release automation**: a release PR's body, its tag and the GitHub release all come from CHANGELOG.md.

---

## [0.3.1] - 2026-11-30

### 🚀 Added
- ⛶ **Fullscreen**: `⌥⇧⌘F` toggles fullscreen. The window goes back to its tile afterwards.

### 🐛 Fixed
- 🪟 **Hold until the window follows**: throwing a Herdr window no longer leaves it behind. hyprMac keeps holding the titlebar until the window actually moves, then switches Desktops.
- 💬 **Clearer notice**: if a window still stays behind, the notice says so.

---

## [0.3.0] - 2026-11-13

### 🚀 Added
- ↔️ **Split Direction**: ⇧-drop a tile on another's edge to re-split side by side or stacked, or press `⌥⇧R` / use **Flip Split** in the menu.
- ⌨️ **Keyboard Actions**: Flip split on `⌥⇧R`, plus resize, equalize, zoom, move to display and pause hotkeys, unbound by default.
- 🛡️ **Shortcut Conflict Check**: Chords that clash with an enabled macOS shortcut are skipped and reported.
- 📋 **Rules & Gaps**: Title-based float/ignore rules, `smart_gaps`, per-display gaps, optional focus-follows-mouse, experimental pin-app-to-Desktop.
- 🔄 **Config Tools**: Auto-reload on save and `hyprMac --check-config`.
- 🎛️ **Menu**: Status, Launch at Login, OSD toggle, Reveal Configuration and Copy Log Command; pause is remembered.
- 🔑 **Stable Signing**: Opt-in `make sign-identity` keeps the Accessibility grant across upgrades.
- 📦 **CI & Release**: GitHub Actions, tag-driven releases and a Homebrew cask template.
- 🎞️ **Shortcut Cheatsheet**: Minimal modal with a looping animation per shortcut, opened with `⌥⇧/` or from the menu and closed with `Esc`. Also lists every opt-in action (unbound ones with the `keys.` entry to set) and the mouse gestures.

### 🔄 Changed
- 🧹 **Menu Shortcuts**: Removed the ⌘, ⌘R and ⌘Q hints, which could never fire.
- ⌨️ **Shortcuts Dialog**: Now the animated cheatsheet, built from your live config.
- 🔔 **Notices**: Clicking one opens the right Settings pane; missing-Desktop and throw errors show in the OSD; warns when "Displays have separate Spaces" is off.
- 📖 **Docs**: Corrected the shortcut table and documented every config key.

### 🐛 Fixed
- ⌨️ **Arrow Keys**: Stay bound when `focus_*` / `move_*` are set to letter keys, so H/J/K/L and ←/↓/↑/→ both work.

---

## [0.2.2] - 2026-11-10

### 🐛 Fixed
- 🛡️ **Single-Instance Enforcement**: Prevent duplicate instances from starting simultaneously on login (e.g. LaunchAgent + Login Items) using atomic kernel file locking (`flock`) and LaunchServices checks.

---

## [0.2.1] - 2026-11-10

### 🐛 Fixed
- 🪟 **Custom-Titlebar Throw**: Added 12 pt drag excursion and 40 ms press delay allowing GPUI, Electron, and custom-titlebar apps (e.g. Herdr) to reliably throw across Desktops.
- 👆 **Gesture Protection & Recovery**: Added automatic mouse-up fail-safe and space-arrival verification in `SpaceMover` to prevent WindowServer drag desyncs and protect native trackpad swipe gestures.
- 📦 **Lua Dependency Build**: Fixed `mk/deps.mk` to check both `.fetched` and `lua.h`, preventing missing `lua.hpp` errors on `make update` / `make install`.

---

## [0.2.0] - 2026-11-08

### 🚀 Added
- 🧭 **Native Navigation**: Directional focus (`⌥⇧H/J/K/L`, `⌥⇧Arrows`) and window swap (`⌥⇧⌘H/J/K/L`, `⌥⇧⌘Arrows`).
- ⌨️ **Configurable Keybindings**: Expose all navigation, prefix, and action keys in `init.lua`.
- 📐 **Spatial Initial Tiling**: Preserve physical on-screen arrangement (left-to-right, top-to-bottom) of pre-existing windows on startup.
- 🎯 **Center Window**: `⌥⇧C` shortcut to center active window on current display.
- 🖱️ **Cursor Warp**: Auto-center cursor onto newly focused windows.
- 🪟 **Drag-to-Swap**: Drag and drop tiled windows onto neighbors to swap layout slots.
- 💾 **State Persistence**: Retain tiled/floating states and exact window dimensions across app relaunch.
- 🔔 **OSD HUD Notifications**: Native AppKit overlay for window states, window centering, workspace switches, and directional throws.
- 🎛️ **OSD Configuration**: Toggle HUD notifications via `osd_popup` flag in `init.lua`.
- 📋 **Window Rules**: Configurable `rules.float` and `rules.ignore` app filtering lists.
- ⚡ **`make update` Command**: Rebuild, reinstall, and restart background daemon in one step.

### 🐛 Fixed
- ⚡ **Faster Space Throws**: Reduced transition delays by ~60% for snappier workspace throws.
- 🚦 **Window Throw Reliability**: Dynamic traffic-light gap detection & micro drag-delta fix moving complex windows (Chrome, Arc, Safari, Teams) across spaces (⌥⇧1..9).
- 🎯 **Preserve Dimensions on Center**: Centering an already-floating window (`⌥⇧C`) preserves its exact width and height without distorting responsive apps (LocalSend).
- 🎨 **OSD Visual & Timing Polish**: Synchronous instant updates, dynamic fit-content sizing, and 9-slice capsule masks eliminating sharp corner artifacts.
- 🖱️ **Ghost Click Bug**: Guaranteed cursor release across grab and target positions via `defer`.
- 🔍 **Electron Window Focus**: Fixed focus activation for apps with read-only AX focus (e.g. Obsidian).
- 👆 **Gesture Protection**: Require direct on-tile drops for window swaps to prevent native trackpad space swipes from being hijacked.
- 🍏 **macOS 14 Modernization**: Replaced deprecated `activateIgnoringOtherApps` API.

### 🧹 Maintenance
- 📦 **Lua Unvendoring**: Removed ~28.7k lines of tracked C code; fetch & verify via SHA256 at build time.
- 🩺 **LuaLS Diagnostics**: Suppressed `lowercase-global` warnings in user configuration.

---

## 📋 Changelog Template (For Future Releases)

<!-- Use the template below for each new release -->
<!-- Rules: Keep explanations to one concise line, use 1 emoji per category, avoid redundant details -->

```markdown
## [X.Y.Z] - YYYY-MM-DD

### 🚀 Added
- **Feature Name**: One-line explanation of the new capability.

### 🔄 Changed
- **Component**: One-line explanation of what changed and why.

### 🐛 Fixed
- **Bug Fix**: One-line explanation of the issue resolved.

### 🧹 Maintenance
- **Refactor / Cleanup**: One-line explanation of chore or internal update.
```
