import AppCore
import PlaybackKit
import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Hosts the playing engine's layer (AVPlayerLayer, MPV's Metal layer, the native display layer),
/// and under it the layer of the stream that will take over (`PlayerModel.standbyVideoLayer`):
/// in a window already, so its first frame is up when it does. Keeps both sized to the view.
struct VideoSurface {
    let layer: CALayer?
    let standbyLayer: CALayer?
    let attached: () -> Void
    let standbyAttached: () -> Void
    /// Hands over the view as the session's `DisplayCutter` (nil when it goes).
    var cutter: ((any DisplayCutter)?) -> Void = { _ in }
}

/// The layer bookkeeping shared by the AppKit and UIKit host views.
@MainActor
final class LayerSlots {
    private(set) var main: CALayer?
    private(set) var standby: CALayer?

    /// Returns which layers are new. The standby layer becomes the main one when a switch
    /// completes: it stays where it is, and the old main layer above it goes, so the cut is the
    /// top layer disappearing. (Moving it to the top took it out of the tree and put it back,
    /// which can cost a video layer a frame.)
    func set(main: CALayer?, standby: CALayer?, in host: CALayer?) -> (main: Bool, standby: Bool)? {
        guard main !== self.main || standby !== self.standby else { return nil }
        // No implicit fade as layers come and go: a handover must be a cut, in one frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let keep: [CALayer] = [main, standby].compactMap { $0 }
        for old in [self.main, self.standby].compactMap({ $0 }) where !keep.contains(where: { $0 === old }) {
            old.removeFromSuperlayer()
        }
        let changed = (main: main !== self.main, standby: standby !== self.standby)
        self.main = main
        self.standby = standby
        if let host {
            if let standby, standby.superlayer !== host { host.insertSublayer(standby, at: 0) }
            if let main, main.superlayer !== host { host.addSublayer(main) }   // on top
            // Both already there, the wrong way round: the hidden one moves under.
            if let main, let standby, let layers = host.sublayers,
               let top = layers.firstIndex(where: { $0 === main }), let under = layers.firstIndex(where: { $0 === standby }),
               under > top {
                host.insertSublayer(standby, below: main)
            }
        }
        return changed
    }

    /// The cut: the standby layer is the main one now, and the old main layer goes.
    func promoteStandby(in host: CALayer?) -> Bool {
        guard let standby else { return false }
        return set(main: standby, standby: nil, in: host) != nil
    }

    func layout(bounds: CGRect, scale: CGFloat) {
        for layer in [main, standby].compactMap({ $0 }) {
            PlayerModel.layoutVideo(layer, bounds: bounds, scale: scale)
        }
    }
}

/// The host views' `DisplayCutter`: a display link that asks, for each upcoming refresh, whether
/// to cut there, then runs the switch and swaps the layers inside that refresh's callback, so the
/// change is in the frame drawn for that refresh.
@MainActor
final class CutDriver: NSObject {
    private struct Pending {
        let isCut: @MainActor (TimeInterval) -> Bool
        let perform: @MainActor () -> Bool
        let deadline: TimeInterval
        let done: CheckedContinuation<Bool, Never>
    }
    private var link: CADisplayLink?
    private var pending: Pending?
    /// Makes a display link calling `refresh(_:)` on this driver; nil without a window.
    var makeLink: (CutDriver) -> CADisplayLink? = { _ in nil }
    /// Swaps the layers (the standby on screen alone).
    var swap: () -> Void = {}

    func cut(timeout: TimeInterval, when isCut: @escaping @MainActor (TimeInterval) -> Bool,
             perform: @escaping @MainActor () -> Bool) async -> Bool {
        finish(false)   // a cut still waiting is replaced
        guard let link = makeLink(self) else { return false }
        self.link = link
        return await withCheckedContinuation { done in
            pending = Pending(isCut: isCut, perform: perform, deadline: CACurrentMediaTime() + timeout, done: done)
            link.add(to: .main, forMode: .common)
        }
    }

    @objc func refresh(_ link: CADisplayLink) {
        guard let pending else { return finish(false) }
        guard CACurrentMediaTime() < pending.deadline else { return finish(false) }
        guard pending.isCut(link.targetTimestamp) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if pending.perform() { swap() }
        CATransaction.commit()
        finish(true)
    }

    /// Stops waiting (the view leaving its window, say).
    func finish(_ result: Bool) {
        link?.invalidate()
        link = nil
        let waiting = pending
        pending = nil
        waiting?.done.resume(returning: result)
    }
}

