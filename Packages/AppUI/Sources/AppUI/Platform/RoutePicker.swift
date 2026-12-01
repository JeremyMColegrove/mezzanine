#if os(iOS)
import AVKit
import DesignSystem
import SwiftUI
import UIKit

/// AirPlay and Bluetooth: the system's output picker, on Now Playing (iPhone, iPad). The music
/// engine plays through the audio session, so the route chosen here is where it goes.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(Palette.text)
        view.activeTintColor = UIColor(Palette.accent)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
