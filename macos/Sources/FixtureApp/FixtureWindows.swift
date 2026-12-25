import AppKit

/// Window whose Accessibility subrole is AXDialog, like a real alert/dialog.
final class DialogWindow: NSWindow {
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .dialog }
}

// Window dressing for the `--titlebar` variants; none of it touches controller state.
extension FixtureController {
    /// A plain container with a centred label, so the titlebar band (which full-size content
    /// extends under) is empty content, as in most real apps.
    func label(_ text: String) -> NSView {
        let container = NSView(frame: NSRect(origin: .zero, size: options.windowSize))
        let v = NSTextField(labelWithString: text)
        v.alignment = .center
        v.font = .systemFont(ofSize: 18, weight: .medium)
        v.sizeToFit()
        v.frame.origin = NSPoint(x: (container.bounds.width - v.frame.width) / 2,
                                 y: (container.bounds.height - v.frame.height) / 2)
        v.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        container.addSubview(v)
        return container
    }

    func applyTitlebar(_ w: NSWindow) {
        switch options.titlebar {
        case .standard, .tabs:
            break
        case .transparent:
            w.titlebarAppearsTransparent = true
        case .hidden:
            // Like a browser that draws its own chrome: every titlebar point hits a control.
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.contentView = NSButton(title: w.title, target: nil, action: nil)
        case .toolbar:
            let tb = NSToolbar(identifier: "hyprmac-fixture-toolbar")
            tb.delegate = self
            tb.displayMode = .iconOnly
            tb.allowsUserCustomization = false
            w.toolbar = tb
            w.toolbarStyle = .unified
        }
    }

    private static let toolbarButtons = ["back", "share", "settings"].map { NSToolbarItem.Identifier("fixture.\($0)") }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.toolbarButtons[0], .flexibleSpace, Self.toolbarButtons[1], Self.toolbarButtons[2]]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.toolbarButtons + [.flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        let name = id.rawValue.replacingOccurrences(of: "fixture.", with: "")
        item.label = name
        let symbol = ["back": "chevron.left", "share": "square.and.arrow.up", "settings": "gearshape"][name] ?? "circle"
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
        item.isBordered = true
        item.target = nil
        item.action = nil
        return item
    }
}
