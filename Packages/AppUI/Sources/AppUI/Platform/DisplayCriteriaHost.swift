#if os(tvOS)
import AVFoundation
import AVKit
import MediaCore
import SwiftUI
import UIKit

/// Asks the TV for the playing video's mode (Dolby Vision, HDR10, the film's frame rate) through
/// its window's display manager, and gives the TV back to the system when the player goes. tvOS
/// switches only if "Match Content" allows it.
struct DisplayCriteriaHost: UIViewRepresentable {
    let criteria: AVDisplayCriteria?

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.isUserInteractionEnabled = false
        view.criteria = criteria
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        view.criteria = criteria
    }

    static func dismantleUIView(_ view: HostView, coordinator: ()) {
        view.release()
    }

    final class HostView: UIView {
        private weak var appliedWindow: UIWindow?

        /// Nil between videos (the next episode opening) keeps the last mode, so the TV doesn't
        /// switch back and forth; the mode is given back only when the player goes.
        var criteria: AVDisplayCriteria? {
            didSet { if criteria != nil, criteria != oldValue { apply() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { apply() } else { release() }
        }

        private func apply() {
            guard let window, let criteria else { return }
            appliedWindow = window
            StreamarrLog.signposter.emitEvent("TV mode requested")
            window.avDisplayManager.preferredDisplayCriteria = criteria
        }

        func release() {
            appliedWindow?.avDisplayManager.preferredDisplayCriteria = nil
            appliedWindow = nil
        }
    }
}
#endif
