import CoreGraphics

/// Synthetic keyboard input, posted at the HID tap like a real keypress.
enum Keys {
    /// ANSI digit-row virtual keycodes.
    static let digit: [Int: CGKeyCode] = [1: 18, 2: 19, 3: 20, 4: 21, 5: 23, 6: 22, 7: 26, 8: 28, 9: 25]

    static func post(_ key: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
            pump(0.03)
        }
    }

    /// ⌥N (native "Switch to Desktop N") or ⌥⇧N (hyprMac throw).
    static func option(_ n: Int, shift: Bool = false) {
        guard let k = digit[n] else { return }
        post(k, flags: shift ? [.maskAlternate, .maskShift] : [.maskAlternate])
    }

    /// A human-like ⌥⇧N: ⌥ then ⇧ go down as separate flagsChanged events, the digit is
    /// pressed and released, and ⌥⇧ stay held `hold` seconds after the key-up before they are
    /// released (also on early exit). This is what a person's hands do; the single-event
    /// `option(_:shift:)` is not.
    static func throwHeld(_ n: Int, hold: Double = 0.3) {
        guard let k = digit[n] else { return }
        modifier(optionKey, .maskAlternate)
        modifier(shiftKey, [.maskAlternate, .maskShift])
        defer {
            modifier(shiftKey, .maskAlternate)
            modifier(optionKey, [])
        }
        post(k, flags: [.maskAlternate, .maskShift])
        pump(hold)
    }

    /// A quick ⌥Tab, ⌥ going down and up as its own events (the window switcher acts on its release).
    static func optionTab() {
        modifier(optionKey, .maskAlternate)
        post(48, flags: .maskAlternate) // kVK_Tab
        modifier(optionKey, [])
    }

    private static let optionKey: CGKeyCode = 58, shiftKey: CGKeyCode = 56 // kVK_Option, kVK_Shift

    /// The modifiers are `flags` from now on; `key` is the one that went down or up.
    private static func modifier(_ key: CGKeyCode, _ flags: CGEventFlags) {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true) else { return }
        e.type = .flagsChanged
        e.flags = flags
        e.post(tap: .cghidEventTap)
        pump(0.03)
    }

    /// Current cursor position (top-left global points).
    static var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Switch to user Space `n` and wait for the transition to finish.
    /// Waits for any running transition first: ⌥N during an animation is dropped.
    static func switchToSpace(_ n: Int) -> Bool {
        let spaces = Spaces.allUserSpaces
        guard n >= 1, n <= min(9, spaces.count) else { return false }
        Spaces.waitSettled()
        if Spaces.activeSpace() == spaces[n - 1] { return true }
        option(n)
        return Spaces.waitActive(spaces[n - 1], timeout: 5)
    }
}
