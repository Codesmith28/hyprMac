import CoreGraphics
import Foundation

/// Takes every key press while it runs, so none reaches the app in front or macOS's own shortcuts.
/// Needs only the Accessibility access hyprMac already has. Use on the main thread.
public final class KeyGrabber {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    fileprivate var onKey: ((CGKeyCode, KeyModifiers) -> Void)?

    public init() {}

    /// The modifiers held right now, whoever is receiving the keys.
    public static var heldModifiers: KeyModifiers { KeyModifiers(cgFlags: CGEventSource.flagsState(.combinedSessionState)) }

    /// `onKey` gets each press once; auto-repeats are swallowed. Returns false when macOS refuses the event tap.
    public func start(_ onKey: @escaping (CGKeyCode, KeyModifiers) -> Void) -> Bool {
        stop()
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                          callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<KeyGrabber>.fromOpaque(refcon).takeUnretainedValue()
            if SpaceKeyFilter.shouldReenable(type) {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown,
                  !SyntheticEventMarker.isSynthetic(userData: event.getIntegerValueField(.eventSourceUserData))
            else { return Unmanaged.passUnretained(event) }
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                me.onKey?(CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)), KeyModifiers(cgFlags: event.flags))
            }
            return nil
        }, userInfo: me) else {
            Log.input.error("window switcher: the key event tap could not be created")
            return false
        }
        self.tap = tap
        self.onKey = onKey
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    public func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        onKey = nil
    }

    deinit { stop() }
}
