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
/// Frozen only after explicit confirmation and before invoking the platform deletion client.
public struct DeletionJournal: Codable, Equatable, Sendable {
    public let identifiers: Set<String>
    public let favoriteIdentifiers: Set<String>
    public init(identifiers: Set<String>, favoriteIdentifiers: Set<String>) {
        self.identifiers = identifiers; self.favoriteIdentifiers = favoriteIdentifiers
    }
}

public struct DeletionPreflight: Equatable, Sendable {
    public let identifiers: Set<String>
    public let favorites: Set<String>
    public init?(selection: Set<String>, resolved: Set<String>, deletable: Set<String>, favorites: Set<String>) {
        guard !selection.isEmpty, selection == resolved, selection == deletable,
              favorites.isSubset(of: selection) else { return nil }
        self.identifiers = selection; self.favorites = favorites
    }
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
    public var deletionJournal: DeletionJournal?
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
        if let journal = deletionJournal {
            guard !journal.identifiers.isEmpty, journal.identifiers.isSubset(of: pending),
                  journal.favoriteIdentifiers.isSubset(of: journal.identifiers) else { return false }
        }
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
        guard deletionJournal == nil, current == expectedID else { return false }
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
        guard deletionJournal == nil, let last = undo, cursor > 0, queue[cursor - 1] == last.id else { return false }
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
        guard deletionJournal == nil, current == nil, !skipped.isEmpty else { return false }
        queue = queue.filter { skipped.contains($0) } + skipped.subtracting(queue).sorted()
        cursor = 0
        phase = .skippedPass
        undo = nil
        return true
    }
    /// Removing a pending item is a keep decision: it remains safe in later cycles.
    public mutating func removeFromPending(_ id: String) {
        guard deletionJournal == nil, pending.remove(id) != nil else { return }
        kept.insert(id)
        if undo?.id == id { undo = nil }
    }
    /// Begin only for an exact, freshly resolved, explicitly confirmed snapshot.
    @discardableResult public mutating func beginDeletion(_ preflight: DeletionPreflight, approvedFavorites: Set<String>) -> Bool {
        guard deletionJournal == nil, preflight.identifiers == pending,
              preflight.favorites == approvedFavorites else { return false }
        deletionJournal = DeletionJournal(identifiers: preflight.identifiers, favoriteIdentifiers: preflight.favorites)
        return true
    }
    /// Call only after PhotoKit reports success. An interrupted operation stays journaled.
    @discardableResult public mutating func finishDeletion(success: Bool) -> Bool {
        guard let journal = deletionJournal else { return false }
        if success {
            pending.subtract(journal.identifiers)
            if let last = undo, journal.identifiers.contains(last.id) { undo = nil }
        }
        deletionJournal = nil
        return true
    }

    /// Append newly discovered media only at a review boundary.
    public mutating func appendNewAtBoundary(_ media: [MediaDescriptor]) {
        guard deletionJournal == nil, current == nil else { return }
        let known = Set(queue).union(kept).union(skipped).union(pending)
        let additions = QueueBuilder.make(media.filter { !known.contains($0.id) })
        guard !additions.isEmpty else { return }
        queue = additions; cursor = 0; phase = .firstPass; undo = nil
    }
}
/// Pure gesture classifier: one axis wins, and a flick must agree with the drag direction.
public enum GestureDecision {
    public static func classify(x: Double, y: Double, predictedX: Double, predictedY: Double,
                                width: Double, height: Double, zoomed: Bool) -> Decision? {
        guard !zoomed, width > 0, height > 0 else { return nil }
        if abs(x) > abs(y) {
            guard abs(x) > width * 0.27 || (abs(x) > width * 0.04 && x * predictedX > 0 && abs(predictedX) > width * 0.5) else { return nil }
            return x < 0 ? .delete : .keep
        }
        guard y < 0, abs(y) > height * 0.18 || (abs(y) > height * 0.04 && predictedY < -height * 0.35) else { return nil }
        return .skip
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
