#if os(tvOS)
import SwiftUI
import UIKit

/// Apple TV: a click (the remote's Select) on the tab bar. On Apple TV moving focus onto a tab
/// selects it, so a click is always on the tab that's showing, and SwiftUI's tab view doesn't
/// report it. The shell uses it to return the tab to its first page, as choosing the tab that's
/// showing again does on the other devices (owner, 2026-12-01).
struct TabBarClickObserver: UIViewRepresentable {
    let onClick: () -> Void

    func makeUIView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.onClick = onClick
    }

    /// Finds the window's tab bar (the tab view's `UITabBarController`) and listens for Select on
    /// it, alongside the tab bar's own handling of the press.
    final class ObserverView: UIView {
        var onClick: () -> Void = {}
        private weak var tabBar: UITabBar?
        private var recognizer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                detach()
            } else {
                attach(attempts: 10)
            }
        }

        /// The tab bar controller may not be in the window yet on the first pass.
        private func attach(attempts: Int) {
            guard recognizer == nil, let window, attempts > 0 else { return }
            guard let bar = Self.tabBar(in: window.rootViewController) else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.attach(attempts: attempts - 1)
                }
                return
            }
            let tap = UITapGestureRecognizer(target: self, action: #selector(clicked))
            tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            tap.allowedTouchTypes = []
            // The tab bar still gets the press (focus moves into the page as usual).
            tap.cancelsTouchesInView = false
            bar.addGestureRecognizer(tap)
            tabBar = bar
            recognizer = tap
        }

        private func detach() {
            if let recognizer { tabBar?.removeGestureRecognizer(recognizer) }
            recognizer = nil
            tabBar = nil
        }

        @objc private func clicked() {
            onClick()
        }

        private static func tabBar(in controller: UIViewController?) -> UITabBar? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs.tabBar }
            for child in controller.children {
                if let bar = tabBar(in: child) { return bar }
            }
            return tabBar(in: controller.presentedViewController)
        }
    }
}
#endif
