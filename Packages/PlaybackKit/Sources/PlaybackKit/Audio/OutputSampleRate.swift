import AVFoundation
import Foundation
import MediaCore
import os
#if os(macOS)
import CoreAudio
#endif

/// Sets the audio output to the playing track's sample rate, so nothing on the way resamples it
/// (owner, 2026-11-28: for video and music alike). The session asks for a rate when a decoded track
/// starts (`match`) and gives it back when playback ends (`restore`).
@MainActor
public protocol OutputSampleRateControl: AnyObject {
    func match(_ hertz: Double)
    /// The original rate back, after a short delay (another title may start meanwhile).
    func restore()
    /// The original rate back now (passthrough audio is starting).
    func restoreNow()
}

public extension OutputSampleRateControl {
    func restoreNow() { restore() }
}

/// Which rate to set for a track of `rate` Hz on an output that takes `supported` (empty: unknown,
/// ask for the track's own). The track's rate if the output has it; else the same family (44.1 or
/// 48 kHz multiples), the lowest at or above it (an exact upsampling), else the highest below it.
/// Nil: no rate of the family, so leave the output as it is.
public enum SampleRateChoice {
    public static func choose(for rate: Double, supported: [ClosedRange<Double>]) -> Double? {
        guard rate > 0 else { return nil }
        if supported.isEmpty { return rate }
        func takes(_ value: Double) -> Bool { supported.contains { $0.contains(value) } }
        if takes(rate) { return rate }
        let base: Double = rate.truncatingRemainder(dividingBy: 11_025) == 0 ? 44_100 : 48_000
        let family = [0.5, 1, 2, 4, 8].map { base * $0 }.filter(takes)
        return family.first { $0 >= rate } ?? family.last
    }
}

/// The device's output (Core Audio's default output device on macOS, the audio session elsewhere).
/// Remembers the rate it found and puts it back a moment after playback ends, unless another
/// title starts meanwhile (episode to episode: no needless switch, which makes receivers drop out),
/// and at once when the app quits.
@MainActor
public final class SystemOutputSampleRate: OutputSampleRateControl {
    public static let shared = SystemOutputSampleRate()

    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.SampleRate")
    /// How long after playback ends the original rate comes back.
    static let restoreDelay: Duration = .seconds(4)

    private var original: (device: UInt32, rate: Double)?
    private var pendingRestore: Task<Void, Never>?
    private var quitObserver: NSObjectProtocol?

    private init() {
        #if os(macOS)
        // By name: PlaybackKit doesn't import AppKit.
        quitObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemOutputSampleRate.shared.restoreNow() }
        }
        #endif
    }

    public func match(_ hertz: Double) {
        pendingRestore?.cancel()
        pendingRestore = nil
        #if os(macOS)
        guard let device = Self.defaultOutputDevice(), let current = Self.nominalRate(device) else { return }
        if let original, original.device != device {
            // The output changed since (headphones plugged in): the old device gets its rate back.
            Self.setRate(original.rate, on: original.device)
            self.original = nil
        }
        guard let target = SampleRateChoice.choose(for: hertz, supported: Self.availableRates(device)), target != current else { return }
        if original == nil { original = (device, current) }
        if Self.setRate(target, on: device) {
            Self.logger.info("Output set to \(Int(target)) Hz for a \(Int(hertz)) Hz track (was \(Int(current)) Hz)")
        }
        #else
        let session = AVAudioSession.sharedInstance()
        guard let target = SampleRateChoice.choose(for: hertz, supported: []), target != session.sampleRate else { return }
        if original == nil { original = (0, session.sampleRate) }
        do {
            try session.setPreferredSampleRate(target)
            Self.logger.info("Preferred output rate \(Int(target)) Hz; the route gave \(Int(session.sampleRate)) Hz")
        } catch {
            Self.logger.error("Couldn't set the output rate: \(String(describing: error), privacy: .public)")
        }
        #endif
    }

    public func restore() {
        guard original != nil else { return }
        pendingRestore?.cancel()
        pendingRestore = Task { [weak self] in
            try? await Task.sleep(for: Self.restoreDelay)
            guard !Task.isCancelled else { return }
            self?.restoreNow()
        }
    }

    public func restoreNow() {
        pendingRestore?.cancel()
        pendingRestore = nil
        guard let original else { return }
        self.original = nil
        #if os(macOS)
        Self.setRate(original.rate, on: original.device)
        #else
        try? AVAudioSession.sharedInstance().setPreferredSampleRate(original.rate)
        #endif
        Self.logger.info("Output rate restored to \(Int(original.rate)) Hz")
    }

    #if os(macOS)
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    static func nominalRate(_ device: AudioDeviceID) -> Double? {
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = address(kAudioDevicePropertyNominalSampleRate)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : nil
    }

    static func availableRates(_ device: AudioDeviceID) -> [ClosedRange<Double>] {
        var address = address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &ranges) == noErr else { return [] }
        return ranges.filter { $0.mMinimum <= $0.mMaximum }.map { $0.mMinimum...$0.mMaximum }
    }

    @discardableResult
    static func setRate(_ rate: Double, on device: AudioDeviceID) -> Bool {
        var value = Float64(rate)
        var address = address(kAudioDevicePropertyNominalSampleRate)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
        if status != noErr { logger.error("Couldn't set the output to \(Int(rate)) Hz (status \(status))") }
        return status == noErr
    }
    #endif
}