#if os(macOS)
extension VideoSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> HostView {
        let view = HostView()
        update(view)
        return view
    }

    func updateNSView(_ view: HostView, context: Context) {
        update(view)
    }

    @MainActor private func update(_ view: HostView) {
        view.attached = attached
        view.standbyAttached = standbyAttached
        view.setLayers(main: layer, standby: standbyLayer)
        if view.registeredCutter == nil {
            view.registeredCutter = cutter
            cutter(view)
        }
    }

    static func dismantleNSView(_ view: HostView, coordinator: ()) {
        view.cutDriver.finish(false)
        view.registeredCutter?(nil)
    }

    final class HostView: NSView, DisplayCutter {
        var attached: () -> Void = {}
        var standbyAttached: () -> Void = {}
        var registeredCutter: (((any DisplayCutter)?) -> Void)?
        private let slots = LayerSlots()
        lazy var cutDriver: CutDriver = {
            let driver = CutDriver()
            driver.makeLink = { [weak self] driver in
                guard let self, self.window != nil else { return nil }
                return self.displayLink(target: driver, selector: #selector(CutDriver.refresh(_:)))
            }
            driver.swap = { [weak self] in self?.promoteStandby() }
            return driver
        }()

        func cut(timeout: TimeInterval, when isCut: @escaping @MainActor (TimeInterval) -> Bool,
                 perform: @escaping @MainActor () -> Bool) async -> Bool {
            await cutDriver.cut(timeout: timeout, when: isCut, perform: perform)
        }

        private func promoteStandby() {
            guard slots.promoteStandby(in: layer) else { return }
            relayout()
            if window != nil { attached() }
        }

        func setLayers(main: CALayer?, standby: CALayer?) {
            guard let changed = slots.set(main: main, standby: standby, in: layer) else { return }
            relayout()
            if window != nil {
                if changed.main, main != nil { attached() }
                if changed.standby, standby != nil { standbyAttached() }
            }
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            relayout()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            relayout()
            if window != nil, slots.main != nil { attached() }
            if window != nil, slots.standby != nil { standbyAttached() }
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            relayout()
        }

        private func relayout() {
            slots.layout(bounds: bounds, scale: window?.backingScaleFactor ?? 2)
        }
    }
}
#else
extension VideoSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        update(view)
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        update(view)
    }

    @MainActor private func update(_ view: HostView) {
        view.attached = attached
        view.standbyAttached = standbyAttached
        view.setLayers(main: layer, standby: standbyLayer)
        if view.registeredCutter == nil {
            view.registeredCutter = cutter
            cutter(view)
        }
    }

    static func dismantleUIView(_ view: HostView, coordinator: ()) {
        view.cutDriver.finish(false)
        view.registeredCutter?(nil)
    }

    final class HostView: UIView, DisplayCutter {
        var attached: () -> Void = {}
        var standbyAttached: () -> Void = {}
        var registeredCutter: (((any DisplayCutter)?) -> Void)?
        private let slots = LayerSlots()
        lazy var cutDriver: CutDriver = {
            let driver = CutDriver()
            driver.makeLink = { [weak self] driver in
                guard let self, self.window != nil else { return nil }
                return CADisplayLink(target: driver, selector: #selector(CutDriver.refresh(_:)))
            }
            driver.swap = { [weak self] in self?.promoteStandby() }
            return driver
        }()

        func cut(timeout: TimeInterval, when isCut: @escaping @MainActor (TimeInterval) -> Bool,
                 perform: @escaping @MainActor () -> Bool) async -> Bool {
            await cutDriver.cut(timeout: timeout, when: isCut, perform: perform)
        }

        private func promoteStandby() {
            guard slots.promoteStandby(in: layer) else { return }
            relayout()
            if window != nil { attached() }
        }

        func setLayers(main: CALayer?, standby: CALayer?) {
            guard let changed = slots.set(main: main, standby: standby, in: layer) else { return }
            relayout()
            if window != nil {
                if changed.main, main != nil { attached() }
                if changed.standby, standby != nil { standbyAttached() }
            }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            relayout()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            relayout()
            if window != nil, slots.main != nil { attached() }
            if window != nil, slots.standby != nil { standbyAttached() }
        }

        private func relayout() {
            slots.layout(bounds: bounds, scale: traitCollection.displayScale > 0 ? traitCollection.displayScale : 2)
        }
    }
}
#endif
