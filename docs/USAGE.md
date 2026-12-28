# Using hyprMac

hyprMac lives in the menu bar (the 2×2 grid icon). It has no Dock icon. After `make install` it starts at login.

## Shortcuts

| Keys | Action |
|---|---|
| ⌥1 … ⌥9 | Switch to Desktop N. macOS does this. hyprMac only listens, to warn you when Desktop N doesn't exist. |
| ⌥Tab | Open the [window switcher](#window-switcher) (`window_switcher`). |
| ⌥⇧1 … ⌥⇧9 | Move the focused window to Desktop N. You follow it, and it keeps focus. |
| ⌃⌥⇧1 … ⌃⌥⇧9 | Move the current Desktop to position N (`move_desktop`, macOS 27 or later). On Desktop 2 of 1 2 3 4 5, pressing 4 gives 1 3 4 2 5, and macOS renumbers them. A Desktop can't move to another display. |
| ⌥⇧F | Float or tile the focused window. Floating restores the size hyprMac first saw, centred. The choice sticks until you toggle again or close the window. Fullscreen windows are ignored. |
| ⌥⇧C | Center the focused window. If tiled, floats and centers it at its original size. |
| ⌥⇧⌘F | Toggle fullscreen. The window goes back to its tile afterwards. |
| ⌥⇧H / J / K / L or ⌥⇧← / ↓ / ↑ / → | Move focus in the BSP tree (left, down, up, right). With nothing that way, focus goes to the neighbouring display (no wrapping). |
| ⌥⇧⌘H / J / K / L or ⌥⇧⌘← / ↓ / ↑ / → | Move/swap the focused window in the BSP tree (left, down, up, right). Focus follows the moved window. At the edge of a display, the window moves to the neighbouring one. |
| ⌥⇧R | Flip the focused tile's split between side by side and stacked (`rotate_split`, also in the menu). Rebind it under `keys`; it can't be turned off. |
| ⌥⇧/ | Open the shortcuts cheatsheet. Press it again, or Esc, to close. Works even while tiling is paused. Not configurable. |
| *unbound* `resize_left` / `down` / `up` / `right` | Move the nearest split boundary that way by `resize_step` percent. |
| *unbound* `equalize` | Reset every split in this Space to `split_ratio`. |
| *unbound* `toggle_zoom` | The focused window fills the Space (outer gap kept); press again to restore the tiles. Ends when it closes, another tile gets focus or a window joins. |
| *unbound* `move_display_next` / `prev` | Move the focused window to the next / previous display (left to right, wrapping), into that display's current Space. |
| *unbound* `toggle_pause` | Pause or resume tiling, like the menu item. |

These are the built-in defaults. The rows marked *unbound* have no shortcut until you set one under `keys`; `config/init.lua.example` has suggested ⌥⇧ bindings. You can change them under [keys](#keys-and-app-rules). The example config lists the H/J/K/L keys explicitly. Each arrow key stays bound next to its letter key, with the same modifiers. The menu's **Keyboard Shortcuts…** (or ⌥⇧/) opens an animated cheatsheet of your active shortcuts. Its **More** section lists every opt-in action too: bound ones show their keys, and unbound ones are listed with the `keys.` entry that binds them, and the mouse gestures (drag an edge to resize, drag a titlebar to move a tile) are there as well.

Desktop numbers run across all displays, as in Mission Control. A fresh install creates Desktops until the main display has 5; hyprMac never adds any after that.

New windows split the tile under the mouse cursor along its longer side and take the second half. If the cursor isn't on a tile (menu bar, Dock, a gap), the focused or newest tile splits. Close, minimize, hide or fullscreen a window and the rest reflow. When it comes back, it gets its old tile.

### Resizing by hand
Drag a tiled window's edge and let go. hyprMac keeps the new size.

- The split next to that edge moves with it, and the neighbours reflow. The new ratio sticks for later layouts.
- Ratios stay between 10 % and 90 %, and within the windows' minimum sizes.
- An edge on the screen boundary, or a window with no split on that axis, snaps back.
- Drag a tiled window by its titlebar and drop it on another tile to move it there. That tile splits in two, and the window takes the left, right, top or bottom half, whichever side the cursor is nearest. A highlight shows the spot while you drag. The tiles it left fill its old place. To swap two tiles instead, use ⌥⇧⌘ with a direction.
- Dragging a floating window keeps its new position without snapping back.
- Moving a tiled window within its own tile snaps it back.
- A window that resizes itself, without the mouse, still counts as a fight.

The log line is `{"event":"user_resize",...}`.

## Window switcher
⌥Tab opens an overlay on the active display. Every Desktop is a card with a miniature of its windows. The previously focused window is preselected.

- A quick tap switches straight to the previous window.
- Letting go of ⌥ switches. Return and Space do too.
- Esc or a click outside cancels. Focus only changes when you switch.
- Click a window or a Desktop card to go there.
- The more open windows a Desktop has, the wider its card (up to 6 windows). The overlay grows and shrinks with them, as far as the screen allows.
- Minimized and hidden windows are the small dimmed icons at the bottom of their card, in as many rows as they need. They make the overlay taller, not wider. Picking one brings it back. They come last when you press Tab.
- Empty Desktops are shown and can be picked. More than 6 Desktops use two rows. Fullscreen Spaces get a card too, with no letter.
- It works while tiling is paused. It lists apps in `rules.ignore` too, and only focuses them.

While ⌥ is held:

| Key | Action |
|---|---|
| Tab / ⇧Tab | Next / previous window, most recently used first |
| A S D F G H J K L ; | Desktop 1–10 |
| 1–9 | Window N on the selected Desktop |
| ← ↓ ↑ → | Nearest window or Desktop |
| Home / End | First / last |

Letter keys go by physical position (US layout). See [limitations](LIMITATIONS.md#window-switcher).

## Menu

| Item | What it does |
|---|---|
| *Status lines* | Why tiling is paused, and how the focused window is managed (tiled, or floating and why). |
| **Forget Saved Window States** | Forgets the float and tile choices (and frames) you made per app with ⌥⇧F, ⌥⇧C or by moving a floating window. Nothing else is remembered. |
| **Pause Tiling** / **Resume Tiling** | Stops or restarts tiling. While paused, windows stay where you put them, and the icon is dimmed and changes to a pause symbol. Remembered across launches. |
| **Flip Split of Focused Window** | Flips the focused tile's split between side by side and stacked, same as ⌥⇧R (`rotate_split`). |
| **Retile All Windows** | Lays out every Space again. Also gives back windows that were floated for fighting their tile, and forgets the minimum sizes it learned. |
| **OSD Popups** | Checkmark toggle for the small on-screen popups. Remembered in `~/.config/hyprmac/state.json`; until you use it, `osd_popup` in the config decides. |
| **Launch at Login** | Checkmark toggle. Enabled only when `make install` created the login item. Uses `launchctl enable/disable`. |
| **Open Configuration…** | Opens `~/.config/hyprmac/init.lua`, creating it from the example if needed. |
| **Reveal Configuration in Finder** | Shows the config file in Finder. |
| **Reload Configuration** | Re-reads the config and re-lays out. |
| **Keyboard Shortcuts…** | Opens the cheatsheet (also ⌥⇧/): your current shortcuts with a short animation each, including any you changed under `keys`. Esc closes it. |
| **Copy Diagnostics** | Copies the `hyprmac --doctor` report and a `log stream` command for hyprMac's log. |
| **Status** | ✓/✗ for Accessibility, Input Monitoring, Stage Manager off, Displays have separate Spaces, and `keys.switch` matching macOS Desktop shortcuts (plus **Disable special characters…**). Clicking a row opens its System Settings pane. |
| **Grant Input Monitoring…** | Shown only while Input Monitoring is missing. Requests access and opens the pane; after clicking it, changes to **Relaunch hyprMac for Input Monitoring** so macOS picks up the new grant. |
| **Quit hyprMac** | Quits. Windows stay put. With the login item installed, hyprMac starts again at your next login. |

The popup for a window action appears on the display of the window you acted on. Menu items have no keyboard shortcuts.

## Notifications
hyprMac asks to show notifications the first time it runs. If you say no, the same messages still go to the log. Clicking a notification opens the relevant place: the Accessibility or Keyboard Shortcuts pane, or `init.lua` for configuration problems. With OSD popups on, the **Desktop N doesn't exist** and **Couldn't move window** notices show as a popup instead.

| Notification | What it means |
|---|---|
| **Desktop N doesn't exist** | You pressed ⌥N, ⌥⇧N or ⌃⌥⇧N for a Desktop you don't have. Add one in Mission Control. |
| **Couldn't move window to Desktop N** | The throw failed. The body says why: no titlebar spot to grab (fallback drag only), fullscreen window, macOS didn't switch in time, or an Accessibility error. See [limitations](LIMITATIONS.md#moving-windows-between-spaces). |
| **Desktop moved / couldn't move** | The result of ⌃⌥⇧N. It can't move to another display's position, move a fullscreen Space, or work before macOS 27. |
| **Configuration error — kept previous settings** | `init.lua` didn't load. The body has `file:line: message`. |
| **Tiling paused: Stage Manager is on** | Turn Stage Manager off. Tiling resumes by itself. Right after install this shows until you toggle Stage Manager once or log out. |
| **Some shortcuts are unavailable** | Another app already owns one of your configured shortcuts. Change it under `keys`. |
| **Desktop switch shortcut mismatch** | `keys.switch` doesn't match any enabled "Switch to Desktop N" shortcut in macOS. Make them match. |
| **Turn on “Displays have separate Spaces”** | Several displays are connected but the setting is off. Turn it on in System Settings ▸ Desktop & Dock ▸ Mission Control, then log out. Shown once per run. |
| **Rectangle is running** | Rectangle also moves windows. Quit it if windows jump around. hyprMac shows this once per run and never touches Rectangle. |
| **Accessibility permission was removed** | hyprMac stopped tiling. Turn it back on and tiling resumes. |

## Configuration and reloading
The config is `~/.config/hyprmac/init.lua`. Every key is optional, and with no file you get the defaults. `osd_popup = false` turns off the on-screen popup.

```lua
config = {
    gaps = {
        inner = 6,   -- points between adjacent windows      (0 – 200)
        outer = 6,   -- points between windows and the edges (0 – 200)
    },
    split_ratio = 0.5, -- share of a split given to the existing window (0.1 – 0.9)
    resize_step = 5,   -- percent of a split per keyboard resize press (1 – 25)
    float = { min_width = 400, min_height = 300 }, -- smaller windows float (0 – 2000, 0 = off)
    osd_popup = true,  -- brief on-screen popup on window and Desktop actions
    keys = {           -- shortcuts (defaults shown)
        throw = "alt+shift", move_desktop = "ctrl+alt+shift", toggle_float = "alt+shift+f", switch = "alt",
        window_switcher = "alt+tab",
        center_window = "alt+shift+c",
        toggle_fullscreen = "alt+shift+cmd+f",
        focus_left = "alt+shift+h", focus_down = "alt+shift+j", focus_up = "alt+shift+k", focus_right = "alt+shift+l",
        move_left = "alt+shift+cmd+h", move_down = "alt+shift+cmd+j", move_up = "alt+shift+cmd+k", move_right = "alt+shift+cmd+l",
        rotate_split = "alt+shift+r",
        -- unbound by default (set under keys): resize_left/down/up/right, equalize, toggle_zoom, move_display_next/prev, toggle_pause
    },
    rules = { ignore = {}, float = {} },           -- bundle ids: never managed / always floating
    smart_gaps = false,           -- one tiled window on a Space: zero gaps
    focus_follows_mouse = false,  -- hover focuses a window after ~120 ms
    -- displays = { ["Studio Display"] = { inner = 4, outer = 8 } },   -- per-display gaps, by name
    -- rules.float_title / rules.ignore_title = { "regex" }           -- match window titles
    -- rules.desktop = { ["com.example.app"] = 3 }                    -- EXPERIMENTAL, see below
}
```

The schema is strict. Unknown keys and wrong types are errors. The Lua sandbox has no `io`, `os`, `require` or `load`, and it has memory and instruction limits.

Saving the file reloads it automatically (about 0.3 s after the last write). You can also use the menu's **Reload Configuration** or `hyprmac --reload` (same as `pkill -HUP -x hyprMac`). A plain `pkill -x hyprMac` quits. A file with an error keeps the previous settings and shows the usual notification.

To check a file without running the app: `hyprmac --check-config [path]` prints `OK` or `file:line: message` and exits 0 or 1. Without a path it checks `--config`, then `~/.config/hyprmac/init.lua`. It never starts the app or touches your shortcuts.

### Keys and app rules

```lua
config = {
    osd_popup = true,                     -- brief on-screen popup on window and Desktop actions
    keys = {
        throw        = "alt+shift",       -- modifiers + 1–9: move the focused window to Desktop N
        move_desktop = "ctrl+alt+shift",  -- modifiers + 1–9: move this Desktop to position N
        toggle_float = "alt+shift+f",     -- modifiers + one key: float / tile the focused window
        switch       = "alt",             -- modifiers hyprMac watches for with 1–9 (see below)
        window_switcher = "alt+tab",      -- open the window switcher; adding shift goes backwards
        center_window = "alt+shift+c",    -- center the focused window
        toggle_fullscreen = "alt+shift+cmd+f", -- toggle native macOS fullscreen
        focus_left  = "alt+shift+h",      -- focus_left / _down / _up / _right: move focus
        focus_down  = "alt+shift+j",
        focus_up    = "alt+shift+k",
        focus_right = "alt+shift+l",
        move_left   = "alt+shift+cmd+h",  -- move_left / _down / _up / _right: move/swap the window
        move_down   = "alt+shift+cmd+j",
        move_up     = "alt+shift+cmd+k",
        move_right  = "alt+shift+cmd+l",
    },
    rules = {
        ignore = { "com.example.app" },      -- never managed, never moved, no throw or toggle
        float  = { "com.apple.calculator" }, -- always floating; ⌥⇧F can still tile it
    },
}
```

- **Names** are joined with `+` and are not case-sensitive. Modifiers: `alt` (`opt`, `option`), `shift`, `ctrl` (`control`), `cmd` (`command`). Keys: `a`–`z`, `0`–`9`, `f1`–`f12`, `space`, `tab`, `return`, `escape`, `grave`, `minus`, `equal`, `comma`, `period`, `slash`.
- `throw`, `switch` and `move_desktop` are modifiers only. `move_desktop` can't equal `throw` or `switch`. Two shortcuts can't share a chord. `toggle_float`, `center_window`, `toggle_fullscreen`, `focus_*` and `move_*` need at least one modifier and exactly one key. Setting any `focus_*` (or `move_*`) key replaces that group's default letter keys. The arrow key for that direction stays bound, with the same modifiers. `throw` must differ from `switch`, and no other shortcut can be a throw or Desktop-move digit chord like `alt+shift+3`.
- `window_switcher` takes modifiers plus one key, without `shift`: adding `shift` goes backwards, so neither chord can be used by another shortcut. If you don't set it and your config already uses `alt+tab` or `alt+shift+tab`, the switcher is left unbound.
- **`switch` doesn't switch Desktops.** macOS does that, with the shortcuts under Mission Control. `switch` only tells hyprMac which keys to watch for the missing-Desktop notice. A throw reads the modifiers from macOS's own shortcut (`com.apple.symbolichotkeys`, read only) and uses `switch` only if that can't be read.
- **More actions** (`resize_left`, `resize_down`, `resize_up`, `resize_right`, `equalize`, `rotate_split`, `toggle_zoom`, `move_display_next`, `move_display_prev`, `toggle_pause`) take modifiers plus one key like `toggle_float`, and can't reuse another configured or default shortcut or a Desktop digit chord.
- **macOS conflicts.** On every load, each shortcut except the throw prefix is compared with the enabled shortcuts in System Settings. A match isn't registered, and a notice says which (for example `⌥⇧F conflicts with a macOS shortcut (Spotlight)`). Nothing in System Settings is changed.
- **`resize_step`** (top level of `config`, not under `keys`) is the percent of a split one resize press moves: 1–25, default 5.
- **Rules** take bundle ids (`osascript -e 'id of app "Calculator"'`), up to 200 per list. `float` adds to the built-in list. An app in `ignore` is skipped entirely, including by the throw and toggle shortcuts.

### Title rules, gaps and focus

All of these are off or equal to today's behaviour unless you set them. New actions have no default shortcut.

```lua
config = {
    smart_gaps = true,            -- one tiled window on a Space: zero inner and zero outer gap
    displays = { ["Studio Display"] = { inner = 4, outer = 8 } },
    focus_follows_mouse = true,
    rules = {
        float_title  = { "^Picture.in.Picture$" },
        ignore_title = { "^Zoom Meeting$" },
        desktop      = { ["com.apple.Music"] = 3 },   -- EXPERIMENTAL
    },
}
```

- **Title rules** are case-insensitive regexes (ECMAScript) searched anywhere in the title, so anchor with `^` and `$`. Up to 200 per list, 128 characters each. A bad pattern is a config error with the file and line. Back-references and a repeated group that contains a repeat, like `(a+)+`, are refused because they can run for a very long time. Titles are cut to 512 characters before matching. A window is checked once, against the first non-empty title it shows, and that decision sticks (browser titles change all the time). `float_title` floats like `rules.float`, so ⌥⇧F can tile it. `ignore_title` acts like `rules.ignore` for that window: never tiled, never thrown.
- **`smart_gaps`**: a Space with exactly one tiled window gets zero inner and zero outer gap, so the window fills the usable area. Floating windows don't count.
- **`displays`** overrides the gaps for the display with that name (`NSScreen.localizedName`, as shown in System Settings ▸ Displays). Either side may be left out to keep the global gap. Names that match no connected display are ignored and listed in the log.
- **`focus_follows_mouse`**: resting the pointer on a tiled or floating window for about 120 ms focuses it. It never moves the cursor, never refocuses the focused window, and ignores mouse movement for 0.4 s after hyprMac itself moves the cursor (directional focus, throws), so the two don't fight. The menu bar, Dock and ignored apps never take focus.
- **`rules.desktop`** (EXPERIMENTAL, empty by default): the first time a new window of the app shows up on another Desktop, hyprMac throws it to Desktop N (1–9) the same way as ⌥⇧N. That switches Desktops under you. Windows that were already open when hyprMac started, floating or fullscreen windows, ignored apps and windows already on Desktop N are left alone. Each window is tried once. If the throw fails (`noGrabPoint`, `timedOut`), it is logged and not retried.

If the config has an error, nothing changes. hyprMac keeps the last good settings and tells you what's wrong. A missing file means the defaults.

## The `hyprmac` command
The installer links `hyprmac` into `~/.local/bin`. If that folder isn't on your `PATH`, the installer says so.

| Command | What it does |
|---|---|
| `hyprmac --update` | Installs the latest release. Says "already up to date" and touches nothing if you have it. |
| `hyprmac --uninstall` | Removes hyprMac and undoes what the install changed, including the link. |
| `hyprmac --reload` | Reloads `~/.config/hyprmac/init.lua` (sends `SIGHUP`). |
| `hyprmac --config` | Opens the config file in the default editor. |
| `hyprmac --check-config [path]` | Checks a config file. |
| `hyprmac --doctor` | Prints a diagnostics report: version, permissions, pause reason, displays, Desktops, config. |
| `hyprmac --version` | Prints the version. |

An update copies the new app next to the old one and checks it before quitting anything. If something fails, the old app is put back and restarted.

## Install and uninstall
`make install` (from source) and the curl installer run the same script. It saves every change, and the original value, in a manifest under `~/Library/Application Support/hyprMac/install/`. Uninstall replays that in reverse. Then it takes a fresh snapshot and compares it with the one from before install. Any difference is printed, and uninstall exits with 1.

- **Shortcuts.** Sets all 9 Mission Control shortcuts, ⌥1–⌥9 ("Switch to Desktop 1–9", `com.apple.symbolichotkeys` IDs `118`–`126`). Existing non-matching bindings (such as disabled or Control+1..4 defaults) are backed up verbatim and replaced; already-matching ⌥N bindings are left alone. Uninstall restores the exact prior dicts (deleting ones that didn't exist) without touching unrelated shortcuts changed while installed.
- **Special characters.** Sets `ApplePressAndHoldEnabled` to `false` (disabling press-and-hold accent popups) and maps `~a`–`~z`, `~A`–`~Z`, and `~0`–`~9` to `"noop:"` in `~/Library/KeyBindings/DefaultKeyBinding.dict`, keeping Option+Left/Right/Delete word navigation intact. Existing XML or OpenStep dicts are backed up verbatim and merged (symlinks and unparseable files are skipped with a warning, and existing custom bindings for those keys are kept). This applies to Cocoa/AppKit apps after restarting open apps or logging out and back in; terminals (`Terminal.app`, iTerm2, Ghostty, Alacritty) need their own "Option as Meta/Esc+" setting, and Electron/Chromium apps may ignore `DefaultKeyBinding.dict`. The installer does not change keyboard layouts (`Unicode Hex Input`), `mru-spaces`, or `spans-displays`. Uninstall restores or deletes both settings and removes `~/Library/KeyBindings` if it created it and it's empty.
- **Stage Manager.** Sets `GloballyEnabled` to false, reads it back, and restores the old value on uninstall.
- **App.** Copies `hyprMac.app` to `~/Applications/`. An existing copy is moved aside and put back on uninstall.
- **Command.** Links `~/.local/bin/hyprmac` to the installed app. A file already there is left alone. Uninstall removes the link, and the folders install created.
- **Config.** Creates `~/.config/hyprmac/init.lua` if that folder doesn't exist. Uninstall removes it only if install created it. Keep it with `KEEP_CONFIG=1 make uninstall`.
- **Login item.** Writes `~/Library/LaunchAgents/dev.codesmith28.hyprmac.plist`. Uninstall preserves and restores any pre-install `launchd` override (disabled state) and preloaded LaunchAgent state.
- **Desktops.** A fresh install leaves a marker, and hyprMac creates Desktops once, up to 5. Updates don't.
- **Accessibility.** A fresh install or a new ad-hoc build resets hyprMac's entry, so the new signature starts clean; an identical build or unchanged signature keeps the grants. Optional: `make sign-identity` makes a local signing certificate so the grant survives upgrades.
- **App data.** Backs up existing preferences, caches and notification settings. Uninstall removes hyprMac's data (including `~/Library/Application Support/hyprMac/hyprMac.lock`) and restores the backups.

Notes:
- If any install step fails, everything done so far is rolled back.
- Installing again upgrades. It replaces the app and reloads the agent, and keeps the original manifest and backups intact. If the earlier install predated the ⌥1–⌥9 shortcut and special-character steps, the installer prints a note to reinstall cleanly (`make uninstall && make install`) to apply them.
- `DRY_RUN=1` on install or uninstall prints the commands without running them (with the curl installer: `curl ... | DRY_RUN=1 sh`).
- `make verify-rollback` compares the current state with the pre-install snapshot. Blind spots are listed in [limitations](LIMITATIONS.md#what-verify-rollback-cannot-see).
- You can uninstall without the repo: `hyprmac --uninstall`, or `~/Applications/hyprMac.app/Contents/Resources/scripts/uninstall.sh`.

## Logs

```sh
log stream --level info --predicate 'subsystem == "dev.codesmith28.hyprmac"'
```

This shows what hyprMac decided: windows it floated, throws that timed out, hotkeys that didn't register, config errors.

## Troubleshooting

### Nothing tiles
Check these in order:
1. **Is tiling paused?** If the icon is dimmed, the menu will say **Resume Tiling**.
2. **Is Stage Manager on?** Turn it off in Control Center. Right after install, that's expected until you toggle it once or log out.
3. **Does hyprMac have Accessibility?** System Settings ▸ Privacy & Security ▸ Accessibility. After a rebuild or upgrade, the old grant doesn't match the new signature, even if the switch is on. Remove hyprMac with "−", add `~/Applications/hyprMac.app` again, or toggle it off and on. To stop this happening on every upgrade, run `make sign-identity` once (see [limitations](LIMITATIONS.md#accessibility-permission-resets-on-reinstall)).
4. **Is the window one hyprMac leaves alone?** Dialogs, sheets, panels, palettes, non-resizable windows, windows without a close button, Archive Utility and Calculator float on purpose.
5. **Was it small?** A window smaller than `float.min_width` × `float.min_height` (default 400 × 300) floats when hyprMac first sees it. The log says `"reason":"small"`. That decision sticks. Set a threshold to 0 to turn it off.
6. **Is it fighting the tile?** A window that resizes itself away from its tile 3 times in 10 seconds gets floated. The log says `floating it`. **Retile All Windows** tries again.
7. **Is another window manager running?** Rectangle, yabai, Amethyst, AeroSpace and similar tools can undo hyprMac's work. Quit them.

### ⌥N doesn't switch Desktops
macOS does the switching, so check there:
1. System Settings ▸ Keyboard ▸ Keyboard Shortcuts… ▸ **Mission Control**.
2. Make sure **Switch to Desktop N** is ticked and set to ⌥N. Install sets ⌥1–⌥9 automatically (if you upgraded from an older install, reinstall cleanly to apply them).
3. Desktop N has to exist. Add Desktops with the "+" in Mission Control.
4. macOS ignores presses made while a Desktop switch is still animating. Wait, then press again.

### ⌥⇧N doesn't move the window
The Dock carries the window, so no titlebar is needed. The titlebar rules below apply only when hyprMac has fallen back to dragging.

- The throw presses ⌥N for you, so fix ⌥N first.
- The window needs a plain titlebar spot to hold. Windows whose titlebar is all tabs or toolbar, windows with custom chrome, and windows with no titlebar can't be thrown. You'll get "no titlebar area to grab", and nothing moves. Use Mission Control for those.
- Fullscreen windows can't be thrown.
- Another app or a macOS shortcut may already use ⌥⇧N. macOS doesn't report that clash, so the other app may get the key. Check System Settings ▸ Keyboard ▸ Keyboard Shortcuts, and your launchers and window managers. hyprMac only logs `hotkeys ⌥⇧[…] failed to register` for clashes inside hyprMac itself.

### No "Desktop N doesn't exist" notice (or no `⌥N` Desktop OSD)
Both need **Input Monitoring** (System Settings ▸ Privacy & Security ▸ Input Monitoring). After granting it, relaunch hyprMac (use **Relaunch hyprMac for Input Monitoring** in the menu)—macOS caches this permission for the life of the running process. Without it, everything else works, and the log says `space key observer unavailable`. Notifications must also be allowed for the notification fallback when OSD popups are off.

### Windows land in the wrong place on a second display
Turn on System Settings ▸ Desktop & Dock ▸ **Displays have separate Spaces**. Log out and back in after changing it.
