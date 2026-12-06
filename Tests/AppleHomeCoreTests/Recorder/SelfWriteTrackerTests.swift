import XCTest
@testable import AppleHomeCore

final class SelfWriteTrackerTests: XCTestCase {
    private let lamp = RecorderFixtures.lamp
    private let sensor = RecorderFixtures.sensor

    private var clock: TestClock!
    private var tracker: SelfWriteTracker!

    override func setUp() {
        clock = TestClock()
        tracker = SelfWriteTracker(window: 10, clock: clock.read)
    }

    func testAChangeNobodyRegisteredIsExternal() {
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)
    }

    func testARegisteredWriteIsTaggedSelf() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        clock.advance(2)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .own)
        XCTAssertEqual(EventSource.own.rawValue, "self")
    }

    func testEachWriteAccountsForOneChange() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .own)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)

        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(50))
        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(50))
        XCTAssertEqual(tracker.pendingCount, 2)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(50)), .own)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(50)), .own)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(50)), .external)
    }

    func testADifferentValueAccessoryOrCharacteristicIsExternal() {
        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(50))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(60)), .external)
        XCTAssertEqual(tracker.source(accessoryID: sensor, characteristic: "Brightness", value: .integer(50)), .external)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Hue", value: .integer(50)), .external)
        XCTAssertEqual(tracker.pendingCount, 1, "none of those used the registered write up")
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(50)), .own)
    }

    func testEntriesExpireAfterTheWindow() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        clock.advance(10)
        XCTAssertEqual(tracker.pendingCount, 1, "still inside the window at its edge")
        clock.advance(0.5)
        XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)
    }

    func testOnlyExpiredEntriesGo() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        clock.advance(8)
        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(20))
        clock.advance(5)
        XCTAssertEqual(tracker.pendingCount, 1)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .integer(20)), .own)
    }

    func testValuesMatchAcrossTheFormsHomeKitReportsThemIn() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .integer(1)), .own)

        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(50))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .double(50.0)), .own)

        tracker.register(accessoryID: lamp, characteristic: "TargetTemperature", value: .double(21.5))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "TargetTemperature", value: .double(21.50004)), .own)

        tracker.register(accessoryID: lamp, characteristic: "TargetTemperature", value: .double(21.5))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "TargetTemperature", value: .double(21.6)), .external)

        tracker.register(accessoryID: lamp, characteristic: "Name", value: .string("Lamp"))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Name", value: .string("lamp")), .external)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Name", value: .string("Lamp")), .own)

        tracker.register(accessoryID: lamp, characteristic: "Brightness", value: .integer(1))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "Brightness", value: .string("1")), .external)
    }

    func testNamesAliasesUUIDsAndIdCaseAreNormalised() {
        tracker.register(accessoryID: lamp, characteristic: "On", value: .bool(false))
        XCTAssertEqual(tracker.source(accessoryID: lamp.lowercased(),
                                      characteristic: "00000025-0000-1000-8000-0026BB765291", value: .bool(false)), .own)
    }

    func testServiceIdNarrowsTheMatchWhenBothSidesGiveOne() {
        tracker.register(accessoryID: lamp, serviceID: "left", characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.source(accessoryID: lamp, serviceID: "right", characteristic: "PowerState", value: .bool(true)), .external)
        XCTAssertEqual(tracker.source(accessoryID: lamp, serviceID: "left", characteristic: "PowerState", value: .bool(true)), .own)

        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.source(accessoryID: lamp, serviceID: "right", characteristic: "PowerState", value: .bool(true)), .own)

        tracker.register(accessoryID: lamp, serviceID: "left", characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .own)
    }

    func testAFailedWriteCanBeCancelled() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        tracker.cancel(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        XCTAssertEqual(tracker.pendingCount, 0)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)
        tracker.cancel(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))   // harmless
    }

    func testAClockSetBackDropsStaleEntries() {
        tracker.register(accessoryID: lamp, characteristic: "PowerState", value: .bool(true))
        clock.advance(-3600)
        XCTAssertEqual(tracker.source(accessoryID: lamp, characteristic: "PowerState", value: .bool(true)), .external)
    }

    func testConcurrentUseKeepsTheBooks() {
        let tracker = SelfWriteTracker(window: 60, clock: clock.read)
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            tracker.register(accessoryID: self.lamp, characteristic: "Brightness", value: .integer(index))
        }
        XCTAssertEqual(tracker.pendingCount, 100)
        let lock = NSLock()
        var own = 0
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            if tracker.source(accessoryID: self.lamp, characteristic: "Brightness", value: .integer(index % 100)) == .own {
                lock.withLock { own += 1 }
            }
        }
        XCTAssertEqual(own, 100)
        XCTAssertEqual(tracker.pendingCount, 0)
    }
}
