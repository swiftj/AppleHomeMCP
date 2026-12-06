import XCTest
@testable import AppleHomeCore

final class EventStoreTests: XCTestCase {
    private typealias Fixtures = RecorderFixtures

    private var clock: TestClock!
    private var store: EventStore!
    private var folder: TemporaryFolder?

    override func setUpWithError() throws {
        clock = TestClock()
        store = try EventStore(path: nil, clock: clock.read)
    }

    override func tearDown() {
        store?.close()
        store = nil
        folder?.remove()
        folder = nil
    }

    private func temporaryPath(_ name: String = "events.sqlite") throws -> String {
        if folder == nil { folder = try TemporaryFolder() }
        return folder!.path(name)
    }

    // MARK: - Round trips

    func testValuesOfEachScalarTypeRoundTrip() throws {
        let values: [RecordedValue] = [
            .null,
            .bool(true), .bool(false),
            .integer(0), .integer(1), .integer(-40), .integer(Int.max), .integer(Int.min),
            .double(21.5), .double(3.0), .double(-0.125), .double(1e-9),
            .string(""), .string("Wohnzimmer – Stehlampe 💡"), .string("1"), .string("true"),
            .data(Data()), .data(Data([0x00, 0xFF, 0x10, 0x00]))
        ]
        for (offset, value) in values.enumerated() {
            let previous = values[(offset + 1) % values.count]
            try store.record(Fixtures.change(at: Double(offset), old: previous, new: value))
        }

        let stored = try store.events(filter: EventFilter(limit: 100)).events.reversed()
        XCTAssertEqual(stored.map(\.newValue), values)
        XCTAssertEqual(stored.map(\.oldValue), values.indices.map { values[($0 + 1) % values.count] })
    }

    func testBooleanAndIntegerStayDistinct() throws {
        try store.record(Fixtures.change(at: 0, old: .bool(true), new: .integer(1)))
        let event = try XCTUnwrap(store.events().events.first)
        XCTAssertEqual(event.oldValue, .bool(true))
        XCTAssertEqual(event.newValue, .integer(1))
        XCTAssertNotEqual(event.oldValue, event.newValue)
    }

    func testEveryFieldRoundTrips() throws {
        let full = RecordedEvent(
            time: Fixtures.at(1.234567), kind: .characteristic, home: "Home", room: "Küche",
            accessoryID: Fixtures.lamp, accessoryName: "Lamp", service: "Lightbulb", serviceID: "svc-9",
            characteristic: "Brightness", oldValue: .integer(10), newValue: .integer(80), source: .own)
        let bare = RecordedEvent(time: Fixtures.at(2), kind: .sceneRun, newValue: .string("Good Night"))
        let ids = try store.record([full, bare])

        let stored = try store.events().events
        XCTAssertEqual(stored.count, 2)
        var expectedBare = bare
        expectedBare.id = ids[1]
        var expectedFull = full
        expectedFull.id = ids[0]
        XCTAssertEqual(stored[0], expectedBare)
        XCTAssertEqual(stored[1].id, expectedFull.id)
        XCTAssertEqual(stored[1].time.timeIntervalSince1970, full.time.timeIntervalSince1970, accuracy: 0.000001)
        expectedFull.time = stored[1].time
        XCTAssertEqual(stored[1], expectedFull)
        XCTAssertNil(stored[0].accessoryID)
        XCTAssertNil(stored[0].characteristic)
    }

    func testKindsOtherThanCharacteristicFit() throws {
        let kinds: [EventKind] = [.reachability, .accessoryAdded, .accessoryRemoved, .sceneRun, .automationRun,
                                  EventKind(rawValue: "room_renamed")]
        for (offset, kind) in kinds.enumerated() {
            try store.record(RecordedEvent(time: Fixtures.at(Double(offset)), kind: kind, accessoryID: Fixtures.lamp))
        }
        XCTAssertEqual(try store.events().events.map(\.kind), kinds.reversed())
        let reachability = try store.events(filter: EventFilter(kind: .reachability)).events
        XCTAssertEqual(reachability.map(\.kind), [.reachability])
    }

    func testCharacteristicIsStoredUnderItsCatalogueName() throws {
        try store.record(Fixtures.change(at: 0, characteristic: "On"))
        try store.record(Fixtures.change(at: 1, characteristic: "00000008-0000-1000-8000-0026BB765291"))
        try store.record(Fixtures.change(at: 2, characteristic: "e863f10d-079e-48ff-8f27-9c2605a29f52"))
        XCTAssertEqual(try store.events().events.map(\.characteristic),
                       ["E863F10D-079E-48FF-8F27-9C2605A29F52", "Brightness", "PowerState"])
    }

