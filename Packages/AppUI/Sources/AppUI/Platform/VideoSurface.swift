import AppCore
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
}

/// The layer bookkeeping shared by the AppKit and UIKit host views.
@MainActor
private final class LayerSlots {
    private(set) var main: CALayer?
    private(set) var standby: CALayer?

    /// Returns which layers are new. The standby layer becomes the main one when a switch
    /// completes: it is moved, not re-added.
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
        if let standby { host?.insertSublayer(standby, at: 0) }
        if let main { host?.addSublayer(main) }   // on top
        return changed
    }

    func layout(bounds: CGRect, scale: CGFloat) {
        for layer in [main, standby].compactMap({ $0 }) {
            PlayerModel.layoutVideo(layer, bounds: bounds, scale: scale)
        }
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

    private func update(_ view: HostView) {
        view.attached = attached
        view.standbyAttached = standbyAttached
        view.setLayers(main: layer, standby: standbyLayer)
    }

    final class HostView: NSView {
        var attached: () -> Void = {}
        var standbyAttached: () -> Void = {}
        private let slots = LayerSlots()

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

    private func update(_ view: HostView) {
        view.attached = attached
        view.standbyAttached = standbyAttached
        view.setLayers(main: layer, standby: standbyLayer)
    }

    final class HostView: UIView {
        var attached: () -> Void = {}
        var standbyAttached: () -> Void = {}
        private let slots = LayerSlots()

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
