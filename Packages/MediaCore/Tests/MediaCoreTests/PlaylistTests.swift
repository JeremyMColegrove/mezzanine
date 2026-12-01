import Foundation
import MediaCore
import Testing

@Suite struct PlaylistRuleTests {
    static func playlist(kind: Playlist.Kind = .audio, smart: Bool = false, server: String = "s1") -> Playlist {
        Playlist(id: PlaylistID(serverID: server, key: "10"), title: "Mix", kind: kind, isSmart: smart, itemCount: 0)
    }

    static func item(_ type: ItemType, server: String = "s1") -> MediaItem {
        MediaItem(id: ItemID(serverID: server, key: "1"), type: type, title: "T")
    }

    @Test func audioPlaylistsTakeMusicAndVideoPlaylistsTakeVideo() {
        for type in [ItemType.track, .album, .artist] {
            #expect(Self.playlist(kind: .audio).rejection(for: Self.item(type)) == nil)
            #expect(Self.playlist(kind: .video).rejection(for: Self.item(type)) == .wrongKind(type))
        }
        for type in [ItemType.movie, .show, .season, .episode] {
            #expect(Self.playlist(kind: .video).rejection(for: Self.item(type)) == nil)
            #expect(Self.playlist(kind: .audio).rejection(for: Self.item(type)) == .wrongKind(type))
        }
        #expect(Self.playlist(kind: .audio).rejection(for: Self.item(.other("photo"))) == .wrongKind(.other("photo")))
    }

    @Test func smartPlaylistsAndOtherServersRefuse() {
        #expect(Self.playlist(smart: true).rejection(for: Self.item(.track)) == .smartPlaylist)
        #expect(!Self.playlist(smart: true).contentsAreEditable)
        #expect(Self.playlist().rejection(for: Self.item(.track, server: "s2")) == .otherServer)
    }

    @Test func kindForItemType() {
        #expect(Playlist.Kind(for: .track) == .audio)
        #expect(Playlist.Kind(for: .season) == .video)
        #expect(Playlist.Kind(for: .other("clip")) == nil)
        #expect(Playlist.Kind(rawValue: "video") == .video)
        #expect(Playlist.Kind(rawValue: "mixed").rawValue == "mixed")
    }

    @Test func playlistRoundTripsThroughCodable() throws {
        var playlist = Self.playlist(kind: .video)
        playlist.image = ImageRef(rawValue: "/playlists/10/composite/1")
        playlist.updatedAt = Date(timeIntervalSince1970: 1_796_076_859)
        let decoded = try JSONDecoder().decode(Playlist.self, from: JSONEncoder().encode(playlist))
        #expect(decoded == playlist)
    }

    @Test func addResultCountsSkipped() {
        let result = PlaylistAddResult(playlist: Self.playlist(), requested: 5, added: 3)
        #expect(result.skipped == 2)
        #expect(PlaylistAddResult(playlist: Self.playlist(), requested: 0, added: 0).skipped == 0)
    }
}

@Suite struct PlaylistReorderTests {
    static func ids(_ names: String...) -> [PlaylistEntryID] { names.map(PlaylistEntryID.init(rawValue:)) }
    static func ids(_ names: [String]) -> [PlaylistEntryID] { names.map(PlaylistEntryID.init(rawValue:)) }

    func check(_ current: [PlaylistEntryID], _ target: [PlaylistEntryID], sourceLocation: SourceLocation = #_sourceLocation) -> [PlaylistMove] {
        let moves = PlaylistReorder.moves(from: current, to: target)
        #expect(moves != nil, sourceLocation: sourceLocation)
        let result = PlaylistReorder.apply(moves ?? [], to: current)
        #expect(result == target, "\(current) → \(target) via \(moves ?? [])", sourceLocation: sourceLocation)
        return moves ?? []
    }

    @Test func sameOrderNeedsNoMoves() {
        #expect(check(Self.ids("a", "b", "c"), Self.ids("a", "b", "c")).isEmpty)
        #expect(check([], []).isEmpty)
    }

    @Test func draggingOneEntryIsOneMove() {
        // Down, up, to the start, to the end.
        #expect(check(Self.ids("a", "b", "c", "d"), Self.ids("b", "c", "a", "d")) == [PlaylistMove(entry: .init(rawValue: "a"), after: .init(rawValue: "c"))])
        #expect(check(Self.ids("a", "b", "c", "d"), Self.ids("a", "d", "b", "c")).count == 1)
        #expect(check(Self.ids("a", "b", "c", "d"), Self.ids("c", "a", "b", "d")) == [PlaylistMove(entry: .init(rawValue: "c"), after: nil)])
        #expect(check(Self.ids("a", "b", "c", "d"), Self.ids("b", "c", "d", "a")).count == 1)
    }

    @Test func reversingMovesAllButOne() {
        #expect(check(Self.ids("a", "b", "c", "d", "e"), Self.ids("e", "d", "c", "b", "a")).count == 4)
    }

    /// Every order of six entries, from a fixed start: always reaches the target, with the fewest
    /// moves possible (entries minus the longest run already in order).
    @Test func everyPermutationOfSix() {
        let start = Self.ids(["a", "b", "c", "d", "e", "f"])
        for target in permutations(start) {
            let moves = check(start, target)
            #expect(moves.count == start.count - longestIncreasing(target.map { start.firstIndex(of: $0)! }))
        }
    }

    @Test func randomLongReorders() {
        var generator = SeededGenerator(seed: 42)
        for _ in 0..<200 {
            let count = Int.random(in: 0...120, using: &generator)
            let start = Self.ids((0..<count).map { "e\($0)" })
            _ = check(start, start.shuffled(using: &generator))
        }
    }

    @Test func differentEntriesMeanTheListIsStale() {
        #expect(PlaylistReorder.moves(from: Self.ids("a", "b"), to: Self.ids("a", "c")) == nil)
        #expect(PlaylistReorder.moves(from: Self.ids("a", "b"), to: Self.ids("a")) == nil)
        #expect(PlaylistReorder.moves(from: Self.ids("a", "a"), to: Self.ids("a", "a")) == nil)
    }

    @Test func applyIgnoresMissingEntries() {
        let order = Self.ids("a", "b")
        #expect(PlaylistReorder.apply([PlaylistMove(entry: .init(rawValue: "x"), after: nil)], to: order) == order)
        #expect(PlaylistReorder.apply([PlaylistMove(entry: .init(rawValue: "a"), after: .init(rawValue: "x"))], to: order) == order)
        #expect(PlaylistReorder.apply([PlaylistMove(entry: .init(rawValue: "a"), after: .init(rawValue: "a"))], to: order) == order)
    }

    private func permutations<T>(_ values: [T]) -> [[T]] {
        guard let first = values.first else { return [[]] }
        return permutations(Array(values.dropFirst())).flatMap { rest in
            (0...rest.count).map { index in var copy = rest; copy.insert(first, at: index); return copy }
        }
    }

    private func longestIncreasing(_ values: [Int]) -> Int {
        var best = [Int](repeating: 1, count: values.count)
        for i in values.indices { for j in 0..<i where values[j] < values[i] { best[i] = max(best[i], best[j] + 1) } }
        return best.max() ?? 0
    }
}

/// A small deterministic generator (SplitMix64), so random tests fail the same way every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
