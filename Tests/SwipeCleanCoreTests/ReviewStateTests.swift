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
