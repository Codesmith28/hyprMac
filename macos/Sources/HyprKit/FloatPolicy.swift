import CoreGraphics
import HyprPlatform

/// Krohnkite-style "small windows float". Pure: decides from the size a window had when
/// hyprMac FIRST saw it and the thresholds.
public enum FloatPolicy {
    /// True when the window should float for its size.
    /// A zero threshold disables that axis; a size exactly at the threshold tiles.
    public static func shouldFloat(firstSeenSize size: CGSize, config: Config) -> Bool {
        isSmall(size, minWidth: config.floatMinWidth, minHeight: config.floatMinHeight)
    }

    /// `rules.float_title`: true when `title` is non-empty and matches a pattern.
    public static func matchesFloatTitle(_ title: String?, config: Config) -> Bool {
        guard let title, !title.isEmpty else { return false }
        return config.rules.floatTitleMatcher.matches(title)
    }

    public static func isSmall(_ size: CGSize, minWidth: Double, minHeight: Double) -> Bool {
        (minWidth > 0 && Double(size.width) < minWidth) || (minHeight > 0 && Double(size.height) < minHeight)
    }
}
