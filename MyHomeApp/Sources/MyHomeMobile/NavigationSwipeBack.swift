import UIKit

/// A screen that hides the system navigation bar for its own back button (a room) would lose UIKit's
/// edge swipe back. This gives the navigation controller's pop gesture its own delegate, which lets it
/// begin whenever there is a screen to go back to (never on the root, where it would freeze the stack).
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
