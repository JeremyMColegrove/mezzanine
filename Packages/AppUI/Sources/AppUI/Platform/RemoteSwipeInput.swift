#if os(tvOS)
import SwiftUI
import UIKit

/// Apple TV: the Siri Remote's touch surface and its left/right clicks, told apart. SwiftUI's move
/// command can't (a swipe and an edge click both arrive as one "left" or "right"), and scrubbing
/// needs the touches themselves. The recognizers sit on the window, which every touch and press
/// passes through whatever has focus; they never cancel or delay anything, so focus and the
/// rest of the remote work as before. The player decides (through the closures) when to act.
struct RemoteSwipeInput: UIViewRepresentable {
    enum Pan {
        case began
        /// Horizontal movement since the last event, and the finger's speed (points per second).
        case changed(dx: CGFloat, velocity: CGFloat)
        case ended(velocity: CGFloat)
        case cancelled
    }

    /// Whether to follow a horizontal swipe, asked as it starts.
    let shouldPan: () -> Bool
    let pan: (Pan) -> Void
    /// A finger landed on the touch surface (to catch a gliding scrub).
    let touchDown: () -> Void
    /// A click on the left (−1) or right (+1) edge, or an arrow on another remote.
    let arrow: (Int) -> Void
    /// A click in the middle (select). SwiftUI sees it too; the player keeps the two from both acting.
    let select: () -> Void
    /// Back (Menu). SwiftUI sees it too (`onExitCommand`); this one is seen even while a system
    /// menu is open, which closes it.
    let back: () -> Void

    func makeUIView(context: Context) -> InputView {
        let view = InputView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: InputView, context: Context) {
        view.shouldPan = shouldPan
        view.pan = pan
        view.touchDown = touchDown
        view.arrow = arrow
        view.select = select
        view.back = back
    }

    static func dismantleUIView(_ view: InputView, coordinator: ()) {
        view.detach()
    }

    final class InputView: UIView {
        var shouldPan: () -> Bool = { false }
        var pan: (Pan) -> Void = { _ in }
        var touchDown: () -> Void = {}
        var arrow: (Int) -> Void = { _ in }
        var select: () -> Void = {}
        var back: () -> Void = {}
        private var recognizers: [UIGestureRecognizer] = []
        private weak var attachedWindow: UIWindow?
        private var lastX: CGFloat = 0
        private lazy var gate = Gate(owner: self)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== attachedWindow else { return }
            detach()
            guard let window else { return }
            attachedWindow = window

            let panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            panRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]

            // Only notices the touch, then fails at once: a recognizer that stays recognized for
            // the whole touch (a zero-length long press) kept the click from reaching the player.
            let touchRecognizer = TouchWatcher { [weak self] in self?.touchDown() }
            touchRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            touchRecognizer.allowedPressTypes = []

            let selectRecognizer = UITapGestureRecognizer(target: self, action: #selector(selected))
            selectRecognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            selectRecognizer.allowedTouchTypes = []

            let backRecognizer = UITapGestureRecognizer(target: self, action: #selector(backPressed))
            backRecognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            backRecognizer.allowedTouchTypes = []

            let left = UITapGestureRecognizer(target: self, action: #selector(leftClicked))
            left.allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue)]
            left.allowedTouchTypes = []
            let right = UITapGestureRecognizer(target: self, action: #selector(rightClicked))
            right.allowedPressTypes = [NSNumber(value: UIPress.PressType.rightArrow.rawValue)]
            right.allowedTouchTypes = []

            let all: [UIGestureRecognizer] = [panRecognizer, touchRecognizer, selectRecognizer, backRecognizer, left, right]
            for recognizer in all {
                recognizer.cancelsTouchesInView = false
                recognizer.delaysTouchesBegan = false
                recognizer.delaysTouchesEnded = false
                recognizer.delegate = gate
                window.addGestureRecognizer(recognizer)
            }
            recognizers = all
        }

        func detach() {
            for recognizer in recognizers { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizers = []
            attachedWindow = nil
        }

        @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
            let x = recognizer.translation(in: recognizer.view).x
            let velocity = recognizer.velocity(in: recognizer.view).x
            switch recognizer.state {
            case .began:
                lastX = x
                pan(.began)
            case .changed:
                pan(.changed(dx: x - lastX, velocity: velocity))
                lastX = x
            case .ended:
                pan(.ended(velocity: velocity))
            case .cancelled, .failed:
                pan(.cancelled)
            default:
                break
            }
        }

        @objc private func selected() {
            select()
        }
        @objc private func backPressed() {
            back()
        }

        @objc private func leftClicked() { arrow(-1) }
        @objc private func rightClicked() { arrow(1) }

        /// Only mostly-sideways swipes, and only when the player wants them.
        fileprivate func panShouldBegin(_ recognizer: UIPanGestureRecognizer) -> Bool {
            let velocity = recognizer.velocity(in: recognizer.view)
            return abs(velocity.x) > abs(velocity.y) && shouldPan()
        }
    }

    /// Reports a finger landing on the touch surface and steps aside (fails), so it never holds
    /// on to a touch or a press.
    private final class TouchWatcher: UIGestureRecognizer {
        let onTouch: () -> Void

        init(onTouch: @escaping () -> Void) {
            self.onTouch = onTouch
            super.init(target: nil, action: nil)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            onTouch()
            state = .failed
        }
    }

    /// The recognizers' delegate (a separate object: UIView has a method of the same name).
    private final class Gate: NSObject, UIGestureRecognizerDelegate {
        weak var owner: InputView?

        init(owner: InputView) {
            self.owner = owner
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            return owner?.panShouldBegin(pan) ?? false
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
#endif
