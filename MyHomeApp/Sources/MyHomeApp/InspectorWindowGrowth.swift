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

    @State private var window: NSWindow?
    /// The page width to keep while the panel opens; nil once it is restored.
    @State private var keptWidth: CGFloat?
    @State private var grownBy: CGFloat = 0
    @State private var shiftedBy: CGFloat = 0

    private func isFullScreen(_ window: NSWindow) -> Bool { window.styleMask.contains(.fullScreen) }

    /// The panel is AppKit's inspector split item. Told to resize the split view (and so the window)
    /// while its siblings keep their width, AppKit slides the panel and moves the window's edge as one
    /// animation, the way a native Mac inspector opens. `grow`/`restore` stay as the fallback.
    // TEMP probe: ~1 s of per-frame samples after a toggle (window, inspector item, page).
    private static func probe(_ window: NSWindow, open: Bool) {
        let start = Date()
        func controllers(_ view: NSView?) -> [NSSplitViewController] {
            guard let view else { return [] }
            var found: [NSSplitViewController] = []
            if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
               controller.splitViewItems.contains(where: { $0.behavior == .inspector }) {
                found.append(controller)
            }
            return found + view.subviews.flatMap(controllers)
        }
        if open { probeOpens += 1 }
        if !open {
            AppLog.store.notice("panel-probe close minSize=\(Int(window.minSize.width), privacy: .public) contentMin=\(Int(window.contentMinSize.width), privacy: .public) fitting=\(Int(window.contentView?.fittingSize.width ?? -1), privacy: .public) winW=\(Int(window.frame.width), privacy: .public)")
        }
        func sample(_ label: String, _ elapsed: Double) {
            for controller in controllers(window.contentView) {
                guard let item = controller.splitViewItems.first(where: { $0.behavior == .inspector }),
                      let page = controller.splitViewItems.first(where: { $0.behavior != .inspector }) else { continue }
                let view = item.viewController.view
                let left = view.convert(view.bounds, to: nil).minX
                AppLog.store.notice("panel-probe \(label, privacy: .public) dt=\(String(format: "%.3f", elapsed), privacy: .public) winW=\(Int(window.frame.width), privacy: .public) page=\(Int(page.viewController.view.frame.width), privacy: .public) inspLeft=\(Int(left), privacy: .public) insp=\(Int(view.frame.width), privacy: .public) collapsed=\(item.isCollapsed, privacy: .public) minSize=\(Int(window.minSize.width), privacy: .public)")
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { timer in
            let elapsed = Date().timeIntervalSince(start)
            sample(open ? "open" : "close", elapsed)
            if elapsed > 1 { timer.invalidate() }
        }
        // Direct AppKit collapse on the second open, bypassing the SwiftUI binding.
        guard open, probeOpens == 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let item = controllers(window.contentView).first?.splitViewItems.first(where: { $0.behavior == .inspector })
            else { return }
            let collapseStart = Date()
            item.animator().isCollapsed = true
            Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { timer in
                let elapsed = Date().timeIntervalSince(collapseStart)
                sample("direct", elapsed)
                if elapsed > 1 { timer.invalidate() }
            }
        }
    }
    private static var probeOpens = 0

    private static func growWindowNatively(in view: NSView?) {
        guard let view else { return }
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
            for item in controller.splitViewItems where item.behavior == .inspector {
                item.collapseBehavior = .preferResizingSplitViewWithFixedSiblings
            }
        }
        view.subviews.forEach(growWindowNatively)
    }

    func body(content: Content) -> some View {
        content
            .background(WindowReader { found in
                window = found
                if let found {
                    onFullScreen(isFullScreen(found))
                    if MacTheme.inspectorGrowsWindow { Self.growWindowNatively(in: found.contentView) }
                }
            })
            .onChange(of: isPresented) { _, open in
                if let window { Self.probe(window, open: open) }
                guard MacTheme.inspectorGrowsWindow, let window, !isFullScreen(window) else { return }
                if open { keptWidth = pageWidth } else { restore(window) }
            }
            .onChange(of: pageWidth) { _, width in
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
        guard isPresented, keptWidth != nil, let window, !isFullScreen(window) else { return }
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

    private func resize(_ window: NSWindow, by amount: CGFloat) {
        guard amount > 0, let screen = window.screen?.visibleFrame else { return }
        guard let target = WindowGrowth.grown(window.frame, by: amount, within: screen) else {
            onCannotGrow()
            return
        }
        if target.width - window.frame.width < amount { onCannotGrow() }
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
