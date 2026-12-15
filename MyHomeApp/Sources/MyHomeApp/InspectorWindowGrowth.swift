// Opening the details panel grows the window instead of narrowing the page; closing it puts the
// window back. The page width before opening is kept, and the window is widened by whatever the panel
// takes from it as it slides in (HomeWindow pins the page's content to that width meanwhile, so no
// tile moves). Full screen never resizes: there the page keeps the panel's strip free instead
// (HomeWindow). Switch: MacTheme.plist `window` `inspectorGrowsWindow`.
import AppKit
import MyHomeCore
import SwiftUI

struct InspectorWindowGrowth: ViewModifier {
    let isPresented: Bool
    /// The page's current width, measured beside the panel.
    let pageWidth: CGFloat
    /// Full screen entered or left, for this window only.
    var onFullScreen: (Bool) -> Void = { _ in }
    /// The page width now kept, after the user resized the window with the panel open.
    var onKeptWidth: (CGFloat) -> Void = { _ in }
    /// The screen stopped the window short of the room the panel needs: the page must re-wrap
    /// rather than keep its width, or tiles would sit hidden under the panel.
    var onCannotGrow: () -> Void = {}
    /// The width the panel will take as it opens (its last width, else its ideal one).
    var panelWidth: CGFloat = 0
    /// Seconds the panel slides for (HomeWindow animates the panel on the same timing); nil = no slide.
    var slideDuration: Double?

    @State private var window: NSWindow?
    /// The window's edge is moving with the panel: page-width changes meanwhile are the slide's own.
    @State private var sliding = false
    @State private var latestPageWidth: CGFloat = 0
    /// The page width to keep while the panel opens; nil once it is restored.
    @State private var keptWidth: CGFloat?
    @State private var grownBy: CGFloat = 0
    @State private var shiftedBy: CGFloat = 0

    private func isFullScreen(_ window: NSWindow) -> Bool { window.styleMask.contains(.fullScreen) }

    func body(content: Content) -> some View {
        content
            .background(WindowReader { found in
                window = found
                if let found { onFullScreen(isFullScreen(found)) }
            })
            .onChange(of: isPresented) { _, open in
                guard MacTheme.inspectorGrowsWindow, let window, !isFullScreen(window) else { return }
                if open {
                    keptWidth = pageWidth
                    slideOpen(window)
                } else {
                    restore(window, animated: true)
                }
            }
            .onChange(of: pageWidth) { _, width in
                latestPageWidth = width
                // TEMP motion trace (remove after the slide-in fix).
                if let window {
                    AppLog.store.notice("panel-trace t=\(Date().timeIntervalSince1970, privacy: .public) open=\(isPresented, privacy: .public) page=\(Int(width), privacy: .public) winX=\(Int(window.frame.minX), privacy: .public) winW=\(Int(window.frame.width), privacy: .public)")
                }
                grow(toKeep: width)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
                if let window, note.object as? NSWindow === window { onFullScreen(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                guard let window, note.object as? NSWindow === window else { return }
                onFullScreen(false)
                // Closed in full screen: the window comes back at its grown size; put it back now.
                if !isPresented { restore(window) }
            }
            // Quitting or closing with the panel open: put the window back first, so the saved frame
            // (and the next launch, which opens without the panel) is the window's own size.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                if let window, !isFullScreen(window) { restore(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if let window, note.object as? NSWindow === window, !isFullScreen(window) { restore(window) }
            }
    }

    /// While the panel is open, widen the window by whatever the page lost, so the panel's opening
    /// steps and a dragged divider never narrow the page. A resize the user makes by dragging the
    /// window's edge is theirs: the page width it leaves becomes the one to keep.
    private func grow(toKeep width: CGFloat) {
        guard isPresented, !sliding, keptWidth != nil, let window, !isFullScreen(window) else { return }
        if window.inLiveResize {
            keptWidth = width
            onKeptWidth(width)
            return
        }
        guard let kept = keptWidth else { return }
        let missing = (kept - width).rounded()
        guard missing > 0 else { return }
        resize(window, by: missing)
    }

    /// Opening: move the window's right edge out by the panel's width on the panel's own timing, so
    /// the panel rides the edge and the page neither narrows nor jumps. Any shortfall left when the
    /// slide ends (a panel wider than expected) is topped up by `grow`.
    // TEMP probe: is the panel an NSSplitViewItem whose collapse behaviour we can set?
    private func probeSplit(_ view: NSView?) {
        guard let view else { return }
        if let split = view as? NSSplitView {
            let controller = split.delegate as? NSSplitViewController
            AppLog.store.notice("panel-probe split=\(String(describing: type(of: split)), privacy: .public) subviews=\(split.arrangedSubviews.count, privacy: .public) controller=\(controller.map { String(describing: type(of: $0)) } ?? "nil", privacy: .public)")
            controller?.splitViewItems.enumerated().forEach { index, item in
                AppLog.store.notice("panel-probe item=\(index, privacy: .public) behavior=\(item.behavior.rawValue, privacy: .public) collapse=\(item.collapseBehavior.rawValue, privacy: .public) collapsed=\(item.isCollapsed, privacy: .public) width=\(Int(item.viewController.view.frame.width), privacy: .public)")
            }
        }
        view.subviews.forEach(probeSplit)
    }

    private func slideOpen(_ window: NSWindow) {
        probeSplit(window.contentView)
        guard let slideDuration, panelWidth > 0 else { return }
        sliding = true
        resize(window, by: panelWidth, over: slideDuration) {
            sliding = false
            grow(toKeep: latestPageWidth)
        }
    }

    private func resize(_ window: NSWindow, by amount: CGFloat, over duration: Double? = nil,
                        completion: @escaping () -> Void = {}) {
        guard amount > 0, let screen = window.screen?.visibleFrame else { return completion() }
        guard let target = WindowGrowth.grown(window.frame, by: amount, within: screen) else {
            onCannotGrow()
            return completion()
        }
        if target.width - window.frame.width < amount { onCannotGrow() }
        grownBy += target.width - window.frame.width
        shiftedBy += window.frame.minX - target.minX
        setFrame(window, target, over: duration, completion: completion)
    }

    private func restore(_ window: NSWindow, animated: Bool = false) {
        keptWidth = nil
        guard grownBy > 0 else { return }
        let target = WindowGrowth.shrunk(window.frame, grownBy: grownBy, shiftedBy: shiftedBy)
        grownBy = 0
        shiftedBy = 0
        setFrame(window, target, over: animated ? slideDuration : nil)
    }

    /// One eased move of the window's frame (the same curve as the panel's slide), or an instant one.
    private func setFrame(_ window: NSWindow, _ target: CGRect, over duration: Double?,
                          completion: @escaping () -> Void = {}) {
        guard let duration else {
            window.setFrame(target, display: true, animate: false)
            return completion()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(target, display: true)
        } completionHandler: {
            completion()
        }
    }
}

/// The details panel's column widths from config; the system's own widths when none is set.
struct PanelColumnWidth: ViewModifier {
    let panel: MacGlowLook.MacPanel?

    func body(content: Content) -> some View {
        if let panel {
            content.inspectorColumnWidth(min: CGFloat(panel.minWidth), ideal: CGFloat(panel.idealWidth),
                                         max: CGFloat(panel.maxWidth))
        } else {
            content
        }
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
