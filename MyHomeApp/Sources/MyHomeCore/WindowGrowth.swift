// How the Mac window makes room for the details panel without narrowing the page: the window
// grows to the right by the panel's width and, where the screen edge stops it, moves left for
// the rest. Pure geometry, so it is unit-tested; the app applies it to its NSWindow.
import CoreGraphics
import Foundation

public enum WindowGrowth {
    /// `frame` made `extra` points wider inside `visible` (the screen's usable area, same
    /// coordinates). The left edge stays put while there is room on the right; past the screen
    /// edge the window moves left. Never wider than `visible`. nil when it cannot get wider at all.
    public static func grown(_ frame: CGRect, by extra: CGFloat, within visible: CGRect) -> CGRect? {
        let width = min(frame.width + extra, visible.width)
        guard width > frame.width else { return nil }
        let x = max(min(frame.minX, visible.maxX - width), visible.minX)
        return CGRect(x: x, y: frame.minY, width: width, height: frame.height)
    }

    /// Undoes a growth: `frame` narrowed by `grownBy` and moved right by `shiftedBy`, the amounts
    /// the earlier `grown` call added, so the window returns to where it was.
    public static func shrunk(_ frame: CGRect, grownBy: CGFloat, shiftedBy: CGFloat) -> CGRect {
        CGRect(x: frame.minX + shiftedBy, y: frame.minY,
               width: max(frame.width - grownBy, 0), height: frame.height)
    }
}

extension MacTheme {
    public static let windowKey = "window"
    public static let inspectorGrowsWindowKey = "inspectorGrowsWindow"

    /// Whether opening the details panel grows the window (MacTheme.plist `window`
    /// `inspectorGrowsWindow`). Off when the plist or the key is missing.
    public static let inspectorGrowsWindow: Bool = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
              let data = try? Data(contentsOf: url) else { return false }
        return inspectorGrowsWindow(from: data)
    }()

    public static func inspectorGrowsWindow(from data: Data) -> Bool {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let window = root[windowKey] as? [String: Any] else { return false }
        return window[inspectorGrowsWindowKey] as? Bool ?? false
    }
}
