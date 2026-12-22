import CoreGraphics

/// Converts between Cocoa's bottom-left global coords and the top-left global coords
/// used by iTerm2 bounds. The conversion is its own inverse.
/// `primaryHeight` is the height of the primary (menu bar) display.
func flipped(_ r: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
}

func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let i = a.intersection(b)
    return i.isNull ? 0 : i.width * i.height
}

/// Index of the screen (Cocoa frames) holding most of `window` (top-left coords);
/// nil when the window is on none of them, e.g. on a disconnected display.
func bestScreenIndex(for window: CGRect, screens: [CGRect], primaryHeight: CGFloat) -> Int? {
    let cocoaFrame = flipped(window, primaryHeight: primaryHeight)
    let areas = screens.map { intersectionArea($0, cocoaFrame) }
    guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
    return best
}

/// Width of one tab on the shelf. A few sessions stay at `maxWidth` and leave the rest of the
/// shelf empty, the way a browser does. Enough sessions shrink together, then stop at `minWidth`
/// and the strip scrolls.
func tabWidth(
    available: CGFloat,
    count: Int,
    minWidth: CGFloat = tabMinWidth,
    maxWidth: CGFloat = tabMaxWidth
) -> CGFloat {
    guard count > 0, available > 0 else { return maxWidth }
    return min(maxWidth, max(minWidth, available / CGFloat(count)))
}
