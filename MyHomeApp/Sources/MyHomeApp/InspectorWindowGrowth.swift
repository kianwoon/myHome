// Opening the details panel grows the window instead of narrowing the page, so nothing on the
// page moves; closing it puts the window back. The page width before opening is kept, and the
// window is widened by whatever the panel took from it (its real width, divider included).
// Full screen is left alone. Switch: MacTheme.plist `window` `inspectorGrowsWindow`.
import AppKit
import MyHomeCore
import SwiftUI

struct InspectorWindowGrowth: ViewModifier {
    let isPresented: Bool
    /// The page's current width, measured beside the panel.
    let pageWidth: CGFloat

    @State private var window: NSWindow?
    /// The page width to keep while the panel opens; nil once it is restored.
    @State private var keptWidth: CGFloat?
    @State private var grownBy: CGFloat = 0
    @State private var shiftedBy: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window = $0 })
            .onChange(of: isPresented) { _, open in
                guard MacTheme.inspectorGrowsWindow, let window, !window.styleMask.contains(.fullScreen) else { return }
                if open { keptWidth = pageWidth } else { restore(window) }
            }
            .onChange(of: pageWidth) { _, width in grow(toKeep: width) }
    }

    /// While the panel opens, widen the window by what the page lost. Stops once the page is back
    /// to its kept width, so later resizes by the user are theirs.
    private func grow(toKeep width: CGFloat) {
        guard isPresented, let kept = keptWidth, let window, let screen = window.screen?.visibleFrame else { return }
        let missing = (kept - width).rounded()
        guard missing > 0 else {
            if grownBy > 0 { keptWidth = nil }
            return
        }
        guard let target = WindowGrowth.grown(window.frame, by: missing, within: screen) else { return }
        grownBy += target.width - window.frame.width
        shiftedBy += window.frame.minX - target.minX
        window.setFrame(target, display: true, animate: false)
    }

    private func restore(_ window: NSWindow) {
        keptWidth = nil
        guard grownBy > 0 else { return }
        window.setFrame(WindowGrowth.shrunk(window.frame, grownBy: grownBy, shiftedBy: shiftedBy),
                        display: true, animate: false)
        grownBy = 0
        shiftedBy = 0
    }
}

/// Hands back the NSWindow a SwiftUI view lives in.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Reader(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Reader: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let current = window
            DispatchQueue.main.async { self.found(current) }
        }
    }
}
