import XCTest
@testable import AppleHomeCore

final class EventQueryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testDurations() throws {
        XCTAssertEqual(try EventQuery.duration("45s"), 45)
        XCTAssertEqual(try EventQuery.duration(" 30M "), 1800)
        XCTAssertEqual(try EventQuery.duration("2h"), 7200)
        XCTAssertEqual(try EventQuery.duration("7d"), 604_800)
        XCTAssertEqual(try EventQuery.duration("1.5h"), 5400)
        for bad in ["", "h", "10", "-2h", "2 fortnights"] { XCTAssertThrowsError(try EventQuery.duration(bad), bad) }
    }

    func testDatesWithAndWithoutFractions() throws {
        XCTAssertEqual(try EventQuery.date("from", in: ["from": "2027-01-15T08:00:00Z"]), Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try EventQuery.date("from", in: ["from": "2027-01-15T08:00:00.500Z"]), Date(timeIntervalSince1970: 1_800_000_000.5))
        XCTAssertNil(try EventQuery.date("from", in: ["from": NSNull()]))
        XCTAssertThrowsError(try EventQuery.date("from", in: ["from": "yesterday"]))
        XCTAssertThrowsError(try EventQuery.date("from", in: ["from": 12]))
    }

    func testRange() throws {
        let last = try EventQuery.range(["last": "2h"], now: now)
        XCTAssertEqual(last.from, now.addingTimeInterval(-7200))
        XCTAssertNil(last.to)
        let defaulted = try EventQuery.range([:], now: now, defaultSpan: 86_400)
        XCTAssertEqual(defaulted.from, now.addingTimeInterval(-86_400))
        let open = try EventQuery.range([:], now: now)
        XCTAssertNil(open.from)
        XCTAssertThrowsError(try EventQuery.range(["last": "2h", "from": "2027-01-15T08:00:00Z"], now: now))
        XCTAssertThrowsError(try EventQuery.range(["from": "2027-01-15T09:00:00Z", "to": "2027-01-15T08:00:00Z"], now: now))
    }

    func testFilter() throws {
        let filter = try EventQuery.filter(["room": " Hall ", "kind": "Characteristic", "service": "lockmechanism",
                                            "characteristic": "LockCurrentState", "source": "SELF", "limit": 20,
                                            "last": "1d", "cursor": "abc"], deviceID: "ID", now: now)
        XCTAssertEqual(filter.deviceID, "ID")
        XCTAssertEqual(filter.room, "Hall")
        XCTAssertEqual(filter.kind, .characteristic)
        XCTAssertEqual(filter.service, "LockMechanism")
        XCTAssertEqual(filter.source, .own)
        XCTAssertEqual(filter.limit, 20)
        XCTAssertEqual(filter.from, now.addingTimeInterval(-86_400))
        XCTAssertEqual(filter.cursor, "abc")
        XCTAssertThrowsError(try EventQuery.filter(["source": "siri"], deviceID: nil))
        XCTAssertThrowsError(try EventQuery.filter(["limit": 0], deviceID: nil))
        XCTAssertThrowsError(try EventQuery.filter(["limit": true], deviceID: nil))
    }
}
