import AVFoundation
import MediaAccessibility

/// The system's accessibility media settings (Settings › Accessibility › Subtitles & Captioning,
/// and Audio Descriptions). App Store "Captions" and "Audio Descriptions" ask apps to respect
/// these by default; `AppSettings.playbackPreferences(for:system:)` applies them.
public struct SystemMediaAccessibility: Sendable, Equatable {
    /// "Closed Captions + SDH" (Mac: "Prefer closed captions and SDH"): subtitles on, SDH first.
    public var captionsOn: Bool
    /// SDH (dialogue plus sounds) over plain subtitles.
    public var prefersSDH: Bool
    /// Audio description tracks when a file has one.
    public var prefersAudioDescription: Bool

    public init(captionsOn: Bool = false, prefersSDH: Bool = false, prefersAudioDescription: Bool = false) {
        self.captionsOn = captionsOn
        self.prefersSDH = prefersSDH
        self.prefersAudioDescription = prefersAudioDescription
    }

    /// Read at each play, so a change in System Settings applies to the next title.
    public static var current: SystemMediaAccessibility {
        let captions = MACaptionAppearanceCopyPreferredCaptioningMediaCharacteristics(.user).takeRetainedValue() as? [String] ?? []
        let audible = MAAudibleMediaCopyPreferredCharacteristics().takeRetainedValue() as? [String] ?? []
        let captionsOn = MACaptionAppearanceGetDisplayType(.user) == .alwaysOn
        return SystemMediaAccessibility(
            captionsOn: captionsOn,
            prefersSDH: captionsOn || captions.contains(AVMediaCharacteristic.describesMusicAndSoundForAccessibility.rawValue),
            prefersAudioDescription: audible.contains(AVMediaCharacteristic.describesVideoForAccessibility.rawValue))
    }
}
