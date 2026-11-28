import CoreMedia
import Foundation
import Testing
import VideoToolbox
@testable import PlaybackKit
#if os(macOS)
import AppKit
#endif

/// The native engine beyond the shared contract: frames really reach the screen, every audio
/// codec in the fixtures decodes, plans are honoured, and it survives abuse.
@MainActor
@Suite("Native engine", .serialized)
struct NativeEngineTests {
    func loaded(_ file: String, plan: PlaybackPlan? = nil, startAt: TimeInterval = 0) async throws -> NativeEngine {
        try #require(Fixtures.exists(file), "Missing \(file). Run scripts/make-fixtures.sh first.")
        let engine = NativeEngine(muted: true)
        try await engine.load(PlayerSource(url: Fixtures.media(file), plan: plan), startAt: startAt)
        return engine
    }

    #if os(macOS)
    /// The layer only displays frames inside a window.
    func show(_ engine: NativeEngine) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.wantsLayer = true
        engine.displayLayer.frame = window.contentView?.bounds ?? .zero
        window.contentView?.layer?.addSublayer(engine.displayLayer)
        window.orderFrontRegardless()
        return window
    }

    @Test(arguments: ["audio_flac.mkv", "multi_track.mkv", "h264_aac.mp4", "hevc_hvc1.mp4", "hevc_hdr10.mkv", "av1.mkv"])
    func displaysFrames(_ file: String) async throws {
        if file == "av1.mkv", !VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) { return }
        let engine = NativeEngine(muted: true)
        let window = show(engine)
        try await engine.load(PlayerSource(url: Fixtures.media(file)), startAt: 0)
        defer { window.close() }
        engine.play()
        try await waitUntil("playing past 0.6 s") { engine.currentTime >= 0.6 }
        let renderer = engine.displayLayer.sampleBufferRenderer
        #expect(renderer.status != .failed, "\(renderer.error.map { "\($0)" } ?? "")")
        let frame = try #require(renderer.displayedPixelBuffer(), "no frame displayed")
        // The displayed buffer is already converted for this screen, so its colour tags say nothing
        // about the stream; VideoFormatTests checks decoded frames for that.
        #expect(CVPixelBufferGetWidth(frame) == 1280)
    }

    /// Frames enqueued while the layer is outside a window are never shown; `redisplay()` re-enqueues
    /// from the current position once it is in one.
    @Test func redisplayAfterTheLayerMovesIntoAWindow() async throws {
        let engine = try await loaded("multi_track.mkv", startAt: 0.5)
        let window = show(engine)
        defer { window.close() }
        await engine.redisplay()
        #expect(abs(engine.currentTime - 0.5) < 0.15)
        try await waitUntil("a frame is shown") { engine.displayLayer.sampleBufferRenderer.displayedPixelBuffer() != nil }
        #expect(engine.state == .paused)
    }

    #endif

    @Test(arguments: [("audio_ac3.mkv", "ac3"), ("audio_eac3.mkv", "eac3"), ("audio_truehd.mkv", "truehd"),
                      ("audio_dts.mkv", "dts"), ("audio_flac.mkv", "flac"), ("h264_aac.mp4", "aac")])
    func decodesAudio(_ file: String, codec: String) async throws {
        let engine = try await loaded(file)
        #expect(engine.availableAudioTracks.map(\.codec) == [codec])
        #expect(engine.selectedAudioTrack == engine.availableAudioTracks.first?.id)
        engine.play()
        // Playback only advances while both streams are buffered, so this needs decoded audio.
        try await waitUntil("playing past 1 s with \(codec)") { engine.currentTime >= 1 && engine.state == .playing }
        let status = try #require(engine.pipelineStatus)
        #expect(status.bufferedUntil > 1.5)
    }

    // MARK: Step 3: audio

    /// AC3 and EAC3 go to the renderer compressed (the system bitstreams or decodes them).
    @Test(arguments: ["audio_ac3.mkv", "audio_eac3.mkv"])
    func dolbyAudioIsHandedOverCompressed(_ file: String) async throws {
        let engine = try await loaded(file)
        #expect(engine.audioIsCompressed)
        engine.play()
        try await waitUntil("playing past 1 s") { engine.currentTime >= 1 && engine.state == .playing }
        #expect(engine.audioRenderer.status != .failed, "\(engine.audioRenderer.error.map { "\($0)" } ?? "")")
        #expect(engine.audioRenderer.error == nil)
    }

    @Test func thePlanCanTurnCompressionOff() async throws {
        let plan = PlaybackPlan(engine: .native, compressedAudio: [])
        let engine = try await loaded("audio_eac3.mkv", plan: plan)
        #expect(!engine.audioIsCompressed)
        engine.play()
        try await waitUntil("decoded EAC3 plays") { engine.currentTime >= 1 && engine.state == .playing }
    }

    @Test(arguments: ["audio_truehd.mkv", "audio_dts.mkv", "audio_flac.mkv"])
    func otherAudioIsDecoded(_ file: String) async throws {
        let engine = try await loaded(file)
        #expect(!engine.audioIsCompressed)
    }

    @Test func seeksWithCompressedAudio() async throws {
        let engine = try await loaded("audio_eac3.mkv")
        for target in [1.3, 0.4, 1.0] {
            await engine.seek(to: target)
            #expect(abs(engine.currentTime - target) < 0.15)
        }
        engine.play()
        try await waitUntil("plays on") { engine.currentTime >= 1.4 && engine.state == .playing }
        #expect(engine.audioRenderer.status != .failed)
    }

    /// Records the states and times seen while `duration` passes.
    func watch(_ engine: NativeEngine, for duration: TimeInterval) async throws -> (states: Set<String>, times: [TimeInterval]) {
        var states: Set<String> = []
        var times: [TimeInterval] = []
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            states.insert("\(engine.state)")
            times.append(engine.currentTime)
            try await Task.sleep(for: .milliseconds(20))
        }
        return (states, times)
    }

    /// Switching audio tracks while playing restarts only the audio: the video and the clock keep going.
    @Test func audioSwitchDoesNotInterruptThePicture() async throws {
        let engine = try await loaded("multi_track.mkv")
        let tracks = engine.availableAudioTracks
        try #require(tracks.count == 2)
        engine.play()
        try await waitUntil("playing") { engine.currentTime >= 0.2 && engine.state == .playing }
        engine.selectAudioTrack(tracks[1].id)          // AAC → AC3 (compressed)
        #expect(engine.audioIsCompressed)
        let (states, times) = try await watch(engine, for: 0.6)
        #expect(states == ["playing"], "states during the switch: \(states)")
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 }, "time never goes back")
        #expect((times.last ?? 0) - (times.first ?? 0) > 0.4, "time kept moving")
        engine.selectAudioTrack(tracks[0].id)
        #expect(!engine.audioIsCompressed)
        let back = try await watch(engine, for: 0.4)
        #expect(back.states == ["playing"])
        #expect(engine.audioRenderer.status != .failed)
    }

    @Test func audioDelayChangeWhilePlayingKeepsThePicture() async throws {
        let engine = try await loaded("multi_track.mkv")
        engine.play()
        try await waitUntil("playing") { engine.currentTime >= 0.2 && engine.state == .playing }
        engine.setAudioDelay(-0.2)
        let (states, times) = try await watch(engine, for: 0.6)
        #expect(states == ["playing"])
        #expect((times.last ?? 0) - (times.first ?? 0) > 0.4)
    }

    @Test func switchingAudioWhilePausedThenPlaying() async throws {
        let engine = try await loaded("multi_track.mkv", startAt: 0.8)
        engine.selectAudioTrack(engine.availableAudioTracks[1].id)
        #expect(engine.state == .paused)
        #expect(abs(engine.currentTime - 0.8) < 0.15)
        engine.play()
        try await waitUntil("plays the new track") { engine.currentTime >= 1.3 && engine.state == .playing }
    }

    /// A conversion plan for a file that turns out not to be profile 7 plays it as HEVC (the real
    /// conversion is tested on Art's RPUs and live in AppCoreTests).
    @Test func profile7ConversionNeedsAProfile7File() async throws {
        let plan = PlaybackPlan(engine: .native, video: VideoPlan(streamID: "v", dolbyVision: .convertToProfile8, output: .dolbyVision))
        let engine = NativeEngine(muted: true)
        defer { engine.stop() }
        try await engine.load(PlayerSource(url: Fixtures.media("hevc_hdr10.mkv"), plan: plan), startAt: 0)
        #expect(engine.openInfo?.convertsProfile7 == false)
        #expect(engine.openInfo?.isDolbyVision == false)
        #expect(engine.state == .paused)
    }

    @Test func notAMediaFile() async throws {
        let engine = NativeEngine(muted: true)
        await #expect(throws: PlaybackError.self) {
            try await engine.load(PlayerSource(url: Fixtures.media("sidecar.en.srt")), startAt: 0)
        }
    }

    @Test func manySeeksInARowEndWhereTheLastOneWent() async throws {
        let engine = try await loaded("multi_track.mkv")
        engine.play()
        for target in [1.7, 0.1, 1.2, 0.0, 1.9, 0.6, 1.4, 0.3, 1.0, 0.8] {
            await engine.seek(to: target)
            #expect(abs(engine.currentTime - target) < 0.15, "after seeking to \(target)")
        }
        try await waitUntil("plays on") { engine.currentTime >= 1.0 && engine.state == .playing }
    }

    @Test func seeksStartedTogetherAllReturn() async throws {
        let engine = try await loaded("multi_track.mkv")
        async let first: Void = engine.seek(to: 0.5)
        async let second: Void = engine.seek(to: 1.5)
        _ = await (first, second)
        #expect(engine.state == .paused)
    }

    @Test func stopWhileLoadingThrowsAndLeavesItIdle() async throws {
        let engine = NativeEngine(muted: true)
        let load = Task { try await engine.load(PlayerSource(url: Fixtures.media("multi_track.mkv")), startAt: 0) }
        await Task.yield()
        engine.stop()
        await #expect(throws: (any Error).self) { try await load.value }
        #expect(engine.state == .idle)
        // And it still works afterwards.
        try await engine.load(PlayerSource(url: Fixtures.media("audio_flac.mkv")), startAt: 0)
        engine.play()
        try await waitUntil("plays after the interrupted load") { engine.currentTime >= 0.5 }
    }

    @Test func loadingAnotherFileReplacesTheFirst() async throws {
        let engine = try await loaded("multi_track.mkv")
        engine.play()
        try await waitUntil("first file plays") { engine.currentTime >= 0.3 }
        try await engine.load(PlayerSource(url: Fixtures.media("hevc_hdr10.mkv")), startAt: 1)
        #expect(engine.state == .paused)
        #expect(abs(engine.currentTime - 1) < 0.15)
        #expect(engine.availableSubtitleTracks.isEmpty)
        engine.play()
        try await waitUntil("second file plays") { engine.currentTime >= 1.4 }
    }

    @Test func audioDelayKeepsPlaying() async throws {
        let engine = try await loaded("multi_track.mkv")
        engine.setAudioDelay(0.25)
        #expect(engine.audioDelay == 0.25)
        engine.play()
        try await waitUntil("plays with an audio delay") { engine.currentTime >= 0.8 }
    }

    @Test func embeddedTrackMetadata() async throws {
        let engine = try await loaded("multi_track.mkv")
        #expect(engine.availableAudioTracks.map(\.language) == ["eng", "fre"])
        #expect(engine.availableAudioTracks.map(\.codec) == ["aac", "ac3"])
        #expect(engine.availableSubtitleTracks.map(\.codec) == ["ass", "subrip"])
        #expect(!engine.drawsSubtitles)
        #expect(engine.openInfo?.videoCodec == "h264")
        #expect(engine.openInfo?.isDolbyVision == false)
    }
}

