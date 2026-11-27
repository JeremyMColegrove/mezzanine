import Foundation
import MediaCore
import Testing
@testable import PlaybackPlanner

/// The planner's rules, checked over thousands of generated files and devices (fixed seed, so a
/// failure reproduces). docs/playback-architecture.md §1 lists the rules.
@Suite struct PropertyTests {
    static let count = 3000

    /// SplitMix64: small, deterministic.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func pick<T>(_ options: [T]) -> T { options[Int(next() % UInt64(options.count))] }
        mutating func chance(_ percent: UInt64) -> Bool { next() % 100 < percent }
        mutating func subset<T: Hashable>(_ options: [T]) -> Set<T> { Set(options.filter { _ in chance(50) }) }
    }

    static func facts(_ random: inout Random) -> MediaFacts {
        var streams: [MediaStream] = []
        let videoCount = random.pick([0, 1, 1, 1, 1, 2])
        for index in 0..<videoCount {
            let range: DynamicRange = random.pick([.sdr, .hdr10, .hdr10Plus, .hlg, .dolbyVision(profile: random.pick([4, 5, 7, 8, 9, 10, nil]))])
            var dolbyVision: DolbyVision?
            if case let .dolbyVision(profile) = range, random.chance(80) {
                dolbyVision = DolbyVision(profile: profile, level: random.pick([6, 9, nil]),
                                          baseLayerCompatibility: random.pick([0, 1, 2, 4, 6, nil]),
                                          hasEnhancementLayer: profile == 7 ? random.chance(80) : random.chance(5), version: "1.0")
            }
            var video = Make.video(random.pick(["hevc", "hevc", "h264", "av1", "vc1", "vp9", nil]), id: "v\(index)",
                                   tag: random.pick(["hvc1", "hev1", "dvh1", "dvhe", nil]),
                                   bitDepth: random.pick([8, 10, 12, nil]), range: range, dolbyVision: dolbyVision,
                                   hdr10Plus: random.chance(20),
                                   transfer: random.pick(["smpte2084", "arib-std-b67", "bt709", nil]),
                                   width: random.pick([1280, 1920, 3840, 4096, 7680]), height: random.pick([720, 1080, 1606, 2160, 4320]),
                                   frameRate: random.pick([23.976, 24, 25, 29.97, 50, 59.94, 60, 120]),
                                   level: random.pick([41, 120, 150, 153, 156, 180, 183, 186, nil]))
            if random.chance(5) { video.frameRate = nil }
            streams.append(video)
        }
        for index in 0..<random.pick([0, 1, 2, 3, 4]) {
            var audio = Make.audio("a\(index)", random.pick(["aac", "ac3", "eac3", "truehd", "dca", "flac", "opus", "mp3", "alac", "wmapro", nil]),
                                   channels: random.pick([1, 2, 6, 8]), atmos: random.chance(25),
                                   language: random.pick(["en", "eng", "fr", "de", nil]),
                                   isDefault: random.chance(30), selected: random.chance(20))
            if random.chance(5) { audio.channels = nil }
            streams.append(audio)
        }
        for index in 0..<random.pick([0, 1, 2, 3, 5]) {
            streams.append(Make.subtitle("s\(index)", random.pick(["srt", "ass", "pgs", "vobsub", "mov_text", "smi", "webvtt", "dvb_subtitle"]),
                                         language: random.pick(["en", "fr", "ja", nil]), forced: random.chance(20),
                                         external: random.chance(30)))
        }
        var facts = Make.facts(random.pick(["mkv", "mp4", "mov", "m4v", "ts", "avi", "webm", "MKV", nil]), streams,
                               source: random.pick([.metadata, .file]))
        facts.enhancementLayer = random.pick([nil, .full, .minimal])
        return facts
    }

    static func environment(_ random: inout Random, requireMPV: Bool = true) -> PlaybackEnvironment {
        var engines = random.subset(EngineChoice.allCases)
        if requireMPV { engines.insert(.mpv) }
        return PlaybackEnvironment(
            device: DeviceCapabilities(platform: random.pick([.macOS, .tvOS, .iOS]), engines: engines,
                                       nativeFeatures: random.subset(NativeFeature.allCases),
                                       decodesAV1: random.chance(50), decodesDolbyVision: random.chance(80)),
            display: DisplayCapabilities(signals: random.subset(VideoSignal.allCases),
                                         matchesDynamicRange: random.chance(50), matchesFrameRate: random.chance(50)),
            audio: AudioRoute(maxPCMChannels: random.pick([2, 6, 8]), passthrough: random.subset([.ac3, .eac3]),
                              rendersSpatialAudio: random.chance(20)))
    }

    static func preferences(_ random: inout Random) -> PlaybackPreferences {
        PlaybackPreferences(audioLanguage: random.pick(["en", "fre", nil]), subtitleLanguage: random.pick(["en", "ja", nil]),
                            allowsPassthrough: random.chance(80), profile7: random.pick([.convertToProfile8, .baseLayer]))
    }

    /// Rule 1: every input gives a coherent plan.
    @Test func everyInputGivesACoherentPlan() {
        var random = Random(state: 1)
        for _ in 0..<Self.count {
            let facts = Self.facts(&random)
            let environment = Self.environment(&random, requireMPV: random.chance(80))
            let plan = PlaybackPlanner.plan(facts, environment: environment, preferences: Self.preferences(&random))
            let ids = Set(facts.streams.map(\.id))
            if !environment.device.engines.isEmpty {
                #expect(environment.device.engines.contains(plan.engine))
            }
            #expect(!plan.fallbacks.contains(plan.engine))
            #expect(Set(plan.fallbacks).count == plan.fallbacks.count)
            #expect((plan.video == nil) == facts.videoStreams.isEmpty)
            #expect((plan.audio == nil) == facts.audioStreams.isEmpty)
            #expect(plan.audio.map { ids.contains($0.streamID) } ?? true)
            #expect(plan.subtitles.offered.allSatisfy { id in facts.subtitleStreams.contains { $0.id == id } })
            #expect(plan.subtitles.streamID.map(plan.subtitles.offered.contains) ?? true)
            #expect((plan.subtitles.streamID == nil) == (plan.subtitles.renderer == nil))
            if environment.device.engines.contains(.mpv) {
                #expect(plan.engine == .mpv || plan.fallbacks.last == .mpv)
            }
            if let video = plan.video {
                #expect(environment.display.signals.contains(video.output))
                if plan.engine == .mpv { #expect(video.output != .dolbyVision) }
            }
            if case let .decode(channels)? = plan.audio?.mode {
                #expect(channels >= 1 && channels <= environment.audio.maxPCMChannels)
            }
            if case let .passthrough(format)? = plan.audio?.mode {
                #expect(plan.compressedAudio.contains(format))
                #expect(plan.engine != .mpv)
            }
            if plan.engine == .mpv { #expect(plan.compressedAudio.isEmpty) }
            if plan.display != nil { #expect(environment.device.platform == .tvOS) }
        }
    }

    /// Rule 2: the subtitle never changes the engine, the video or the audio.
    @Test func subtitlesNeverChangeEngineVideoOrAudio() {
        var random = Random(state: 2)
        for _ in 0..<Self.count / 3 {
            let facts = Self.facts(&random)
            let environment = Self.environment(&random)
            var preferences = Self.preferences(&random)
            let audio = facts.audioStreams.isEmpty || random.chance(50) ? nil : random.pick(facts.audioStreams).id
            preferences.subtitleLanguage = nil
            let base = PlaybackPlanner.plan(facts, environment: environment, preferences: preferences, choice: TrackSelection(audio: audio))
            var choices: [(String?, TrackSelection.Subtitle)] = [(nil, .off), ("en", .automatic), ("ja", .automatic), ("fr", .automatic)]
            choices += facts.subtitleStreams.map { (nil, .stream($0.id)) }
            for (language, subtitle) in choices {
                var withSubtitle = preferences
                withSubtitle.subtitleLanguage = language
                let plan = PlaybackPlanner.plan(facts, environment: environment, preferences: withSubtitle,
                                                choice: TrackSelection(audio: audio, subtitle: subtitle))
                #expect(plan.engine == base.engine)
                #expect(plan.fallbacks == base.fallbacks)
                #expect(plan.video == base.video)
                #expect(plan.audio == base.audio)
                #expect(plan.display == base.display)
                #expect(plan.notes == base.notes)
                #expect(plan.subtitles.offered == base.subtitles.offered)
            }
        }
    }

    /// Rule 3: adding a capability never gives a worse picture or sound.
    @Test func moreCapabilityNeverGivesAWorsePlan() {
        var random = Random(state: 3)
        let upgrades: [(String, (inout PlaybackEnvironment) -> Void)] = [
            ("native engine", { $0.device.engines.insert(.native) }),
            ("native passthrough", { $0.device.nativeFeatures.insert(.passthrough) }),
            ("native profile 7 conversion", { $0.device.nativeFeatures.insert(.profile7Conversion) }),
            ("native bitmap subtitles", { $0.device.nativeFeatures.insert(.bitmapSubtitles) }),
            ("native libass", { $0.device.nativeFeatures.insert(.styledASS) }),
            ("native transport streams", { $0.device.nativeFeatures.insert(.transportStreams) }),
            ("AVPlayer", { $0.device.engines.insert(.avPlayer) }),
            ("AV1 decoding", { $0.device.decodesAV1 = true }),
            ("Dolby Vision decoding", { $0.device.decodesDolbyVision = true }),
            ("Dolby Vision display", { $0.display.signals.insert(.dolbyVision) }),
            ("HDR10 display", { $0.display.signals.insert(.hdr10) }),
            ("HDR10+ display", { $0.display.signals.insert(.hdr10Plus) }),
            ("HLG display", { $0.display.signals.insert(.hlg) }),
            ("AC3 passthrough", { $0.audio.passthrough.insert(.ac3) }),
            ("EAC3 passthrough", { $0.audio.passthrough.insert(.eac3) }),
            ("more channels", { $0.audio.maxPCMChannels += 2 }),
            ("spatial audio", { $0.audio.rendersSpatialAudio = true }),
        ]
        for _ in 0..<Self.count {
            let facts = Self.facts(&random)
            let environment = Self.environment(&random)
            let preferences = Self.preferences(&random)
            let beforePlan = PlaybackPlanner.plan(facts, environment: environment, preferences: preferences)
            let before = PlanQuality(beforePlan, facts: facts, route: environment.audio)
            for (name, upgrade) in upgrades {
                var better = environment
                upgrade(&better)
                let afterPlan = PlaybackPlanner.plan(facts, environment: better, preferences: preferences)
                let after = PlanQuality(afterPlan, facts: facts, route: better.audio)
                #expect(after.video >= before.video, """
                    \(name) made the picture worse: \(String(describing: beforePlan.engine)) \(String(describing: beforePlan.video)) → \
                    \(String(describing: afterPlan.engine)) \(String(describing: afterPlan.video)); video \(String(describing: facts.videoStreams.first.map { ($0.codec, $0.dynamicRange, $0.dolbyVision?.baseLayerCompatibility, $0.colorTransfer) })) \
                    display \(environment.display.signals.map(\.rawValue).sorted()) device DV \(environment.device.decodesDolbyVision)
                    """)
                #expect(after.atmosKept >= before.atmosKept && after.channels >= before.channels || after.atmosKept > before.atmosKept,
                        "\(name) made the sound worse")
            }
        }
    }

    /// Rule 5: a plan worse than the ideal device's says why.
    @Test func everyCompromiseHasANote() {
        var random = Random(state: 5)
        for _ in 0..<Self.count {
            let facts = Self.facts(&random)
            let environment = Self.environment(&random)
            var preferences = Self.preferences(&random)
            preferences.allowsPassthrough = true
            let plan = PlaybackPlanner.plan(facts, environment: environment, preferences: preferences)
            let ideal = PlaybackPlanner.plan(facts, environment: Environments.ideal, preferences: preferences)
            let quality = PlanQuality(plan, facts: facts, route: environment.audio)
            let idealQuality = PlanQuality(ideal, facts: facts, route: Environments.ideal.audio)
            if quality.video < idealQuality.video {
                #expect(plan.notes.contains { note in
                    switch note {
                    case .dolbyVisionNotShown, .toneMapped, .hdr10PlusShownAsHDR10: true
                    default: false
                    }
                }, "picture below ideal without a note: \(plan)")
            }
            if quality.atmosKept < idealQuality.atmosKept {
                #expect(plan.notes.contains { if case .atmosNotPassedThrough = $0 { true } else { false } })
            }
            if quality.channels < idealQuality.channels {
                #expect(plan.notes.contains { if case .downmixed = $0 { true } else { false } }, "fewer channels without a note: \(plan)")
            }
        }
    }

    /// Rule 6: same inputs, same plan, byte for byte.
    @Test func plansAreDeterministic() throws {
        var random = Random(state: 6)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for _ in 0..<Self.count / 3 {
            let facts = Self.facts(&random)
            let environment = Self.environment(&random)
            let preferences = Self.preferences(&random)
            let first = PlaybackPlanner.plan(facts, environment: environment, preferences: preferences)
            let second = PlaybackPlanner.plan(facts, environment: environment, preferences: preferences)
            #expect(first == second)
            #expect(try encoder.encode(first) == encoder.encode(second))
        }
    }
}
