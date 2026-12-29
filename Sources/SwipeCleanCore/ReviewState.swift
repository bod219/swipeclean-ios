import Foundation

/// Dates are bucketed in the UTC Gregorian calendar; unknown dates follow dated assets.
public struct MediaDescriptor: Codable, Equatable, Sendable {
    public let id: String
    public let creationDate: Date?
    public init(id: String, creationDate: Date?) { self.id = id; self.creationDate = creationDate }
}
public enum Decision: String, Codable, Sendable { case keep, skip, delete }
public enum ReviewPhase: String, Codable, Sendable { case firstPass, skippedPass }
public struct UndoRecord: Codable, Equatable, Sendable {
    public let id: String
    public let decision: Decision
}
public struct ReviewState: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = currentVersion
    public var queue: [String] = []
    public var cursor = 0
    public var kept: Set<String> = []
    public var skipped: Set<String> = []
    public var pending: Set<String> = []
    public var undo: UndoRecord?
    public var phase: ReviewPhase = .firstPass
    public var darkTheme = true
    public init() {}
    public var current: String? { cursor < queue.count ? queue[cursor] : nil }
    public var isValid: Bool {
        guard version == Self.currentVersion, cursor >= 0, cursor <= queue.count,
              Set(queue).count == queue.count,
              kept.isDisjoint(with: skipped), kept.isDisjoint(with: pending), skipped.isDisjoint(with: pending) else { return false }
        let remaining = Set(queue.dropFirst(cursor))
        guard remaining.isDisjoint(with: kept), remaining.isDisjoint(with: pending) else { return false }
        // During skipped review, future queued identifiers still belong to skipped.
        guard phase == .skippedPass || remaining.isDisjoint(with: skipped) else { return false }
        if let undo {
            guard cursor > 0, queue[cursor - 1] == undo.id else { return false }
            switch undo.decision {
            case .keep: guard kept.contains(undo.id) else { return false }
            case .skip: guard skipped.contains(undo.id) else { return false }
            case .delete: guard pending.contains(undo.id) else { return false }
            }
        }
        return true
    }
    /// A commit is keyed by the displayed identifier, rejecting stale/repeated events.
    @discardableResult public mutating func commit(_ decision: Decision, expectedID: String) -> Bool {
        guard current == expectedID else { return false }
        skipped.remove(expectedID)
        switch decision {
        case .keep: kept.insert(expectedID)
        case .skip: skipped.insert(expectedID)
        case .delete: pending.insert(expectedID)
        }
        cursor += 1
        undo = UndoRecord(id: expectedID, decision: decision)
        return true
    }
    @discardableResult public mutating func undoLast() -> Bool {
        guard let last = undo, cursor > 0, queue[cursor - 1] == last.id else { return false }
        switch last.decision {
        case .keep: kept.remove(last.id)
        case .skip: skipped.remove(last.id)
        case .delete: pending.remove(last.id)
        }
        if phase == .skippedPass { skipped.insert(last.id) }
        cursor -= 1
        undo = nil
        return true
    }
    @discardableResult public mutating func beginSkippedPass() -> Bool {
        guard current == nil, !skipped.isEmpty else { return false }
        queue = queue.filter { skipped.contains($0) } + skipped.subtracting(queue).sorted()
        cursor = 0
        phase = .skippedPass
        undo = nil
        return true
    }
    /// Removing a pending item is a keep decision: it remains safe in later cycles.
    public mutating func removeFromPending(_ id: String) {
        guard pending.remove(id) != nil else { return }
        kept.insert(id)
        if undo?.id == id { undo = nil }
    }
    /// Append newly discovered media only at a review boundary.
    public mutating func appendNewAtBoundary(_ media: [MediaDescriptor]) {
        guard current == nil else { return }
        let known = Set(queue).union(kept).union(skipped).union(pending)
        let additions = QueueBuilder.make(media.filter { !known.contains($0.id) })
        guard !additions.isEmpty else { return }
        queue = additions; cursor = 0; phase = .firstPass; undo = nil
    }
}
public enum QueueBuilder {
    public static func make(_ assets: [MediaDescriptor]) -> [String] {
        var rng = SystemRandomNumberGenerator()
        return make(assets, using: &rng)
    }
    public static func make<R: RandomNumberGenerator>(_ assets: [MediaDescriptor], using rng: inout R) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var seen = Set<String>()
        var groups: [Int: [String]] = [:]
        for asset in assets where !asset.id.isEmpty && seen.insert(asset.id).inserted {
            let key: Int
            if let date = asset.creationDate {
                let parts = calendar.dateComponents([.year, .month], from: date)
                key = (parts.year ?? 0) * 100 + (parts.month ?? 0)
            } else { key = Int.max }
            groups[key, default: []].append(asset.id)
        }
        return groups.keys.sorted().flatMap { groups[$0]!.shuffled(using: &rng) }
    }
}

public enum PersistenceError: Error { case invalidState }
public enum ReviewPersistence {
    public static func load(from url: URL) throws -> ReviewState {
        let state = try JSONDecoder().decode(ReviewState.self, from: Data(contentsOf: url))
        guard state.isValid else { throw PersistenceError.invalidState }
        return state
    }
    public static func save(_ state: ReviewState, to url: URL) throws {
        guard state.isValid else { throw PersistenceError.invalidState }
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
