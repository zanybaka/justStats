import CoreGraphics

/// Shared popover layout constants (TECHSPEC §8: fixed width as a shared
/// constant, height computed dynamically from content — Stats precedent).
enum PopoverLayout {
    /// Fixed popover content width in points. All popover content (VOL-004
    /// volume rows, later sections) pins itself to this width; only height
    /// is driven by the SwiftUI content.
    static let contentWidth: CGFloat = 340

    /// Room kept free below the popover's content: the arrow, the gap to the menu bar
    /// and a margin above the screen's lower edge (Dock).
    static let screenMargin: CGFloat = 40
    /// Never cap the content below this, even on a tiny screen.
    static let minContentHeight: CGFloat = 240

    /// Tallest the popover content may be. `PopoverController` refreshes it from the
    /// status item's screen before every open, and the SwiftUI content scrolls beyond it.
    /// A popover taller than the space under the menu bar is shifted sideways by AppKit
    /// (and snaps back under the icon when it later shrinks), so content must never exceed
    /// it. Written and read on the main thread only.
    nonisolated(unsafe) static var maxContentHeight: CGFloat = 600

    /// The content height budget for a screen whose usable area (below the menu bar, above
    /// the Dock — `NSScreen.visibleFrame`) is `visibleHeight` points tall.
    static func maxContentHeight(forVisibleHeight visibleHeight: CGFloat) -> CGFloat {
        max(minContentHeight, visibleHeight - screenMargin)
    }
}
