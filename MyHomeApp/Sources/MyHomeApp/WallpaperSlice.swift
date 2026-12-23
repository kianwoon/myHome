// One picture behind the whole Mac window. The page, the sidebar, the details panel and the command bar
// each draw their own background, so each shows its own part of one shared canvas and no seam appears.
//
// The canvas is as high as the window and as wide as the window with the details panel open. Opening the
// panel then only uncovers the strip that was already laid out, and nothing moves behind the tiles.
import AppKit
import MyHomeCore
import SwiftUI

/// The canvas's width, shared by every slice of the main window.
@MainActor
final class WallpaperCanvas {
    static let shared = WallpaperCanvas()
    static let didChange = Notification.Name("MyHomeWallpaperCanvasDidChange")

    /// The strip the panel adds to the window, and what the panel is doing (set by `HomeWindow`).
    private var strip: CGFloat = 0
    private var panelOpen = false
    private var panelMoving = false
    private var windowWidth: CGFloat = 0
    private(set) var width: CGFloat = 0

    /// Whether the window is full screen: it cannot grow there, so the canvas is the window.
    private var fullScreen = false

    /// The panel's state changed. The canvas may only grow here (the first time the strip is known):
    /// anything else would move the picture behind the tiles.
    func panel(strip: CGFloat, open: Bool, moving: Bool) {
        self.strip = strip
        panelOpen = open
        panelMoving = moving
        set(max(width, needed))
    }

    /// The window's width, from any slice as it is placed.
    func window(width: CGFloat, fullScreen: Bool) {
        guard width != windowWidth || fullScreen != self.fullScreen else { return }
        windowWidth = width
        self.fullScreen = fullScreen
        // Resized by the panel sliding: hold the canvas still. Resized by the user: follow.
        set(panelMoving ? max(self.width, needed) : needed)
    }

    private var needed: CGFloat {
        guard windowWidth > 0 else { return 0 }
        return windowWidth + (panelOpen || panelMoving || fullScreen ? 0 : strip)
    }

    private func set(_ next: CGFloat) {
        guard next != width else { return }
        width = next
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

/// This view's part of the canvas.
struct WallpaperSlice: NSViewRepresentable {
    let image: CGImage

    func makeNSView(context: Context) -> WallpaperSliceView { WallpaperSliceView() }
    func updateNSView(_ view: WallpaperSliceView, context: Context) { view.image = image }
}

final class WallpaperSliceView: NSView {
    private let picture = CALayer()
    private var observers: [NSObjectProtocol] = []

    var image: CGImage? {
        didSet { if image !== oldValue { place { self.picture.contents = self.image } } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.minificationFilter = .trilinear
        layer?.addSublayer(picture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used from a nib") }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// A backdrop never takes a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        place()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard window != nil else { return }
        let centre = NotificationCenter.default
        // A column that slides moves this view without laying it out again: follow every view above.
        var above: NSView? = self
        while let view = above {
            view.postsFrameChangedNotifications = true
            observers.append(centre.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
            above = view.superview
        }
        observers.append(centre.addObserver(forName: WallpaperCanvas.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        })
        place()
    }

    /// Puts the picture where the canvas is, seen from this view: from the window's left edge, over its
    /// full height (title bar included).
    private func place(_ change: () -> Void = {}) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        change()
        guard let window else { return }
        let size = window.frame.size
        WallpaperCanvas.shared.window(width: size.width, fullScreen: window.styleMask.contains(.fullScreen))
        let canvas = NSRect(x: 0, y: 0, width: max(WallpaperCanvas.shared.width, size.width), height: size.height)
        let frame = convert(canvas, from: nil)
        if picture.frame != frame { picture.frame = frame }
    }
}
