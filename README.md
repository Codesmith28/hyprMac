<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo-light.svg" width="96" alt="hyprMac logo">
  </picture>
</p>

# hyprMac

Hyprland-style tiling for macOS that keeps your native Spaces.

Windows tile as you open them. hyprMac works with the Desktops you already have in Mission Control. It doesn't replace them with virtual workspaces, and it doesn't need System Integrity Protection turned off.

![hyprMac tiling new windows across native Spaces](demo/demo.gif)

## Install
```sh
curl -fsSL https://raw.githubusercontent.com/Codesmith28/hyprMac/main/install.sh | sh
```

The prebuilt app is for Apple silicon only. This installs the latest release to `~/Applications`, starts it at login and adds a `hyprmac` command. Then System Settings opens to Privacy & Security ▸ Accessibility. Turn hyprMac on and tiling starts.

Or build from source. You need the Command Line Tools (`xcode-select --install`), not full Xcode.
```sh
git clone https://github.com/Codesmith28/hyprMac.git && cd hyprMac
make install
```

Every change the installer makes is recorded and can be undone. See [what install changes](docs/USAGE.md#install-and-uninstall). Add `DRY_RUN=1` to only print what would happen. Upgrading an older install keeps its original backups; if it predates the ⌥1–⌥9 shortcut and special-character setup, the installer prints a note to reinstall cleanly (`make uninstall && make install`).

## The `hyprmac` command
```
hyprmac --help
usage: hyprmac --update      install the latest release
       hyprmac --uninstall   remove hyprMac and undo what it changed
       hyprmac --reload      reload ~/.config/hyprmac/init.lua
       hyprmac --config      open ~/.config/hyprmac/init.lua in the default editor
       hyprmac --check-config [file]
                             validate the config
       hyprmac --doctor      print a diagnostic report
       hyprmac --version     print the installed version
       hyprmac -h, --help    show this help
```

`--update` does nothing if you're already up to date. Otherwise it checks the new copy before replacing the old one.

It lives in `~/.local/bin`. If that isn't on your `PATH`, the installer tells you.

## Keys
| Keys | Action |
|---|---|
| ⌥1–⌥9 | Switch to Desktop N (macOS does this) |
| ⌥Tab | Switch windows, across all Desktops |
| ⌥⇧1–⌥⇧9 | Move the focused window to Desktop N |
| ⌥⇧H/J/K/L | Move focus, also to the next display (arrows work too) |
| ⌥⇧⌘H/J/K/L | Move the window, also to the next display |
| ⌃⌥⇧1–⌃⌥⇧9 | Move this Desktop to position N (macOS 27 or later) |
| ⌥⇧F | Float or tile the window |
| ⌥⇧⌘F | Toggle fullscreen. The window returns to its tile. |
| ⌥⇧C | Center the window |
| ⌥⇧R | Flip the split (side by side or stacked) |
| ⌥⇧/ | Show the shortcut cheatsheet |

Press ⌥⇧/ (or **Keyboard Shortcuts…** in the menu) to see yours, including any you changed in `init.lua`.

![hyprMac shortcut cheatsheet tutorial](demo/hyprMac_tutorial.gif)

You can also drag a tile's edge to resize it, or drag a window by its titlebar onto another tile to swap them. All shortcuts, the menu and troubleshooting are in [docs/USAGE.md](docs/USAGE.md).

## Window switcher
Hold ⌥ and press Tab to see every Desktop and its windows, minimized and hidden ones too. Let go to switch. A quick tap goes back to the previous window.

![The hyprMac window switcher with seven Desktops](demo/window-switcher.jpg)

You can also jump with a Desktop's letter, a window's number, the arrow keys or the mouse. See [usage](docs/USAGE.md#window-switcher).

## What it does
- A new window splits the focused tile along its longer side.
- Each display tiles from its own active Space.
- Dialogs, sheets and small windows float. Fullscreen, minimized or hidden windows return to their tile.
- Desktops are numbered across all displays. A fresh install creates up to 5; updates never add any.
- macOS has no public API for moving a window or a Desktop, so throws and Desktop moves use private functions that work with SIP on. See [limitations](docs/LIMITATIONS.md#moving-windows-between-spaces).

## Requirements
- macOS 14 or later. Tested on macOS 27.2, Apple silicon. The prebuilt app needs Apple silicon.
- **Displays have separate Spaces** is on (System Settings ▸ Desktop & Dock). It's the default.
- **Stage Manager is off.** The installer turns it off, but macOS applies that only after you toggle it in Control Center or log out. While it's on, hyprMac pauses.
- **Input Monitoring (optional)** powers the Desktop-switch OSD (`⌥1–⌥9`) and the "Desktop N doesn't exist" notice. Click **Grant Input Monitoring…** (or the **Input Monitoring** row in **Status**), enable hyprMac in System Settings, then click **Relaunch hyprMac for Input Monitoring**—macOS caches this permission until the app restarts.
- **⌥1–⌥9 are bound** to "Switch to Desktop N" (Keyboard Shortcuts ▸ Mission Control). The installer sets all 9 automatically, backing up any existing non-matching bindings so uninstall restores them.
- **Option+key special characters.** The installer sets `ApplePressAndHoldEnabled` to `false` and maps `~a`–`~z`, `~A`–`~Z`, and `~0`–`~9` to `"noop:"` in `~/Library/KeyBindings/DefaultKeyBinding.dict` (keeping Option+Left/Right/Delete intact). This applies to Cocoa/AppKit apps after restarting open apps or logging out/in; terminals need their own "Option as Meta/Esc+" setting, and Electron/Chromium apps may ignore `DefaultKeyBinding.dict`. Keyboard layouts, `mru-spaces`, and `spans-displays` are not modified.

## Configuration
hyprMac reads `~/.config/hyprmac/init.lua`. Every key is optional. Saving the file reloads it, and a file with an error is rejected with the line and problem.

```lua
config = {
    gaps = { inner = 6, outer = 6 },
    osd_popup = true,
    keys = { toggle_fullscreen = "alt+shift+cmd+f" },
    rules = { float = { "com.apple.calculator" } },
}
```

All keys, shortcut names and app rules are in [docs/USAGE.md](docs/USAGE.md#configuration-and-reloading). Check a file with `hyprmac --check-config [file]`.

## Docs
- [usage](docs/USAGE.md): shortcuts, menu, config, install details, troubleshooting
- [limitations](docs/LIMITATIONS.md): what macOS makes impossible or fragile, and how hyprMac copes
- [testing](docs/TESTING.md): test layers and the end-to-end runbook
- [architecture](docs/ARCHITECTURE.md) and [quirks](docs/QUIRKS.md): design notes and verified macOS behaviour

The layout engine is C++20 behind a C API, the macOS layer is Swift, and the config is sandboxed Lua. `make help` lists every build target.
