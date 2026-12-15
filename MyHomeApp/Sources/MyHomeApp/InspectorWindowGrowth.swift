// Opening the details panel grows the window instead of narrowing the page; closing it puts the
// window back. The panel is AppKit's inspector split item, set to resize the window while the page
// keeps its width: opening, AppKit moves the window's edge and the panel as one animation. Closing,
// AppKit animates only the window's minimum width back down and leaves the frame wide, so the
// window's edge follows that minimum frame by frame, on AppKit's own clock. If the screen stops the
// window growing, the page is widened back by whatever the panel took (the fallback). Full screen
// never resizes: there the page keeps the panel's strip free instead (HomeWindow).
// Switch: MacTheme.plist `window` `inspectorGrowsWindow`.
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
    /// The panel has closed and the window is back at its own width.
    var onClosed: () -> Void = {}
    /// The window is closing: the panel must close with it.
    var onWindowClosed: () -> Void = {}
    /// The window has finished growing for the panel (or will not grow): work that redraws the
    /// window can start without stalling the slide.
    var onSettled: () -> Void = {}

    @State private var window: NSWindow?
    /// The page width to keep while the panel is open; nil once it is closed.
    @State private var keptWidth: CGFloat?
    /// The window's left edge before the panel opened (AppKit may move it left at the screen edge).
    @State private var openedFromX: CGFloat?
    /// The window's width before the panel opened: closing returns to exactly this.
    @State private var openedFromWidth: CGFloat?
    @State private var openedFromHeight: CGFloat?
    @State private var openedFromMaxY: CGFloat?
    /// The user resized the window while the panel was open: close takes off the panel's width instead.
    @State private var resizedWhileOpen = false
    /// The window has been put back for closing or quitting.
    @State private var tornDown = false
    /// Extra width added by the fallback (`grow`), on top of AppKit's own growth.
    @State private var fallbackGrowth: CGFloat = 0
    @State private var follower: FrameTicker?
    /// Watches the window grow on open, until it reaches its open width.
    @State private var opener: FrameTicker?

    private func isFullScreen(_ window: NSWindow) -> Bool { window.styleMask.contains(.fullScreen) }

    private static func inspectorItems(in view: NSView?) -> [NSSplitViewItem] {
        guard let view else { return [] }
        var found: [NSSplitViewItem] = []
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
            found += controller.splitViewItems.filter { $0.behavior == .inspector }
        }
        return found + view.subviews.flatMap(inspectorItems)
    }

    /// The panel resizes the window and leaves the page's width alone, as a native Mac inspector.
    private static func growWindowNatively(in view: NSView?) {
        for item in inspectorItems(in: view) {
            item.collapseBehavior = .preferResizingSplitViewWithFixedSiblings
        }
    }

    /// The width the open panel adds to the window: the panel, its divider, and any fallback growth.
    private func panelWidth(_ window: NSWindow) -> CGFloat {
        guard let view = Self.inspectorItems(in: window.contentView).first?.viewController.view else {
            return fallbackGrowth
        }
        let divider = (view.superview as? NSSplitView)?.dividerThickness ?? 0
        return view.frame.width + divider + fallbackGrowth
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
                // Closed along with the window: the window is already back at its own size.
                guard MacTheme.inspectorGrowsWindow, !tornDown, let window, !isFullScreen(window) else {
                    // Nothing grows: the panel's work can start on the next turn.
                    if open { DispatchQueue.main.async { onSettled() } }
                    return
                }
                if open, let view = window.contentView {
                    var last = Date(); let began = last
                    var probe: FrameTicker?
                    probe = FrameTicker(view: view) {
                        let now = Date()
                        AppLog.store.notice("panel-probe frame dt=\(Int(now.timeIntervalSince(last) * 1000), privacy: .public) w=\(Int(window.frame.width), privacy: .public) t=\(now.timeIntervalSince1970, privacy: .public)")
                        last = now
                        if now.timeIntervalSince(began) > 0.7 { probe?.stop(); probe = nil }
                    }
                }
                if open {
                    // Opened again mid-close: stop shrinking; the window's left edge stays the one from before.
                    stopFollowing()
                    keptWidth = pageWidth
                    if openedFromX == nil {
                        openedFromX = window.frame.minX
                        openedFromWidth = window.frame.width
                        openedFromHeight = window.frame.height
                        openedFromMaxY = window.frame.maxY
                    }
                    watchOpen(window)
                } else {
                    stopWatchingOpen()
                    followClose(window)
                }
            }
            .onChange(of: pageWidth) { _, width in grow(toKeep: width) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { note in
                if let window, note.object as? NSWindow === window, isPresented { resizedWhileOpen = true }
            }
            // The window is reused when reopened after a close: once it is on screen again, the panel
            // goes back to resizing the window.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                guard let window, note.object as? NSWindow === window, tornDown,
                      window.occlusionState.contains(.visible) else { return }
                tornDown = false
                if MacTheme.inspectorGrowsWindow { Self.growWindowNatively(in: window.contentView) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
                if let window, note.object as? NSWindow === window { onFullScreen(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                guard let window, note.object as? NSWindow === window else { return }
                onFullScreen(false)
                // Closed in full screen: the window comes back at its grown size; put it back now.
                if !isPresented, openedFromWidth != nil { finishClose(window, at: closedFrame(window)) }
            }
            // Quitting or closing with the panel open: put the window back first, so the saved frame
            // (and the next launch, which opens without the panel) is the window's own size.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                if let window, !isFullScreen(window) { restoreNow(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                guard let window, note.object as? NSWindow === window else { return }
                if !isFullScreen(window) { restoreNow(window) }
                // The window is reused when reopened: it comes back without the panel, as a new launch does.
                onWindowClosed()
            }
    }

    /// Fallback while the panel is open: if the page lost width (the screen stopped AppKit growing
    /// the window, or a dragged divider), widen the window by it. A resize the user makes by dragging
    /// the window's edge is theirs: the page width it leaves becomes the one to keep.
    private func grow(toKeep width: CGFloat) {
        guard isPresented, follower == nil, let window, !isFullScreen(window) else { return }
        if window.inLiveResize {
            keptWidth = width
            onKeptWidth(width)
            return
        }
        guard let kept = keptWidth else { return }
        let missing = (kept - width).rounded()
        guard missing > 0, let screen = window.screen?.visibleFrame else { return }
        guard let target = WindowGrowth.grown(window.frame, by: missing, within: screen) else {
            onCannotGrow()
            return
        }
        if target.width - window.frame.width < missing { onCannotGrow() }
        fallbackGrowth += target.width - window.frame.width
        window.setFrame(target, display: true, animate: false)
    }

    /// The window's own frame once the panel's width is taken back off.
    private func closedFrame(_ window: NSWindow) -> CGRect {
        let frame = window.frame
        // AppKit's growth only ever changes the width (and x at the screen edge). A changed height
        // or top means the user resized: a drag, a zoom, a tile.
        let userResized = resizedWhileOpen || openedFromHeight.map { $0 != frame.height } ?? false
            || openedFromMaxY.map { $0 != frame.maxY } ?? false
        let width = userResized ? max(frame.width - panelWidth(window), 0)
            : (openedFromWidth ?? max(frame.width - panelWidth(window), 0))
        // Only AppKit's own move at the screen edge is undone, never a move the user made.
        let shift = userResized ? 0 : openedFromX.map { $0 - frame.minX } ?? 0
        let x = frame.minX + (shift > 0 && shift <= frame.width - width ? shift : 0)
        return CGRect(x: x, y: frame.minY, width: width, height: frame.height)
    }

    /// Closing: AppKit lowers the window's minimum width over its collapse animation; move the edge
    /// with it on every display frame, then land on the exact closed frame. It keeps holding until
    /// `Glow.macPanel.closeTimeout`, so a close made while the opening still animates lands too; if
    /// the minimum never comes down (an AppKit change), the window is put back at the timeout. A move
    /// or resize the user starts meanwhile is theirs: the follow stops and sets nothing.
    private func followClose(_ window: NSWindow) {
        stopFollowing()
        // No open recorded here (the panel was already open when the window appeared, or it opened in
        // full screen): the window never grew for it, so closing leaves the window's size alone.
        guard openedFromWidth != nil else { return finishClose(window, at: nil) }
        guard let view = window.contentView else { return finishClose(window, at: closedFrame(window)) }
        let start = window.frame
        let end = closedFrame(window)
        let began = Date()
        let timeout = MacTheme.look?.macPanel.closeTimeout ?? 0
        let tolerance = CGFloat(MacTheme.look?.macPanel.settleTolerance ?? 0)
        var lastSet = start
        var collapseStarted = false
        follower = FrameTicker(view: view) {
            let frame = window.frame
            // A move counts as the user's only while a mouse button is down: AppKit moves the window
            // itself at the screen edge when a close interrupts the opening.
            let moved = abs(frame.minX - lastSet.minX) >= tolerance || abs(frame.minY - lastSet.minY) >= tolerance
            let userMoved = moved && NSEvent.pressedMouseButtons != 0
            if window.inLiveResize || userMoved { return finishClose(window, at: nil) }
            let minimum = window.minSize.width
            if Date().timeIntervalSince(began) > timeout {
                if minimum > end.width {
                    AppLog.store.notice("panel: window minimum stayed \(Int(minimum), privacy: .public); restored at once")
                }
                return finishClose(window, at: end)
            }
            // AppKit raises the minimum when its collapse animation starts; the frames before that
            // still report the open panel's low minimum and must not snap the window shut.
            if minimum > end.width + tolerance { collapseStarted = true }
            guard collapseStarted else { return }
            // Only ever narrows: when AppKit has already shrunk the window itself, never widen it back.
            let width = min(max(minimum, end.width), frame.width)
            guard abs(frame.width - width) >= tolerance else { return }
            let travel = max(start.width - end.width, 1)
            let progress = min(max((start.width - width) / travel, 0), 1)
            let x = start.minX + (end.minX - start.minX) * progress
            lastSet = CGRect(x: x, y: start.minY, width: width, height: start.height)
            window.setFrame(lastSet, display: true, animate: false)
        }
    }

    /// Opening: reports `onSettled` once the window has grown by the panel's width, or at
    /// `Glow.macPanel.closeTimeout` when it cannot grow that far (the screen's edge, the fallback).
    private func watchOpen(_ window: NSWindow) {
        stopWatchingOpen()
        guard let view = window.contentView, let from = openedFromWidth else { return onSettled() }
        let began = Date()
        let timeout = MacTheme.look?.macPanel.closeTimeout ?? 0
        let tolerance = CGFloat(MacTheme.look?.macPanel.settleTolerance ?? 0)
        opener = FrameTicker(view: view) {
            let target = from + panelWidth(window)
            let grown = abs(window.frame.width - target) < tolerance
            if grown || Date().timeIntervalSince(began) > timeout {
                stopWatchingOpen()
                onSettled()
            }
        }
    }

    private func stopWatchingOpen() {
        opener?.stop()
        opener = nil
    }

    private func finishClose(_ window: NSWindow, at frame: CGRect?) {
        stopFollowing()
        if let frame { window.setFrame(frame, display: true, animate: false) }
        keptWidth = nil
        openedFromX = nil
        openedFromWidth = nil
        openedFromHeight = nil
        openedFromMaxY = nil
        resizedWhileOpen = false
        fallbackGrowth = 0
        onClosed()
    }

    private func stopFollowing() {
        follower?.stop()
        follower = nil
    }

    /// Quit or close with the panel open (or mid-close): back to the window's own size at once.
    /// The panel stops resizing the window first: tearing the window down collapses it, and AppKit
    /// would otherwise take its width off a second time, saving a window too narrow by the panel.
    private func restoreNow(_ window: NSWindow) {
        // Closing the window and quitting both land here; only the first may take the panel off.
        guard !tornDown, isPresented || follower != nil else { return }
        tornDown = true
        for item in Self.inspectorItems(in: window.contentView) { item.collapseBehavior = .default }
        // Nothing recorded to go back to: the window never grew for this panel.
        finishClose(window, at: openedFromWidth == nil ? nil : closedFrame(window))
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

/// Calls `tick` on every display frame of the view's screen, until stopped.
final class FrameTicker: NSObject {
    private let tick: () -> Void
    private var link: CADisplayLink?

    init(view: NSView, tick: @escaping () -> Void) {
        self.tick = tick
        super.init()
        let link = view.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) { tick() }

    func stop() {
        link?.invalidate()
        link = nil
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
