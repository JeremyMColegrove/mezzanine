#if os(tvOS)
import AVFoundation
import AVKit
import UIKit

/// Apple TV "Match Content" (Settings › Video and Audio): whether the TV may switch to each
/// video's dynamic range and frame rate. tvOS reports one switch for both and applies only the
/// parts the user turned on, so a request can always carry both.
enum DisplayMatching {
    @MainActor
    static var isEnabled: Bool {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        return window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false
    }
}
#endif
