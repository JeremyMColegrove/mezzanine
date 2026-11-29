#if os(tvOS)
import AppCore
import AVFoundation
import AVKit
import MediaCore
import SwiftUI
import UIKit

/// Asks the TV for the playing video's mode (Dolby Vision, HDR10, the film's frame rate) through
/// its window's display manager, and gives the TV back to the system when the player goes. tvOS
/// switches only if "Match Content" allows it. The mode is asked for while the file opens, and
/// `gate` hears when the switch starts and ends, so the first play waits for it.
struct DisplayCriteriaHost: UIViewRepresentable {
    let criteria: AVDisplayCriteria?
    let gate: DisplaySwitchGate
    /// The player is leaving and the screen is black: give the TV its own mode back now, so it
    /// switches before Home shows rather than after.
    var releases = false

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.isUserInteractionEnabled = false
        view.gate = gate
        view.criteria = criteria
        if releases { view.giveBack() }
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        view.gate = gate
        view.criteria = criteria
        if releases { view.giveBack() }
    }

    static func dismantleUIView(_ view: HostView, coordinator: ()) {
        view.release()
    }

    final class HostView: UIView {
        private weak var appliedWindow: UIWindow?
        var gate: DisplaySwitchGate?
        private var switchObservers: [NSObjectProtocol] = []

        /// Nil between videos (the next episode opening) keeps the last mode, so the TV doesn't
        /// switch back and forth; the mode is given back only when the player goes.
        var criteria: AVDisplayCriteria? {
            didSet { if criteria != nil, criteria != oldValue { apply() } }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { apply() } else { release() }
        }

        /// Set once the mode has been given back: nothing more is asked for.
        private var givenBack = false

        private func apply() {
            guard !givenBack, let window, let criteria else { return }
            let manager = window.avDisplayManager
            if appliedWindow !== window { observeSwitches(of: manager) }
            appliedWindow = window
            StreamarrLog.signposter.emitEvent("TV mode requested")
            gate?.requested()
            manager.preferredDisplayCriteria = criteria
            if manager.isDisplayModeSwitchInProgress { gate?.began() }
        }

        /// The display manager's own word on when the TV is changing mode.
        private func observeSwitches(of manager: AVDisplayManager) {
            stopObserving()
            let center = NotificationCenter.default
            switchObservers = [
                center.addObserver(forName: .AVDisplayManagerModeSwitchStart, object: manager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.gate?.began() }
                },
                center.addObserver(forName: .AVDisplayManagerModeSwitchEnd, object: manager, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.gate?.ended() }
                },
            ]
        }

        private func stopObserving() {
            switchObservers.forEach(NotificationCenter.default.removeObserver)
            switchObservers = []
        }

        /// The TV's own mode back while the player is still on screen (black), with the switch
        /// reported to the gate as it was going in. Nothing to wait for if no mode was asked for.
        func giveBack() {
            guard !givenBack else { return }
            givenBack = true
            guard let window = appliedWindow else { return }
            let manager = window.avDisplayManager
            gate?.requested()
            manager.preferredDisplayCriteria = nil
            if manager.isDisplayModeSwitchInProgress { gate?.began() }
        }

        func release() {
            appliedWindow?.avDisplayManager.preferredDisplayCriteria = nil
            appliedWindow = nil
            stopObserving()
            gate?.ended()
        }
    }
}
#endif