    // MARK: - Filtering

    private func seedMixedEvents() throws {
        try store.record([
            Fixtures.change(at: 10),
            Fixtures.change(at: 20, characteristic: "Brightness", old: .integer(0), new: .integer(60), source: .own),
            Fixtures.change(at: 30, device: Fixtures.sensor, name: "Hall Sensor", room: "Hall",
                            service: "MotionSensor", serviceID: "svc-m", characteristic: "MotionDetected"),
            RecordedEvent(time: Fixtures.at(40), kind: .reachability, home: "Home", room: "Hall",
                          accessoryID: Fixtures.sensor, accessoryName: "Hall Sensor",
                          oldValue: .bool(true), newValue: .bool(false)),
            Fixtures.change(at: 50, old: .bool(true), new: .bool(false))
        ])
    }

    private func times(_ filter: EventFilter) throws -> [TimeInterval] {
        try store.events(filter: filter).events.map { $0.time.timeIntervalSince(Fixtures.start) }
    }

    func testEventsComeNewestFirst() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter()), [50, 40, 30, 20, 10])
    }

    func testFilterByDeviceIgnoresCase() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter(deviceID: Fixtures.sensor)), [40, 30])
        XCTAssertEqual(try times(EventFilter(deviceID: Fixtures.sensor.lowercased())), [40, 30])
        XCTAssertEqual(try times(EventFilter(deviceID: "no-such-device")), [])
    }

    func testFilterByRoomHomeServiceKindAndSource() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter(room: "hall")), [40, 30])
        XCTAssertEqual(try times(EventFilter(home: "HOME")), [50, 40, 30, 20, 10])
        XCTAssertEqual(try times(EventFilter(home: "Cabin")), [])
        XCTAssertEqual(try times(EventFilter(service: "motionsensor")), [30])
        XCTAssertEqual(try times(EventFilter(kind: .characteristic)), [50, 30, 20, 10])
        XCTAssertEqual(try times(EventFilter(kind: .reachability)), [40])
        XCTAssertEqual(try times(EventFilter(source: .own)), [20])
        XCTAssertEqual(try times(EventFilter(source: .external)), [50, 40, 30, 10])
    }

    func testFilterByCharacteristicAcceptsNameAliasAndUUID() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter(characteristic: "PowerState")), [50, 10])
        XCTAssertEqual(try times(EventFilter(characteristic: "on")), [50, 10])
        XCTAssertEqual(try times(EventFilter(characteristic: "25")), [50, 10])
        XCTAssertEqual(try times(EventFilter(characteristic: "brightness")), [20])
    }

    func testTimeRangeIncludesFromAndExcludesTo() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter(from: Fixtures.at(20), to: Fixtures.at(40))), [30, 20])
        XCTAssertEqual(try times(EventFilter(from: Fixtures.at(40))), [50, 40])
        XCTAssertEqual(try times(EventFilter(to: Fixtures.at(20))), [10])
    }

    func testFiltersCombine() throws {
        try seedMixedEvents()
        let filter = EventFilter(deviceID: Fixtures.lamp, room: "living room", kind: .characteristic,
                                 characteristic: "On", source: .external, from: Fixtures.at(20))
        XCTAssertEqual(try times(filter), [50])
    }

    func testFilterTextIsBoundNotInterpolated() throws {
        try seedMixedEvents()
        XCTAssertEqual(try times(EventFilter(room: "Hall' OR '1'='1")), [])
        XCTAssertEqual(try times(EventFilter(deviceID: "x'; DROP TABLE events; --")), [])
        XCTAssertEqual(try store.status().eventCount, 5)

        try store.record(Fixtures.change(at: 60, room: "Rob's \"Den\"; DROP TABLE events"))
        XCTAssertEqual(try times(EventFilter(room: "Rob's \"Den\"; DROP TABLE events")), [60])
    }

    func testRangeTheWrongWayRoundIsRejected() {
        XCTAssertThrowsError(try store.events(filter: EventFilter(from: Fixtures.at(10), to: Fixtures.at(5)))) {
            XCTAssertEqual($0 as? RecorderError, .invalidRange)
        }
        XCTAssertThrowsError(try store.history(deviceID: Fixtures.lamp, from: Fixtures.at(10), to: Fixtures.at(5)))
        XCTAssertThrowsError(try store.gaps(from: Fixtures.at(10), to: Fixtures.at(5)))
    }

    // MARK: - Paging

    /// Walks every page and returns the ids in the order they came.
    private func allPages(_ filter: EventFilter, betweenPages: (() throws -> Void)? = nil) throws -> [[Int64]] {
        var filter = filter
        var pages: [[Int64]] = []
        while true {
            let page = try store.events(filter: filter)
            pages.append(page.events.compactMap(\.id))
            guard let next = page.nextCursor else { return pages }
            XCTAssertLessThan(pages.count, 50, "paging does not terminate")
            filter.cursor = next
            try betweenPages?()
        }
    }

    func testPagingIsStableWhenRowsShareATimestamp() throws {
        var inserted: [Int64] = []
        inserted.append(try store.record(Fixtures.change(at: 1)))
        for _ in 0..<7 {
            inserted.append(try store.record(Fixtures.change(at: 5)))
        }
        inserted.append(try store.record(Fixtures.change(at: 9)))
        // Same timestamp again, stored later, so it has the highest id of the group.
        inserted.append(try store.record(Fixtures.change(at: 5)))

        let expected: [Int64] = [inserted[8], inserted[9]] + inserted[1...7].reversed() + [inserted[0]]
        for limit in 1...11 {
            let pages = try allPages(EventFilter(limit: limit))
            XCTAssertEqual(pages.flatMap { $0 }, expected, "limit \(limit)")
            XCTAssertTrue(pages.dropLast().allSatisfy { $0.count == limit }, "limit \(limit)")
        }
    }

    func testEventsRecordedWhilePagingDoNotShiftLaterPages() throws {
        let original = try store.record((0..<6).map { _ in Fixtures.change(at: 5) })
        var extra = 0.0
        let pages = try allPages(EventFilter(limit: 2)) {
            // A newer event and one sharing the timestamp arrive between pages.
            extra += 1
            try self.store.record(Fixtures.change(at: 100 + extra))
            try self.store.record(Fixtures.change(at: 5))
        }
        XCTAssertEqual(pages.flatMap { $0 }, original.reversed())
    }

    func testLastPageHasNoCursor() throws {
        try store.record((0..<4).map { Fixtures.change(at: Double($0)) })
        let first = try store.events(filter: EventFilter(limit: 2))
        XCTAssertEqual(first.events.count, 2)
        XCTAssertNotNil(first.nextCursor)
        let second = try store.events(filter: EventFilter(limit: 2, cursor: first.nextCursor))
        XCTAssertEqual(second.events.count, 2)
        XCTAssertNil(second.nextCursor, "an exactly full last page must not promise another")
        XCTAssertNil(try store.events(filter: EventFilter(limit: 4)).nextCursor)
    }

    func testCursorWorksWithFilters() throws {
        for second in 0..<10 {
            try store.record(Fixtures.change(at: Double(second), device: second % 2 == 0 ? Fixtures.lamp : Fixtures.sensor))
        }
        let pages = try allPages(EventFilter(deviceID: Fixtures.lamp, limit: 2))
        XCTAssertEqual(pages.map(\.count), [2, 2, 1])
        let events = try store.events(filter: EventFilter(deviceID: Fixtures.lamp)).events
        XCTAssertEqual(pages.flatMap { $0 }, events.compactMap(\.id))
    }

    func testLimitIsClamped() throws {
        try store.record((0..<3).map { Fixtures.change(at: Double($0)) })
        XCTAssertEqual(try store.events(filter: EventFilter(limit: 0)).events.count, 1)
        XCTAssertEqual(try store.events(filter: EventFilter(limit: -5)).events.count, 1)
        XCTAssertEqual(try store.events(filter: EventFilter(limit: 1_000_000)).events.count, 3)
    }

    func testInvalidCursorIsRejected() {
        for cursor in ["", "abc", "12", "12:", ":3", "1:2:3", "1; DROP TABLE events"] {
            XCTAssertThrowsError(try store.events(filter: EventFilter(cursor: cursor)), cursor) { error in
                XCTAssertEqual(error as? RecorderError, .invalidCursor(cursor))
            }
        }
    }

    // MARK: - History

    func testHistoryGivesValuesAndNumericSummaryPerCharacteristic() throws {
        try store.record([
            Fixtures.change(at: 10, characteristic: "Brightness", old: .integer(0), new: .integer(40)),
            Fixtures.change(at: 20, characteristic: "Brightness", old: .integer(40), new: .integer(90), source: .own),
            Fixtures.change(at: 30, characteristic: "Brightness", old: .integer(90), new: .integer(15)),
            Fixtures.change(at: 12, old: .bool(false), new: .bool(true)),
            Fixtures.change(at: 35, old: .bool(true), new: .bool(false)),
            // Another device, another kind, and outside the range: none of these belong.
            Fixtures.change(at: 15, device: Fixtures.sensor, characteristic: "Brightness", new: .integer(100)),
            RecordedEvent(time: Fixtures.at(16), kind: .reachability, accessoryID: Fixtures.lamp, newValue: .bool(false)),
            Fixtures.change(at: 5, characteristic: "Brightness", new: .integer(1)),
            Fixtures.change(at: 40, characteristic: "Brightness", new: .integer(100))
        ])

        let history = try store.history(deviceID: Fixtures.lamp.lowercased(), from: Fixtures.at(10), to: Fixtures.at(40))
        XCTAssertEqual(history.accessoryName, "Lamp")
        XCTAssertEqual(history.characteristics.map(\.characteristic), ["Brightness", "PowerState"])

        let brightness = history.characteristics[0]
        XCTAssertEqual(brightness.count, 3)
        XCTAssertEqual(brightness.minimum, 15)
        XCTAssertEqual(brightness.maximum, 90)
        XCTAssertEqual(brightness.last, .integer(15))
        XCTAssertEqual(brightness.lastTime, Fixtures.at(30))
        XCTAssertFalse(brightness.truncated)
        XCTAssertEqual(brightness.points, [
            HistoryPoint(time: Fixtures.at(10), value: .integer(40), source: .external),
            HistoryPoint(time: Fixtures.at(20), value: .integer(90), source: .own),
            HistoryPoint(time: Fixtures.at(30), value: .integer(15), source: .external)
        ])

        let power = history.characteristics[1]
        XCTAssertEqual(power.count, 2)
        XCTAssertNil(power.minimum, "an on/off state has no minimum")
        XCTAssertNil(power.maximum)
        XCTAssertEqual(power.last, .bool(false))
        XCTAssertNil(power.dictionary["minimum"])
    }

    func testHistorySummarisesFloatsAndMixedNumbers() throws {
        try store.record([
            Fixtures.change(at: 1, characteristic: "CurrentTemperature", new: .double(21.5)),
            Fixtures.change(at: 2, characteristic: "CurrentTemperature", new: .double(-3.25)),
            Fixtures.change(at: 3, characteristic: "CurrentTemperature", new: .integer(22)),
            Fixtures.change(at: 4, characteristic: "CurrentTemperature", new: .null)
        ])
        let temperature = try XCTUnwrap(
            store.history(deviceID: Fixtures.lamp, from: Fixtures.at(0), to: Fixtures.at(10)).characteristics.first)
        XCTAssertEqual(temperature.count, 4)
        XCTAssertEqual(temperature.minimum, -3.25)
        XCTAssertEqual(temperature.maximum, 22)
        XCTAssertEqual(temperature.last, .null)
    }

    func testHistoryKeepsServicesOfOneTypeApart() throws {
        try store.record([
            Fixtures.change(at: 1, service: "Outlet", serviceID: "left", new: .bool(true)),
            Fixtures.change(at: 2, service: "Outlet", serviceID: "right", new: .bool(false)),
            Fixtures.change(at: 3, service: "Outlet", serviceID: "left", new: .bool(false))
        ])
        let history = try store.history(deviceID: Fixtures.lamp, from: Fixtures.at(0), to: Fixtures.at(10))
        XCTAssertEqual(history.characteristics.map(\.serviceID), ["left", "right"])
        XCTAssertEqual(history.characteristics.map(\.count), [2, 1])
    }

    func testHistoryListsOnlyTheNewestValuesWhenThereAreTooMany() throws {
        try store.record((1...10).map {
            Fixtures.change(at: Double($0), characteristic: "Brightness", new: .integer($0 * 10))
        })
        let history = try store.history(deviceID: Fixtures.lamp, from: Fixtures.at(0), to: Fixtures.at(100),
                                        limitPerCharacteristic: 3)
        let brightness = try XCTUnwrap(history.characteristics.first)
        XCTAssertTrue(brightness.truncated)
        XCTAssertEqual(brightness.points.map(\.value), [.integer(80), .integer(90), .integer(100)])
        XCTAssertEqual(brightness.count, 10, "the summary still covers every change")
        XCTAssertEqual(brightness.minimum, 10)
        XCTAssertEqual(brightness.maximum, 100)
    }

    func testHistoryOfAnUnknownDeviceIsEmpty() throws {
        let history = try store.history(deviceID: "nobody", from: Fixtures.at(0), to: Fixtures.at(10))
        XCTAssertTrue(history.characteristics.isEmpty)
        XCTAssertNil(history.accessoryName)
    }

    // MARK: - Sessions, status and gaps

    func testStatusBeforeAndDuringASession() throws {
        var status = try store.status()
        XCTAssertFalse(status.isRunning)
        XCTAssertNil(status.runningSince)
        XCTAssertEqual(status.eventCount, 0)
        XCTAssertNil(status.oldestEvent)
        XCTAssertNil(status.coverageFrom)
        XCTAssertEqual(status.retention, 30 * 86_400)
        XCTAssertEqual(status.schemaVersion, 1)
        XCTAssertNil(status.path)
        XCTAssertGreaterThan(status.databaseSizeBytes, 0)

        clock.now = Fixtures.at(100)
        try store.startSession()
        try store.record([Fixtures.change(at: 110), Fixtures.change(at: 130)])
        clock.now = Fixtures.at(160)
        try store.heartbeat()

        status = try store.status()
        XCTAssertTrue(status.isRunning)
        XCTAssertEqual(status.runningSince, Fixtures.at(100))
        XCTAssertEqual(status.lastHeartbeat, Fixtures.at(160))
        XCTAssertEqual(status.eventCount, 2)
        XCTAssertEqual(status.oldestEvent, Fixtures.at(110))
        XCTAssertEqual(status.newestEvent, Fixtures.at(130))
        XCTAssertEqual(status.coverageFrom, Fixtures.at(100))

        clock.now = Fixtures.at(200)
        try store.stopSession()
        status = try store.status()
        XCTAssertFalse(status.isRunning)
        XCTAssertNil(status.runningSince)
        XCTAssertEqual(status.coverageFrom, Fixtures.at(100))
    }

    func testStatusReportsFileSizeAndPath() throws {
        let path = try temporaryPath()
        let fileStore = try EventStore(path: path, retention: 7 * 86_400)
        defer { fileStore.close() }
        let empty = try fileStore.status()
        XCTAssertEqual(empty.path, path)
        XCTAssertEqual(empty.retention, 7 * 86_400)
        XCTAssertGreaterThan(empty.databaseSizeBytes, 0)

        try fileStore.record((0..<2000).map { Fixtures.change(at: Double($0)) })
        XCTAssertGreaterThan(try fileStore.status().databaseSizeBytes, empty.databaseSizeBytes)
    }

    func testGapsBetweenCleanSessions() throws {
        clock.now = Fixtures.at(10)
        try store.startSession()
        clock.now = Fixtures.at(20)
        try store.stopSession()
        clock.now = Fixtures.at(50)
        try store.startSession()
        clock.now = Fixtures.at(70)
        try store.stopSession()
        clock.now = Fixtures.at(1000)

        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(100)), [
            CoverageGap(from: Fixtures.at(0), to: Fixtures.at(10)),
            CoverageGap(from: Fixtures.at(20), to: Fixtures.at(50)),
            CoverageGap(from: Fixtures.at(70), to: Fixtures.at(100))
        ])
        XCTAssertEqual(try store.gaps(from: Fixtures.at(12), to: Fixtures.at(18)), [], "inside one session")
        XCTAssertEqual(try store.gaps(from: Fixtures.at(15), to: Fixtures.at(60)),
                       [CoverageGap(from: Fixtures.at(20), to: Fixtures.at(50))])
        XCTAssertEqual(try store.gaps(from: Fixtures.at(25), to: Fixtures.at(40)),
                       [CoverageGap(from: Fixtures.at(25), to: Fixtures.at(40))], "wholly inside a gap")
        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(100), minimumDuration: 20).map(\.duration),
                       [30, 30])
    }

    func testNoSessionsAtAllIsOneGap() throws {
        clock.now = Fixtures.at(1000)
        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(100)),
                       [CoverageGap(from: Fixtures.at(0), to: Fixtures.at(100))])
    }

    func testOpenSessionCoversUpToNowAndTheFutureIsNotAGap() throws {
        clock.now = Fixtures.at(10)
        try store.startSession()
        clock.now = Fixtures.at(500)   // no heartbeat since the start

        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(400)),
                       [CoverageGap(from: Fixtures.at(0), to: Fixtures.at(10))])
        XCTAssertEqual(try store.gaps(from: Fixtures.at(100), to: Fixtures.at(9999)), [])
        XCTAssertEqual(try store.gaps(from: Fixtures.at(600), to: Fixtures.at(700)), [], "entirely in the future")
    }

    func testCrashedSessionCoversOnlyUpToItsLastHeartbeat() throws {
        let path = try temporaryPath()

        // First run: clean.
        var run = try EventStore(path: path, clock: clock.read)
        clock.now = Fixtures.at(10)
        try run.startSession()
        clock.now = Fixtures.at(20)
        try run.stopSession()
        run.close()

        // Second run: starts at 30, last heartbeat at 40, then the process dies.
        run = try EventStore(path: path, clock: clock.read)
        clock.now = Fixtures.at(30)
        try run.startSession()
        try run.record(Fixtures.change(at: 35))
        clock.now = Fixtures.at(40)
        try run.heartbeat()
        clock.now = Fixtures.at(47)
        run.close()   // no stopSession

        // Third run: starts at 60 and is still going at 80.
        run = try EventStore(path: path, clock: clock.read)
        defer { run.close() }
        clock.now = Fixtures.at(60)
        try run.startSession()
        clock.now = Fixtures.at(80)

        XCTAssertEqual(try run.gaps(from: Fixtures.at(0), to: Fixtures.at(100)), [
            CoverageGap(from: Fixtures.at(0), to: Fixtures.at(10)),
            CoverageGap(from: Fixtures.at(20), to: Fixtures.at(30)),
            CoverageGap(from: Fixtures.at(40), to: Fixtures.at(60))
        ])
        XCTAssertEqual(try run.status().coverageFrom, Fixtures.at(10))
        XCTAssertEqual(try run.status().runningSince, Fixtures.at(60))
    }

    func testCrashBeforeAnyHeartbeatLeavesAZeroLengthSession() throws {
        let path = try temporaryPath()
        var run = try EventStore(path: path, clock: clock.read)
        clock.now = Fixtures.at(30)
        try run.startSession()
        run.close()

        run = try EventStore(path: path, clock: clock.read)
        defer { run.close() }
        clock.now = Fixtures.at(100)
        XCTAssertEqual(try run.gaps(from: Fixtures.at(0), to: Fixtures.at(90)),
                       [CoverageGap(from: Fixtures.at(0), to: Fixtures.at(90))])
    }

    func testStartingTwiceStopsTheFirstSession() throws {
        clock.now = Fixtures.at(10)
        try store.startSession()
        clock.now = Fixtures.at(20)
        try store.startSession()
        clock.now = Fixtures.at(30)
        try store.stopSession()
        try store.stopSession()   // harmless
        try store.heartbeat()     // harmless
        clock.now = Fixtures.at(100)

        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(50)), [
            CoverageGap(from: Fixtures.at(0), to: Fixtures.at(10)),
            CoverageGap(from: Fixtures.at(30), to: Fixtures.at(50))
        ])
    }

    // MARK: - Retention

    func testPruneDeletesOnlyOlderEvents() throws {
        try store.record((0..<10).map { Fixtures.change(at: Double($0) * 10) })
        XCTAssertEqual(try store.prune(olderThan: Fixtures.at(40)), 4)
        XCTAssertEqual(try times(EventFilter()), [90, 80, 70, 60, 50, 40])
        XCTAssertEqual(try store.prune(olderThan: Fixtures.at(40)), 0)
        XCTAssertEqual(try store.status().oldestEvent, Fixtures.at(40))
    }

    func testPruneExpiredUsesTheRetentionPeriod() throws {
        let day: TimeInterval = 86_400
        try store.record([
            Fixtures.change(at: 0),
            Fixtures.change(at: 10 * day),
            Fixtures.change(at: 25 * day),
            Fixtures.change(at: 39 * day)
        ])
        clock.now = Fixtures.at(40 * day)

        XCTAssertEqual(try store.pruneExpired(), 1, "30 days by default")
        XCTAssertEqual(try store.status().eventCount, 3)

        store.retention = 7 * day
        XCTAssertEqual(store.retention, 7 * day)
        XCTAssertEqual(try store.status().retention, 7 * day)
        XCTAssertEqual(try store.pruneExpired(), 2)
        XCTAssertEqual(try times(EventFilter()), [39 * day])

        store.retention = -1
        XCTAssertEqual(store.retention, 0, "never negative")
    }

    func testPruneKeepsSessionsAndNeverReusesIds() throws {
        clock.now = Fixtures.at(10)
        try store.startSession()
        let first = try store.record(Fixtures.change(at: 15))
        clock.now = Fixtures.at(20)
        try store.stopSession()

        XCTAssertEqual(try store.prune(olderThan: Fixtures.at(1000)), 1)
        clock.now = Fixtures.at(2000)
        XCTAssertEqual(try store.gaps(from: Fixtures.at(0), to: Fixtures.at(30)), [
            CoverageGap(from: Fixtures.at(0), to: Fixtures.at(10)),
            CoverageGap(from: Fixtures.at(20), to: Fixtures.at(30))
        ])
        XCTAssertGreaterThan(try store.record(Fixtures.change(at: 1500)), first)
    }

    // MARK: - Files and schema

    func testHistoryIsIntactAfterReopeningAFileDatabase() throws {
        let path = try temporaryPath("nested/folder/events.sqlite")
        var fileStore = try EventStore(path: path, clock: clock.read)
        clock.now = Fixtures.at(0)
        try fileStore.startSession()
        let ids = try fileStore.record([
            Fixtures.change(at: 1, characteristic: "Brightness", old: .integer(0), new: .integer(55), source: .own),
            Fixtures.change(at: 2, characteristic: "CurrentTemperature", new: .double(19.5)),
            Fixtures.change(at: 3, characteristic: "Name", new: .string("Stehlampe")),
            Fixtures.change(at: 4, new: .bool(true)),
            Fixtures.change(at: 5, characteristic: "Logs", new: .data(Data([1, 2, 3])))
        ])
        let before = try fileStore.events().events
        clock.now = Fixtures.at(6)
        try fileStore.stopSession()
        fileStore.close()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        fileStore = try EventStore(path: path, clock: clock.read)
        defer { fileStore.close() }
        XCTAssertEqual(try fileStore.events().events, before)
        XCTAssertEqual(before.map(\.newValue),
                       [.data(Data([1, 2, 3])), .bool(true), .string("Stehlampe"), .double(19.5), .integer(55)])

        let history = try fileStore.history(deviceID: Fixtures.lamp, from: Fixtures.at(0), to: Fixtures.at(10))
        XCTAssertEqual(history.characteristics.map(\.characteristic),
                       ["Brightness", "CurrentTemperature", "Logs", "Name", "PowerState"])
        XCTAssertEqual(history.characteristics[0].points,
                       [HistoryPoint(time: Fixtures.at(1), value: .integer(55), source: .own)])

        XCTAssertFalse(try fileStore.status().isRunning, "a reopened store has no session until one is started")
        XCTAssertEqual(try fileStore.status().eventCount, 5)
        XCTAssertGreaterThan(try fileStore.record(Fixtures.change(at: 7)), ids.max()!)
        clock.now = Fixtures.at(50)
        XCTAssertEqual(try fileStore.gaps(from: Fixtures.at(0), to: Fixtures.at(20)),
                       [CoverageGap(from: Fixtures.at(6), to: Fixtures.at(20))])
    }

    func testSchemaVersionIsStoredInUserVersion() throws {
        let path = try temporaryPath()
        try EventStore(path: path).close()

        let connection = try SQLiteConnection(path: path)
        defer { connection.close() }
        var version: Int64 = -1
        try connection.run("PRAGMA user_version", operation: "test") { version = $0.int(0) }
        XCTAssertEqual(version, Int64(EventStore.schemaVersion))

        var tables: [String] = []
        try connection.run("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
                           operation: "test") { tables.append($0.text(0) ?? "") }
        XCTAssertEqual(tables, ["events", "sessions"])
    }

    func testADatabaseFromANewerVersionIsRefused() throws {
        let path = try temporaryPath()
        let connection = try SQLiteConnection(path: path)
        try connection.run("PRAGMA user_version = 99", operation: "test")
        connection.close()

        XCTAssertThrowsError(try EventStore(path: path)) { error in
            XCTAssertEqual(error as? RecorderError, .unsupportedSchema(found: 99, supported: EventStore.schemaVersion))
        }
    }

    func testAnUnopenablePathThrows() throws {
        let path = try temporaryPath("events.sqlite")
        // A folder where the database file should be.
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        XCTAssertThrowsError(try EventStore(path: path)) { error in
            guard case .database = error as? RecorderError else { return XCTFail("unexpected error \(error)") }
        }
    }

    func testAClosedStoreThrows() throws {
        try store.record(Fixtures.change(at: 0))
        store.close()
        store.close()   // harmless
        XCTAssertThrowsError(try store.record(Fixtures.change(at: 1))) {
            XCTAssertEqual($0 as? RecorderError, .closed)
        }
        XCTAssertThrowsError(try store.events())
        XCTAssertThrowsError(try store.status())
    }

    func testABatchIsAllOrNothing() throws {
        let path = try temporaryPath()
        let fileStore = try EventStore(path: path)
        defer { fileStore.close() }
        try fileStore.record(Fixtures.change(at: 0))

        // A trigger added through a second connection makes the second insert of a batch fail.
        let other = try SQLiteConnection(path: path)
        defer { other.close() }
        try other.run("CREATE TRIGGER refuse BEFORE INSERT ON events WHEN NEW.room = 'Forbidden' BEGIN SELECT RAISE(ABORT, 'refused'); END",
                      operation: "test")

        XCTAssertThrowsError(try fileStore.record([Fixtures.change(at: 1), Fixtures.change(at: 2, room: "Forbidden")]))
        XCTAssertEqual(try fileStore.status().eventCount, 1)
        try fileStore.record([Fixtures.change(at: 3), Fixtures.change(at: 4)])
        XCTAssertEqual(try fileStore.status().eventCount, 3)
    }

    // MARK: - Concurrency

    func testConcurrentWritersAndReadersAreSerialised() throws {
        let store = try XCTUnwrap(self.store)
        let failures = NSLock()
        var errors: [Error] = []
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            do {
                for index in 0..<50 {
                    try store.record(Fixtures.change(at: Double(index), device: "device-\(worker)"))
                    if index % 10 == 0 {
                        _ = try store.events(filter: EventFilter(deviceID: "device-\(worker)", limit: 5))
                        _ = try store.status()
                    }
                }
            } catch {
                failures.withLock { errors.append(error) }
            }
        }
        XCTAssertTrue(errors.isEmpty, "\(errors)")
        XCTAssertEqual(try store.status().eventCount, 400)
        XCTAssertEqual(try store.events(filter: EventFilter(deviceID: "device-3", limit: 1000)).events.count, 50)
        XCTAssertEqual(Set(try store.events(filter: EventFilter(limit: 1000)).events.compactMap(\.id)).count, 400)
    }

    // MARK: - JSON

    func testResultsAreJSONSerialisable() throws {
        clock.now = Fixtures.at(0)
        try store.startSession()
        try store.record([
            Fixtures.change(at: 1, characteristic: "CurrentDoorState", old: .integer(1), new: .integer(3)),
            Fixtures.change(at: 2, characteristic: "Logs", new: .data(Data([0xDE, 0xAD]))),
            Fixtures.change(at: 3, characteristic: "CurrentTemperature", new: .double(21.5)),
            RecordedEvent(time: Fixtures.at(4), kind: .sceneRun, newValue: .string("Good Night"))
        ])
        clock.now = Fixtures.at(10)

        let page = try store.events(filter: EventFilter(limit: 3))
        let history = try store.history(deviceID: Fixtures.lamp, from: Fixtures.at(0), to: Fixtures.at(10))
        let gaps = try store.gaps(from: Fixtures.at(-60), to: Fixtures.at(10))
        let objects: [[String: Any]] = [
            page.dictionary, history.dictionary, try store.status().dictionary, ["gaps": gaps.map(\.dictionary)]
        ]
        for object in objects {
            XCTAssertTrue(JSONSerialization.isValidJSONObject(object), "\(object)")
            XCTAssertNotNil(MCPJSON.prettyString(object))
        }

        XCTAssertEqual(page.dictionary["count"] as? Int, 3)
        XCTAssertNotNil(page.dictionary["nextCursor"] as? String)

        let door = try XCTUnwrap(store.events(filter: EventFilter(characteristic: "CurrentDoorState")).events.first).dictionary
        XCTAssertEqual(door["time"] as? String, "2027-01-15T08:00:01.000Z")
        XCTAssertEqual(door["kind"] as? String, "characteristic")
        XCTAssertEqual(door["oldValue"] as? Int, 1)
        XCTAssertEqual(door["newValue"] as? Int, 3)
        XCTAssertEqual(door["oldLabel"] as? String, "closed")
        XCTAssertEqual(door["newLabel"] as? String, "closing")
        XCTAssertEqual(door["source"] as? String, "external")
        XCTAssertEqual(door["accessoryId"] as? String, Fixtures.lamp)

        let scene = try XCTUnwrap(page.events.first).dictionary
        XCTAssertTrue(scene["accessoryId"] is NSNull)
        XCTAssertNil(scene["newLabel"])

        let doorHistory = try XCTUnwrap(history.characteristics.first { $0.characteristic == "CurrentDoorState" }).dictionary
        XCTAssertEqual(doorHistory["lastLabel"] as? String, "closing")
        let logs = try XCTUnwrap(history.characteristics.first { $0.characteristic == "Logs" })
        XCTAssertEqual(logs.dictionary["last"] as? String, "3q0=")

        XCTAssertEqual(gaps.first?.dictionary["seconds"] as? Double, 60)
        XCTAssertEqual(try store.status().dictionary["retentionDays"] as? Double, 30)
    }

    func testErrorsCarryAMessageAndFields() {
        let errors: [RecorderError] = [
            .database(operation: "open", code: 14, detail: "unable to open database file"),
            .unsupportedSchema(found: 9, supported: 1),
            .invalidCursor("nope"),
            .invalidRange,
            .closed
        ]
        for error in errors {
            XCTAssertFalse(error.message.isEmpty)
            XCTAssertEqual(error.localizedDescription, error.message)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(error.fields))
        }
        XCTAssertEqual(errors[0].fields["sqliteCode"] as? Int, 14)
        XCTAssertEqual(errors[1].fields["schemaVersion"] as? Int, 9)
        XCTAssertEqual(errors[2].fields["cursor"] as? String, "nope")
    }
}
