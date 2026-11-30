import Foundation
import MediaCore

/// What plays, in order: the songs already played, the current one, and up next. Pure, so its rules
/// are tests: shuffle reorders only what's still to come (and turning it off puts the original order
/// back), repeat one / all decide what follows a song that ends on its own, and a song can be in the
/// queue twice (each entry has its own ID).
public struct MusicQueue: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: Int
        public let item: MediaItem
    }

    public enum RepeatMode: String, Sendable, CaseIterable {
        case off, all, one

        /// Off → all → one → off (the repeat button).
        public var cycled: RepeatMode {
            switch self {
            case .off: .all
            case .all: .one
            case .one: .off
            }
        }
    }

    /// Every entry, in play order.
    public private(set) var entries: [Entry] = []
    public private(set) var currentIndex: Int?
    public var repeatMode: RepeatMode = .off
    public private(set) var isShuffled = false
    /// The order before shuffling, kept up to date with additions and removals.
    private var unshuffled: [Entry]?
    private var lastID = 0

    public init() {}

    /// `items` with the one at `startAt` current. Shuffled: that one first, the rest in random order
    /// (`startAt` nil: a random first song).
    public init(_ items: [MediaItem], startAt: Int? = 0, shuffled: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        self.init(items, startAt: startAt, shuffled: shuffled, using: &generator)
    }

    public init(_ items: [MediaItem], startAt: Int?, shuffled: Bool, using generator: inout some RandomNumberGenerator) {
        entries = items.map { makeEntry($0) }
        guard !entries.isEmpty else { return }
        let start = startAt.map { min(max(0, $0), entries.count - 1) }
        if shuffled {
            unshuffled = entries
            isShuffled = true
            var rest = entries
            let first = start.map { rest.remove(at: $0) }
            rest.shuffle(using: &generator)
            entries = (first.map { [$0] } ?? []) + rest
            currentIndex = 0
        } else {
            currentIndex = start ?? 0
        }
    }

    private mutating func makeEntry(_ item: MediaItem) -> Entry {
        lastID += 1
        return Entry(id: lastID, item: item)
    }

    // MARK: Reading

    public var isEmpty: Bool { entries.isEmpty }
    public var current: Entry? { currentIndex.map { entries[$0] } }
    /// Still to come, in order.
    public var upNext: ArraySlice<Entry> {
        guard let currentIndex else { return entries[...] }
        return entries[(currentIndex + 1)...]
    }
    /// Already played, oldest first.
    public var history: ArraySlice<Entry> {
        guard let currentIndex else { return [] }
        return entries[..<currentIndex]
    }

    public func entry(_ id: Entry.ID) -> Entry? { entries.first { $0.id == id } }

    /// What plays when the current song ends on its own, skipping `excluded` (songs that failed).
    public func following(excluding excluded: Set<Entry.ID> = []) -> Entry? {
        guard let currentIndex else { return nil }
        if repeatMode == .one, let current, !excluded.contains(current.id) { return current }
        return nextIndex(after: currentIndex, wrapping: repeatMode != .off, excluding: excluded).map { entries[$0] }
    }

    /// The first playable index after `index`, wrapping round to the start if `wrapping`.
    private func nextIndex(after index: Int, wrapping: Bool, excluding excluded: Set<Entry.ID>) -> Int? {
        let order = Array((index + 1)..<entries.count) + (wrapping ? Array(0...index) : [])
        return order.first { !excluded.contains(entries[$0].id) }
    }

    // MARK: Moving through

    /// The current song ended on its own: moves to what follows it. Nil: the queue is over (the
    /// last song stays current).
    @discardableResult
    public mutating func advance(excluding excluded: Set<Entry.ID> = []) -> Entry? {
        guard let next = following(excluding: excluded) else { return nil }
        currentIndex = entries.firstIndex { $0.id == next.id }
        return next
    }

    /// Next, pressed: the next song even with repeat one; past the end only with repeat on.
    @discardableResult
    public mutating func skipForward(excluding excluded: Set<Entry.ID> = []) -> Entry? {
        guard let currentIndex, let index = nextIndex(after: currentIndex, wrapping: repeatMode != .off, excluding: excluded) else { return nil }
        self.currentIndex = index
        return entries[index]
    }

    /// Previous, pressed (the caller restarts the song instead when it's a few seconds in): the
    /// song before; from the first, the last one with repeat all, else nil.
    @discardableResult
    public mutating func skipBack() -> Entry? {
        guard let currentIndex else { return nil }
        if currentIndex > 0 {
            self.currentIndex = currentIndex - 1
        } else if repeatMode == .all, entries.count > 1 {
            self.currentIndex = entries.count - 1
        } else {
            return nil
        }
        return current
    }

    /// Makes `id` the current song (picked from the queue, or the engine moved on to it).
    @discardableResult
    public mutating func jump(to id: Entry.ID) -> Entry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        currentIndex = index
        return entries[index]
    }

    // MARK: Editing

    /// Right after the current song (or at the front of an empty queue, the first becoming current).
    public mutating func playNext(_ items: [MediaItem]) {
        let new = items.map { makeEntry($0) }
        guard !new.isEmpty else { return }
        let at = currentIndex.map { $0 + 1 } ?? 0
        entries.insert(contentsOf: new, at: at)
        if let currentID = current?.id, let position = unshuffled?.firstIndex(where: { $0.id == currentID }) {
            unshuffled?.insert(contentsOf: new, at: position + 1)
        } else {
            unshuffled?.insert(contentsOf: new, at: 0)
        }
        if currentIndex == nil { currentIndex = 0 }
    }

    /// At the end of the queue.
    public mutating func append(_ items: [MediaItem]) {
        let new = items.map { makeEntry($0) }
        guard !new.isEmpty else { return }
        entries += new
        unshuffled? += new
        if currentIndex == nil { currentIndex = 0 }
    }

    /// Takes a song out of the queue. The current song can't be removed this way (skip it).
    public mutating func remove(_ id: Entry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), index != currentIndex else { return }
        entries.remove(at: index)
        unshuffled?.removeAll { $0.id == id }
        if let currentIndex, index < currentIndex { self.currentIndex = currentIndex - 1 }
    }

    /// Reorders up next: offsets count from the first song after the current one (as a list of
    /// `upNext` shows them).
    public mutating func moveUpNext(fromOffsets source: IndexSet, toOffset destination: Int) {
        let base = currentIndex.map { $0 + 1 } ?? 0
        var upcoming = Array(entries[base...])
        upcoming.move(fromOffsets: source, toOffset: destination)
        entries.replaceSubrange(base..., with: upcoming)
    }

    /// Everything after the current song goes.
    public mutating func clearUpNext() {
        let base = currentIndex.map { $0 + 1 } ?? 0
        let gone = Set(entries[base...].map(\.id))
        entries.removeSubrange(base...)
        unshuffled?.removeAll { gone.contains($0.id) }
    }

    /// Shuffle on: what's still to come is reordered at random (played songs and the current one
    /// stay put). Off: the original order comes back, from the current song on.
    public mutating func setShuffled(_ on: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffled(on, using: &generator)
    }

    public mutating func setShuffled(_ on: Bool, using generator: inout some RandomNumberGenerator) {
        guard on != isShuffled else { return }
        isShuffled = on
        if on {
            unshuffled = entries
            let base = currentIndex.map { $0 + 1 } ?? 0
            var upcoming = Array(entries[base...])
            upcoming.shuffle(using: &generator)
            entries.replaceSubrange(base..., with: upcoming)
        } else {
            let original = unshuffled ?? entries
            unshuffled = nil
            let currentID = current?.id
            entries = original
            currentIndex = currentID.flatMap { id in entries.firstIndex { $0.id == id } } ?? (entries.isEmpty ? nil : 0)
        }
    }
}
