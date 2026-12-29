import XCTest
@testable import SwipeCleanCore

final class ReviewStateTests: XCTestCase {
    func date(_ year: Int, _ month: Int) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c.date(from: DateComponents(year: year, month: month, day: 1))!
    }
    func testChronologicalMonthsDeduplicationAndMissingDates() {
        let assets = [MediaDescriptor(id: "b", creationDate: date(2020, 2)), MediaDescriptor(id: "a", creationDate: date(2020, 1)), MediaDescriptor(id: "c", creationDate: date(2020, 1)), MediaDescriptor(id: "a", creationDate: date(2020, 1)), MediaDescriptor(id: "unknown", creationDate: nil)]
        let result = QueueBuilder.make(assets)
        XCTAssertEqual(Set(result.prefix(2)), Set(["a", "c"]))
        XCTAssertEqual(Array(result.suffix(2)), ["b", "unknown"])
        XCTAssertEqual(result.count, 4)
        XCTAssertTrue(QueueBuilder.make([]).isEmpty)
    }
    func testCommitRejectsStaleEventsAndUndoIsSingleUse() {
        var s = ReviewState(); s.queue = ["a", "b"]
        XCTAssertTrue(s.commit(.delete, expectedID: "a")); XCTAssertFalse(s.commit(.delete, expectedID: "a"))
        XCTAssertEqual(s.pending, ["a"]); XCTAssertTrue(s.undoLast()); XCTAssertFalse(s.undoLast())
        XCTAssertEqual(s.current, "a"); XCTAssertTrue(s.pending.isEmpty); XCTAssertTrue(s.isValid)
    }
    func testSkippedCyclesAndKeptItems() {
        var s = ReviewState(); s.queue = ["a", "b"]
        XCTAssertTrue(s.commit(.skip, expectedID: "a")); XCTAssertFalse(s.beginSkippedPass())
        XCTAssertTrue(s.commit(.keep, expectedID: "b")); XCTAssertTrue(s.beginSkippedPass())
        XCTAssertEqual(s.queue, ["a"]); XCTAssertTrue(s.commit(.skip, expectedID: "a")); XCTAssertTrue(s.beginSkippedPass())
        XCTAssertTrue(s.commit(.keep, expectedID: "a")); XCTAssertFalse(s.beginSkippedPass()); XCTAssertTrue(s.isValid)
    }
    func testPersistenceAndInvalidState() throws {
        var s = ReviewState(); s.queue = ["a", "b"]; _ = s.commit(.delete, expectedID: "a"); s.darkTheme = false
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try ReviewPersistence.save(s, to: url); XCTAssertEqual(try ReviewPersistence.load(from: url), s)
        s.kept.insert("a"); XCTAssertThrowsError(try ReviewPersistence.save(s, to: url))
    }
    func testNewItemsWaitForBoundaryAndRemovedSelectionIsSafe() {
        var s = ReviewState(); s.queue = ["a"]
        s.appendNewAtBoundary([MediaDescriptor(id: "b", creationDate: nil)]); XCTAssertEqual(s.queue, ["a"])
        _ = s.commit(.delete, expectedID: "a"); s.removeFromPending("a"); XCTAssertTrue(s.kept.contains("a")); XCTAssertTrue(s.pending.isEmpty)
        s.appendNewAtBoundary([MediaDescriptor(id: "a", creationDate: nil), MediaDescriptor(id: "b", creationDate: nil)]); XCTAssertEqual(s.queue, ["b"])
    }
}

extension ReviewStateTests {
    func testDeletionRequiresExactResolvedSelectionAndFavoriteApproval() {
        var state = ReviewState(); state.queue = ["a", "b", "c"]
        XCTAssertTrue(state.commit(.delete, expectedID: "a"))
        XCTAssertTrue(state.commit(.delete, expectedID: "b"))
        XCTAssertTrue(state.commit(.keep, expectedID: "c"))
        XCTAssertNil(DeletionPreflight(selection: state.pending, resolved: ["a"], deletable: ["a"], favorites: []))
        XCTAssertNil(DeletionPreflight(selection: state.pending, resolved: ["a", "b", "c"], deletable: ["a", "b", "c"], favorites: []))
        XCTAssertNil(DeletionPreflight(selection: state.pending, resolved: state.pending, deletable: ["a"], favorites: []))
        let preflight = DeletionPreflight(selection: state.pending, resolved: state.pending, deletable: state.pending, favorites: ["a"])!
        XCTAssertFalse(state.beginDeletion(preflight, approvedFavorites: []))
        XCTAssertTrue(state.beginDeletion(preflight, approvedFavorites: ["a"]))
        XCTAssertFalse(state.beginDeletion(preflight, approvedFavorites: ["a"]))
        state.removeFromPending("a"); XCTAssertEqual(state.pending, ["a", "b"])
        XCTAssertFalse(state.undoLast())
        XCTAssertTrue(state.finishDeletion(success: false)); XCTAssertEqual(state.pending, ["a", "b"])
        XCTAssertTrue(state.beginDeletion(preflight, approvedFavorites: ["a"]))
        XCTAssertTrue(state.finishDeletion(success: true)); XCTAssertTrue(state.pending.isEmpty)
        XCTAssertEqual(state.kept, ["c"]); XCTAssertTrue(state.isValid)
    }
    func testDeletionJournalSurvivesRelaunchAndPreventsRepeat() throws {
        var state = ReviewState(); state.queue = ["a"]; _ = state.commit(.delete, expectedID: "a")
        let preflight = DeletionPreflight(selection: ["a"], resolved: ["a"], deletable: ["a"], favorites: [])!
        XCTAssertTrue(state.beginDeletion(preflight, approvedFavorites: []))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try ReviewPersistence.save(state, to: url)
        var restored = try ReviewPersistence.load(from: url)
        XCTAssertEqual(restored.deletionJournal?.identifiers, ["a"])
        XCTAssertFalse(restored.beginDeletion(preflight, approvedFavorites: []))
        XCTAssertEqual(restored.pending, ["a"])
    }
    func testEmptyDeletionAndGestureThresholds() {
        XCTAssertNil(DeletionPreflight(selection: [], resolved: [], deletable: [], favorites: []))
        XCTAssertEqual(GestureDecision.classify(x: -120, y: 1, predictedX: -130, predictedY: 0, width: 400, height: 700, zoomed: false), .delete)
        XCTAssertEqual(GestureDecision.classify(x: 120, y: 1, predictedX: 130, predictedY: 0, width: 400, height: 700, zoomed: false), .keep)
        XCTAssertEqual(GestureDecision.classify(x: 1, y: -130, predictedX: 0, predictedY: -140, width: 400, height: 700, zoomed: false), .skip)
        XCTAssertNil(GestureDecision.classify(x: 5, y: 2, predictedX: 300, predictedY: 0, width: 400, height: 700, zoomed: false))
        XCTAssertNil(GestureDecision.classify(x: -120, y: 0, predictedX: -130, predictedY: 0, width: 400, height: 700, zoomed: true))
    }
}

extension ReviewStateTests {
    func testExistingStateWithoutJournalStillDecodes() throws {
        let original = ReviewState()
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "deletionJournal")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let restored = try JSONDecoder().decode(ReviewState.self, from: legacy)
        XCTAssertTrue(restored.isValid)
        XCTAssertNil(restored.deletionJournal)
    }
}
