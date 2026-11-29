import Foundation

/// The file's audio and subtitle tracks as the native engine offers them, and which stream or
/// sidecar each `TrackID` stands for.
struct NativeTracks {
    private(set) var audio: [Track] = []
    private(set) var subtitles: [Track] = []
    private var audioStreams: [TrackID: Int32] = [:]
    private var embeddedSubtitles: [TrackID: Int32] = [:]
    private var sidecars: [TrackID: SidecarSubtitle] = [:]

    init() {}

    /// The tracks of an opened file, plus the sidecars this engine offers.
    init(_ info: NativePipeline.OpenInfo, sidecars sources: [SidecarSubtitle]) {
        let audioStreams = info.streams.filter { $0.kind == .audio }
        audio = audioStreams.map { stream in
            let id = TrackID(rawValue: "audio-\(stream.index)")
            self.audioStreams[id] = stream.index
            return Track(id: id, kind: .audio, language: stream.language, title: stream.title, codec: stream.codecName,
                         isDefault: stream.isDefault)
        }
        let drawable = TextSubtitleDecoder.codecs.union(BitmapSubtitleDecoder.codecs)
        subtitles = info.streams.filter { $0.kind == .subtitle && drawable.contains($0.codecID) }.map { stream in
            let id = TrackID(rawValue: "embedded-\(stream.index)")
            embeddedSubtitles[id] = stream.index
            return Track(id: id, kind: .subtitle, language: stream.language, title: stream.title, codec: stream.codecName,
                         isDefault: stream.isDefault)
        }
        for sidecar in sources where SubtitlePolicy.isOffered(sidecar, on: .native) {
            sidecars[sidecar.trackID] = sidecar
            subtitles.append(Track(id: sidecar.trackID, kind: .subtitle, language: sidecar.language, title: sidecar.title,
                                   codec: sidecar.format, isExternal: true))
        }
    }

    /// The audio stream to start with: the file's default, else the first. The session then selects
    /// the plan's track by position (backend stream IDs aren't the file's stream indexes).
    static func defaultAudio(_ info: NativePipeline.OpenInfo) -> Int32? {
        let audio = info.streams.filter { $0.kind == .audio }
        return (audio.first(where: \.isDefault) ?? audio.first)?.index
    }

    func audioTrack(forStream index: Int32?) -> TrackID? {
        audioStreams.first { $0.value == index }?.key
    }

    func audioStream(_ id: TrackID?) -> Int32? {
        id.flatMap { audioStreams[$0] }
    }

    func embeddedStream(_ id: TrackID) -> Int32? {
        embeddedSubtitles[id]
    }

    func sidecar(_ id: TrackID) -> SidecarSubtitle? {
        sidecars[id]
    }

    func codec(ofAudio id: TrackID?) -> String? {
        id.flatMap { id in audio.first { $0.id == id }?.codec }
    }
}
