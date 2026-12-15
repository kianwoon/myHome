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
            // Quitting or closing with the panel open: put the window back first, so the saved frame
            // (and the next launch, which opens without the panel) is the window's own size.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                if let window { restore(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if let window, note.object as? NSWindow === window { restore(window) }
            }
    }

    /// While the panel is open, widen the window by whatever the page lost, so the panel's opening
    /// steps and a dragged divider never narrow the page. A resize the user makes by dragging the
    /// window's edge is theirs: the page width it leaves becomes the one to keep.
    private func grow(toKeep width: CGFloat) {
        guard isPresented, keptWidth != nil, let window, let screen = window.screen?.visibleFrame else { return }
        if window.inLiveResize {
            keptWidth = width
            return
        }
        guard let kept = keptWidth else { return }
        let missing = (kept - width).rounded()
        guard missing > 0 else { return }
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