@Suite struct HEVCParameterSetTests {
    static let vps: [UInt8] = [0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x01, 0x60]
    static let sps: [UInt8] = [0x42, 0x01, 0x01, 0x01, 0x60, 0x00]
    static let pps: [UInt8] = [0x44, 0x01, 0xC1, 0x72]
    static let slice: [UInt8] = [0x26, 0x01, 0xAF, 0x09, 0x40]
    static let prefixSEI: [UInt8] = [0x4E, 0x01, 0x05, 0x10]

    /// An hvcC header (23 bytes) with no arrays, as the Dolby demo MKVs have.
    static let emptyRecord = Data([0x01, 0x02, 0x20, 0x00, 0x00, 0x00, 0x90, 0x00, 0x00, 0x00, 0x00, 0x00, 0xB7,
                                   0xF0, 0x00, 0xFC, 0xFD, 0xFA, 0xFA, 0x00, 0x00, 0x0F, 0x00])

    static func accessUnit(_ units: [[UInt8]]) -> [UInt8] {
        units.flatMap { [0, 0, 0, UInt8($0.count)] + $0 }
    }

    @Test func emptyRecordIsIncomplete() {
        #expect(!HEVCParameterSets.isComplete(Self.emptyRecord))
        #expect(HEVCParameterSets.units(inConfiguration: Self.emptyRecord)?.isEmpty == true)
        #expect(HEVCParameterSets.nalLengthSize(Self.emptyRecord) == 4)
    }

