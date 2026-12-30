# Architecture

hyprMac is a BSP tiler for macOS that works with native Spaces.

## Layers

```
HyprApp (Swift)           menu bar, onboarding, notifications
  └ HyprKit (Swift)       EventCoordinator: one serial queue, debounced
      ├ HyprPlatform      Accessibility, observers, Spaces, displays, hotkeys, executor
      └ CHyprCore         libhyprcore.a (C++20): BSP engine + Lua config
                          C API: core/include/hypr/hypr_core.h
```

The C++ core does the layout math and never touches Accessibility. HyprPlatform does the macOS work and never does layout. The C API in `core/include/hypr/hypr_core.h` is the boundary between them. Treat it as frozen.

## Data flow
1. A window event (open, move, minimize) schedules a reconcile.
2. Discovery snapshots each display's active Space.
3. The engine compares that with the Space's tree and returns a numbered plan of target frames.
4. The executor writes the frames through Accessibility, one queue per app, so a hung app only delays its own windows.

## Layout rules
- Each split satisfies `L1 + L2 + inner = L`.
- Dwindle insertion: the tile under the cursor (else the focused or newest one) splits along its longer axis, and the new window goes second.
- The outer gap is applied once, to the usable rectangle. A single window fills that rectangle minus the outer gap.
- Each display and each native Space has its own tree.
- Fullscreen, minimized and hidden windows leave a ghost slot in the tree and return to it later.
- A native tab is its own window to macOS. The tab now showing takes over the engine id of the one it replaced (`Coordinator+Tabs.swift`), so the tree doesn't change.

## Window switcher
A Carbon hotkey opens it. The Coordinator takes one frozen snapshot on its queue: the window server list, the Space of each window and the Accessibility titles. It also keeps the focus history. A pure `SwitcherState` in HyprKit handles all keys. While the overlay is open, `KeyGrabber`, an active event tap that needs only Accessibility, takes the keys, and a timer watches for the modifier release. A commit shows the Desktop with SpaceMover's native shortcut press, then raises the window.

## Throws
1. The Dock takes hold of the window (`CoreDockSendDragWindowMessage`).
2. Post the native ⌥N and wait for the Space to change.
3. Release the window (always), then confirm its Space.
4. Retile, then raise and activate the window: macOS focuses whatever was in front on that Desktop.

The fallback drags the titlebar: mouse-down on an empty spot, ⌥N, mouse-up, cursor back. A throw to a Desktop on another display moves the window by Accessibility. Focus follows the window. Details and failure cases are in [limitations](LIMITATIONS.md#moving-windows-between-spaces).

## Moving a Desktop
⌃⌥⇧N asks SkyLight to reorder the current Space (macOS 27+), then reads the order back. Trees are keyed by Space id, so layouts follow their Desktop.

## Private calls
Two private functions change state: the two above. Both work with SIP on, both may break in a macOS update, and both are checked afterwards. The other private calls only read.

## Desktop numbers
Numbers are global across displays. This is from how macOS behaves and is not verified on a multi-display Mac.

## Coordinates
Everything in the core is in top-left-origin points, the convention Accessibility uses. HyprPlatform converts from NSScreen's bottom-left frames with `y_top = primaryScreenHeight - (frame.origin.y + frame.height)`.

## Build
- Only Command Line Tools are used, no Xcode. `swift test` needs the Swift Testing flags that `mk/swift.mk` passes, so always build through `make`.
- Swift targets use Swift 5 language mode to avoid strict-concurrency friction with C callbacks.
- `make test` needs no system permissions and doesn't touch the real system.
