import Foundation
import MediaCore
import os
#if os(macOS)
import CoreAudio
#endif

/// Tells the engines when the sound goes somewhere else: the default output device changed
/// (headphones or a USB DAC plugged in, AirPods connected, another output picked), or the same
/// device switched jacks (Intel Macs list headphones as a data source of the built-in output).
///
/// An `AVSampleBufferAudioRenderer` doesn't reliably carry on by itself after this: it may go
/// silent until it is flushed and fed again. So the sample-rate control first sets the new device
/// to the playing track's rate (and gives the old one its rate back), and once that has settled,
/// `didChange` is posted on the main queue for the engines to re-send their audio.
///
/// macOS only; on iOS and tvOS the audio session follows the route and the renderer flushes itself
/// when it must (`WasFlushedAutomatically`, which the engines handle too).
@MainActor
public enum AudioOutputMonitor {
    public static let didChange = Notification.Name("PlaybackKit.AudioOutputMonitor.didChange")

    private static let logger = Logger(subsystem: AppLog.subsystem, category: "PlaybackKit.AudioOutput")

    #if os(macOS)
    private static var started = false
    private static var device: AudioDeviceID?
    private static var watchedSource: (device: AudioDeviceID, block: AudioObjectPropertyListenerBlock)?
    #endif

    /// Starts listening (once; later calls do nothing).
    public static func start() {
        #if os(macOS)
        guard !started else { return }
        started = true
        device = SystemOutputSampleRate.defaultOutputDevice()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated { AudioOutputMonitor.defaultDeviceChanged() }
        }
        if status != noErr { logger.error("Couldn't watch the default output (status \(status))") }
        watchSource(of: device)
        #endif
    }

    #if os(macOS)
    private static func defaultDeviceChanged() {
        let now = SystemOutputSampleRate.defaultOutputDevice()
        guard now != device else { return }
        device = now
        watchSource(of: now)
        changed("default output device changed")
    }

    /// The jack (data source) of `device`, which changes when headphones go in on some Macs.
    private static func watchSource(of device: AudioDeviceID?) {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        if let watchedSource {
            AudioObjectRemovePropertyListenerBlock(watchedSource.device, &address, .main, watchedSource.block)
            self.watchedSource = nil
        }
        guard let device, AudioObjectHasProperty(device, &address) else { return }
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { AudioOutputMonitor.changed("output jack changed") }
        }
        if AudioObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
            watchedSource = (device, block)
        }
    }

    private static func changed(_ reason: String) {
        logger.info("Audio output: \(reason, privacy: .public)")
        let rate = SystemOutputSampleRate.shared
        rate.outputDeviceChanged()
        Task {
            await rate.settled()
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
    #endif
}