    @Test func rebuildsTheRecordFromInBandUnits() throws {
        let unit = Self.accessUnit([Self.vps, Self.sps, Self.pps, Self.prefixSEI, Self.slice])
        let found = try #require(HEVCParameterSets.units(inAccessUnit: unit, nalLengthSize: 4))
        #expect(found.map(\.type) == [32, 33, 34])
        let record = try #require(HEVCParameterSets.configuration(header: Self.emptyRecord, units: found))
        #expect(HEVCParameterSets.isComplete(record))
        #expect(record.prefix(22) == Self.emptyRecord.prefix(22), "the header (profile, level, length size) is kept")
        let units = try #require(HEVCParameterSets.units(inConfiguration: record))
        #expect(units.map(\.unit) == [Self.vps, Self.sps, Self.pps])
    }

    @Test func repeatedUnitsAreStoredOnce() throws {
        let unit = Self.accessUnit([Self.vps, Self.sps, Self.pps, Self.vps, Self.sps, Self.pps])
        let found = try #require(HEVCParameterSets.units(inAccessUnit: unit, nalLengthSize: 4))
        let record = try #require(HEVCParameterSets.configuration(header: Self.emptyRecord, units: found))
        #expect(try #require(HEVCParameterSets.units(inConfiguration: record)).count == 3)
    }

