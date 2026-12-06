import XCTest
@testable import AppleHomeCore

final class EventThrottleTests: XCTestCase {
    private let lamp = RecorderFixtures.lamp
    private let sensor = RecorderFixtures.sensor
    private let eveWatts = "E863F10D-079E-48FF-8F27-9C2605A29F52"

    private var clock: TestClock!

    override func setUp() {
        clock = TestClock()
    }

    private func throttle(_ intervals: [String: TimeInterval] = ["CurrentTemperature": 60],
                          defaultInterval: TimeInterval = 0) -> EventThrottle {
        EventThrottle(intervals: intervals, defaultInterval: defaultInterval, clock: clock.read)
    }

    func testChattyCharacteristicIsDroppedInsideItsInterval() {
        let throttle = throttle()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        clock.advance(1)
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        clock.advance(58.9)
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        clock.advance(0.1)
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"), "exactly one interval later")
        clock.advance(59)
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"),
                       "the interval runs from the last recorded change, not the first")
    }

    func testDroppedChangesDoNotExtendTheInterval() {
        let throttle = throttle()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        for _ in 0..<59 {
            clock.advance(1)
            XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        }
        clock.advance(1)
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
    }

    func testStateChangesAlwaysPass() {
        let throttle = throttle()
        for name in ["PowerState", "MotionDetected", "LockCurrentState", "ContactSensorState", "Brightness"] {
            for _ in 0..<5 {
                XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: name), name)
            }
        }
    }

    func testEachAccessoryAndServiceHasItsOwnInterval() {
        let throttle = throttle()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, serviceID: "a", characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, serviceID: "b", characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, serviceID: "a", characteristic: "CurrentTemperature"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, serviceID: "a", characteristic: "CurrentTemperature"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor.lowercased(), serviceID: "b", characteristic: "CurrentTemperature"),
                       "accessory ids match without regard to case")
    }

    func testEachCharacteristicHasItsOwnInterval() {
        let throttle = throttle(["CurrentTemperature": 60, "CurrentRelativeHumidity": 10])
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentRelativeHumidity"))
        clock.advance(10)
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentRelativeHumidity"))
    }

    func testNamesAliasesAndUUIDsAreOneCharacteristic() {
        let throttle = throttle(["On": 30, eveWatts.lowercased(): 30])
        XCTAssertEqual(throttle.interval(for: "PowerState"), 30)
        XCTAssertEqual(throttle.interval(for: "25"), 30)
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "PowerState"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: "on"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: "00000025-0000-1000-8000-0026BB765291"))

        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: eveWatts))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: eveWatts.lowercased()))
    }

    func testDefaultsThrottleMeasurementsAndNothingElse() {
        let throttle = EventThrottle(clock: clock.read)
        for name in ["CurrentTemperature", "CurrentRelativeHumidity", "CurrentAmbientLightLevel", "PM2_5Density", eveWatts] {
            XCTAssertEqual(throttle.interval(for: name), 60, name)
        }
        for name in ["PowerState", "Brightness", "MotionDetected", "LockCurrentState", "CurrentDoorState",
                     "TargetTemperature", "OccupancyDetected", "SomeVendorThing"] {
            XCTAssertEqual(throttle.interval(for: name), 0, name)
        }
        // Every default name is one the catalogue knows, or a UUID.
        for name in EventThrottle.defaultIntervals.keys where UUID(uuidString: name) == nil {
            XCTAssertNotNil(HAPCatalogue.characteristic(named: name), name)
        }
    }

    func testIntervalsAreConfigurable() {
        let throttle = throttle()
        throttle.setInterval(5, for: "Brightness")
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "Brightness"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: "Brightness"))

        throttle.setInterval(0, for: "CurrentTemperature")
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))

        throttle.setInterval(-10, for: "Hue")
        XCTAssertEqual(throttle.interval(for: "Hue"), 0)
    }

    func testDefaultIntervalAppliesToEverythingWithoutItsOwn() {
        let throttle = throttle(["PowerState": 0], defaultInterval: 20)
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "Brightness"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: "Brightness"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "PowerState"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "PowerState"), "zero overrides the default")

        throttle.setInterval(nil, for: "PowerState")
        XCTAssertEqual(throttle.interval(for: "PowerState"), 20)
        throttle.defaultInterval = 0
        XCTAssertEqual(throttle.interval(for: "PowerState"), 0)
        XCTAssertEqual(throttle.defaultInterval, 0)
    }

    func testResetLetsTheNextChangePass() {
        let throttle = throttle()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "CurrentTemperature"))

        throttle.reset(accessoryID: sensor.lowercased())
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        XCTAssertFalse(throttle.shouldRecord(accessoryID: lamp, characteristic: "CurrentTemperature"))

        throttle.reset()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: lamp, characteristic: "CurrentTemperature"))
    }

    func testAClockSetBackDoesNotSilenceACharacteristic() {
        let throttle = throttle()
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        clock.advance(-3600)
        XCTAssertTrue(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
        clock.advance(30)
        XCTAssertFalse(throttle.shouldRecord(accessoryID: sensor, characteristic: "CurrentTemperature"))
    }

    func testConcurrentCallersLetExactlyOneChangeThrough() {
        let throttle = throttle()
        let lock = NSLock()
        var passed = 0
        DispatchQueue.concurrentPerform(iterations: 200) { _ in
            if throttle.shouldRecord(accessoryID: self.sensor, characteristic: "CurrentTemperature") {
                lock.withLock { passed += 1 }
            }
        }
        XCTAssertEqual(passed, 1)
    }
}