    @Test func incompleteOrMalformedInput() {
        #expect(HEVCParameterSets.configuration(header: Self.emptyRecord, units: [(32, Self.vps), (33, Self.sps)]) == nil)
        #expect(HEVCParameterSets.units(inAccessUnit: [0, 0, 0, 50, 0x40, 0x01], nalLengthSize: 4) == nil)
        #expect(HEVCParameterSets.units(inAccessUnit: Self.slice, nalLengthSize: 0) == nil)
        #expect(HEVCParameterSets.units(inConfiguration: Data([0x01, 0x02])) == nil)
        #expect(!HEVCParameterSets.isComplete(Data([0x00] + [UInt8](repeating: 0, count: 22))))
    }
}

@Suite struct DolbyVisionBoxTests {
    @Test func profile5And8Boxes() {
        let p5 = VideoFormat.DolbyVisionConfiguration(versionMajor: 1, versionMinor: 0, profile: 5, level: 6, rpuPresent: true,
                                                      enhancementLayerPresent: false, baseLayerPresent: true, compatibility: 0).box
        #expect(p5.name == "dvcC")
        #expect([UInt8](p5.data.prefix(5)) == [0x01, 0x00, 0x0A, 0x35, 0x00])
        #expect(p5.data.count == 24)
        let p8 = VideoFormat.DolbyVisionConfiguration(versionMajor: 1, versionMinor: 0, profile: 8, level: 6, rpuPresent: true,
                                                      enhancementLayerPresent: false, baseLayerPresent: true, compatibility: 1).box
        #expect(p8.name == "dvvC")
        #expect([UInt8](p8.data.prefix(5)) == [0x01, 0x00, 0x10, 0x35, 0x10])
    }
}

@Suite struct ASSTextTests {
    @Test(arguments: [
        ("0,0,Default,,0,0,0,,Hello", "Hello"),
        ("12,0,Default,Bob,10,10,20,,Hi, there", "Hi, there"),
        ("plain text", "plain text"),
    ])
    func dialogueText(line: String, text: String) {
        #expect(TextSubtitleDecoder.dialogueText(line) == text)
    }

    @Test func overridesAndBreaks() {
        let text = TextSubtitleDecoder.attributed("{\\an8}{\\i1}Italic{\\i0} and {\\b1}bold{\\b0}\\Nnext\\hline ")
        #expect(text.plain == "Italic and bold\nnext\u{00A0}line")
        let italic = text.attributed.runs.first { $0.inlinePresentationIntent == .emphasized }
        #expect(italic.map { String(text.attributed[$0.range].characters) } == "Italic")
        let bold = text.attributed.runs.first { $0.inlinePresentationIntent == .stronglyEmphasized }
        #expect(bold.map { String(text.attributed[$0.range].characters) } == "bold")
    }
}

@Suite struct AudioLayoutTests {
    @Test func fiveOneSideMapsToCoreAudioBits() {
        // FL FR FC LFE SL SR (FFmpeg bits 0, 1, 2, 3, 9, 10).
        let layout = AudioDecoder.channelLayout(channels: 6, mask: 0b110_0000_1111)
        #expect(layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelBitmap)
        #expect(layout.mChannelBitmap == [.bit_Left, .bit_Right, .bit_Center, .bit_LFEScreen, .bit_LeftSurroundDirect, .bit_RightSurroundDirect])
    }

    @Test func unknownLayoutsFallBack() {
        #expect(AudioDecoder.channelLayout(channels: 2, mask: 0).mChannelLayoutTag == kAudioChannelLayoutTag_Stereo)
        #expect(AudioDecoder.channelLayout(channels: 1, mask: 0).mChannelLayoutTag == kAudioChannelLayoutTag_Mono)
        #expect(AudioDecoder.channelLayout(channels: 3, mask: 0b11).mChannelLayoutTag == kAudioChannelLayoutTag_DiscreteInOrder | 3)
    }
}
