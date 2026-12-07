import XCTest
@testable import AppleHomeCore

@MainActor
final class DeviceCoreTests: XCTestCase {
    private enum T {
        static func u(_ short: String) -> String { HAPUUID.normalize(short) }
        static let lock = u("45"), windowCovering = u("8C"), fanV2 = u("B7"), battery = u("96"), valve = u("D0")
        static let security = u("7E"), speaker = u("113"), television = u("D8"), temperature = u("8A"), garage = u("41")
        static let lockCurrent = u("1D"), lockTarget = u("1E"), targetPosition = u("7C"), currentPosition = u("6D")
        static let holdPosition = u("6F"), active = u("B0"), rotationSpeed = u("29"), rotationDirection = u("28")
        static let swingMode = u("B6"), batteryLevel = u("68"), lowBattery = u("79"), chargingState = u("8F")
        static let securityTarget = u("67"), setDuration = u("D3"), volume = u("119"), mute = u("11A")
        static let hue = u("13"), saturation = u("2F"), colorTemperature = u("CE"), currentTemperature = u("11")
        static let doorTarget = u("32"), tiltTarget = u("7B")
    }

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    private func int(_ type: String, _ value: Int, writable: Bool = true, valid: [Int]? = nil,
                     min: Double? = nil, max: Double? = nil) -> FakeCharacteristic {
        FakeCharacteristic(type, value: value, properties: .init(readable: true, writable: writable, notifying: true),
                           metadata: .init(format: "uint8", minimum: min, maximum: max, validValues: valid))
    }

    private struct World {
        let home: FakeHome
        let lockTarget: FakeCharacteristic
        let blindTarget: FakeCharacteristic
        let hold: FakeCharacteristic
        let fanActive: FakeCharacteristic
        let speed: FakeCharacteristic
        let direction: FakeCharacteristic
        let swing: FakeCharacteristic
        let alarm: FakeCharacteristic
        let hue: FakeCharacteristic
        let saturation: FakeCharacteristic
        let lampPower: FakeCharacteristic
        let lock: FakeAccessory
    }

    private func world() -> World {
        let hall = FakeRoom("Hall"), lounge = FakeRoom("Lounge")
        let lockTarget = int(T.lockTarget, 1, valid: [0, 1])
        let lock = FakeAccessory("Front Door", room: hall, services: [
            .info(),
            FakeService("Front Door", type: T.lock, isPrimary: true,
                        characteristics: [int(T.lockCurrent, 1, writable: false), lockTarget]),
            FakeService("Battery", type: T.battery, characteristics: [
                int(T.batteryLevel, 15, writable: false), int(T.lowBattery, 1, writable: false), int(T.chargingState, 0, writable: false)])
        ])
        let blindTarget = int(T.targetPosition, 0, min: 0, max: 100), hold = FakeCharacteristic(T.holdPosition, value: false, metadata: .init(format: "bool"))
        let blind = FakeAccessory("Blind", room: lounge, services: [
            .info(), FakeService("Blind", type: T.windowCovering, isPrimary: true,
                                 characteristics: [int(T.currentPosition, 0, writable: false), blindTarget, hold])
        ])
        let fanActive = int(T.active, 0, valid: [0, 1]), speed = int(T.rotationSpeed, 20, min: 0, max: 100)
        let direction = int(T.rotationDirection, 0, valid: [0, 1]), swing = int(T.swingMode, 0, valid: [0, 1])
        let fan = FakeAccessory("Fan", room: lounge, isReachable: false, services: [
            .info(), FakeService("Fan", type: T.fanV2, isPrimary: true, characteristics: [fanActive, speed, direction, swing])
        ])
        let alarm = int(T.securityTarget, 3, valid: [0, 1, 2, 3])
        let panel = FakeAccessory("Alarm", room: hall, services: [.info(), FakeService("Alarm", type: T.security, isPrimary: true, characteristics: [alarm])])
        let hue = FakeCharacteristic(T.hue, value: 0.0, metadata: .init(format: "float", minimum: 0, maximum: 360))
        let saturation = FakeCharacteristic(T.saturation, value: 0.0, metadata: .init(format: "float", minimum: 0, maximum: 100))
        let lampPower = FakeCharacteristic.power(true)
        let lamp = FakeAccessory("Lamp", room: lounge, services: [
            .info(), FakeService("Lamp", type: FakeType.lightbulb, isPrimary: true, characteristics: [lampPower, hue, saturation])
        ])
        let sensor = FakeAccessory("Thermometer", room: lounge, services: [
            .info(), FakeService("Temp", type: T.temperature, characteristics: [
                FakeCharacteristic(T.currentTemperature, value: 21.5, properties: .init(readable: true, writable: false, notifying: true),
                                   metadata: .init(format: "float"))])
        ])
        let bridge = FakeAccessory("Bridge", services: [.info()])
        let home = FakeHome("Home", rooms: [hall, lounge], accessories: [lock, blind, fan, panel, lamp, sensor, bridge])
        return World(home: home, lockTarget: lockTarget, blindTarget: blindTarget, hold: hold, fanActive: fanActive, speed: speed,
                     direction: direction, swing: swing, alarm: alarm, hue: hue, saturation: saturation, lampPower: lampPower, lock: lock)
    }

    private func selector(_ name: String) -> DeviceSelector { DeviceSelector(target: .name(name, room: nil, home: nil)) }

    private func perform(_ action: BatchAction, _ name: String, _ w: World) async throws -> [String: Any] {
        try await DeviceControl.perform(action, on: selector(name), homes: [w.home])
    }

    // MARK: - Listing

    func testTypesComeFromTheCatalogue() throws {
        let listed = try DeviceListing.list([world().home])
        XCTAssertEqual(listed.map { $0["type"] as? String },
                       ["lock", "window_covering", "fan", "security_system", "light", "sensor", "unknown"])
    }

    func testATelevisionWinsOverItsOtherServices() {
        let frame = FakeAccessory("Frame", services: [
            FakeService("Art", type: FakeType.lightbulb, characteristics: [.power()]),
            FakeService("Frame", type: T.television, isPrimary: true, characteristics: [int(T.active, 1)])
        ])
        XCTAssertEqual(DeviceListing.type(of: frame), "tv")
    }

    func testSummaryListsServicesActionsAndBattery() throws {
        let w = world()
        let lock = try XCTUnwrap(try DeviceListing.list([w.home], filter: DeviceFilter(type: "locks")).first)
        XCTAssertEqual(lock["name"] as? String, "Front Door")
        let services = try XCTUnwrap(lock["services"] as? [[String: Any]])
        XCTAssertEqual(services.map { $0["type"] as? String }, ["lock", "battery"])
        XCTAssertEqual(services[0]["actions"] as? [String], ["lock", "unlock"])
        let battery = try XCTUnwrap(lock["battery"] as? [String: Any])
        XCTAssertEqual(battery["level"] as? Int, 15)
        XCTAssertEqual(battery["low"] as? Bool, true)
        XCTAssertEqual(battery["charging"] as? String, "not_charging")
    }

    func testFilters() throws {
        let home = world().home
        func names(_ filter: DeviceFilter) throws -> [String] { try DeviceListing.list([home], filter: filter).compactMap { $0["name"] as? String } }
        XCTAssertEqual(try names(DeviceFilter(room: "hall")), ["Front Door", "Alarm"])
        XCTAssertEqual(try names(DeviceFilter(reachable: false)), ["Fan"])
        XCTAssertEqual(try names(DeviceFilter(lowBattery: true)), ["Front Door"])
        XCTAssertEqual(try names(DeviceFilter(type: "battery")), ["Front Door"])
        XCTAssertEqual(try names(DeviceFilter(type: "WindowCovering")), ["Blind"])
        XCTAssertEqual(try names(DeviceFilter(room: "Lounge", type: "light")), ["Lamp"])
        // HomeKit hides the camera stream service, so a camera is known by its profile.
        XCTAssertEqual(try names(DeviceFilter(type: "camera")), [])
        let alarm = try XCTUnwrap(home.accessories.first { $0.name == "Alarm" } as? FakeAccessory)
        alarm.hasCamera = true
        XCTAssertEqual(try names(DeviceFilter(type: "camera")), ["Alarm"])
        XCTAssertEqual(try DeviceListing.list([home], filter: DeviceFilter(type: "camera")).first?["camera"] as? Bool, true)
        XCTAssertEqual(DeviceListing.type(of: alarm), "security_system")
        alarm.hasCamera = false
        XCTAssertThrowsError(try names(DeviceFilter(room: "Attic")))
        XCTAssertThrowsError(try names(DeviceFilter(type: "spaceship")))
        XCTAssertThrowsError(try DeviceFilter(arguments: ["reachable": "yes"]))
        XCTAssertEqual(try DeviceFilter(arguments: ["type": " lock ", "low_battery": true, "room": NSNull()]),
                       DeviceFilter(type: "lock", lowBattery: true))
    }

    // MARK: - State

    func testStateDecodesEnumsAndFlattensByName() async throws {
        let w = world()
        let state = try await DeviceControl.state(selector("Front Door"), homes: [w.home])
        XCTAssertEqual(state["type"] as? String, "lock")
        let flat = try XCTUnwrap(state["state"] as? [String: Any])
        XCTAssertEqual(flat["lockCurrentState"] as? String, "secured")
        XCTAssertEqual(flat["lockTargetState"] as? String, "secured")
        XCTAssertEqual(flat["batteryLevel"] as? Int, 15)
        let services = try XCTUnwrap(state["services"] as? [[String: Any]])
        XCTAssertEqual(services.first?["actions"] as? [String], ["lock", "unlock"])
        XCTAssertNil(services.first?["characteristics"])
        XCTAssertEqual((state["battery"] as? [String: Any])?["low"] as? Bool, true)
    }

    func testStateLeavesOutVendorServicesUnlessAsked() async throws {
        let vendor = FakeService("Vendor", type: "9715BF53-AB63-4449-8DC7-2785D617390A",
                                 characteristics: [FakeCharacteristic("18E85FEB-C219-43AB-8CD4-15ED1D2B5086", value: 1, metadata: .init(format: "uint8"))])
        let lamp = FakeAccessory("Lamp", services: [.lightbulb("Lamp", isPrimary: true), vendor])
        let home = FakeHome("Home", accessories: [lamp])
        let state = try await DeviceControl.state(selector("Lamp"), homes: [home])
        XCTAssertEqual((state["services"] as? [[String: Any]])?.map { $0["type"] as? String }, ["light"])
        let asked = try await DeviceControl.state(DeviceSelector(target: .name("Lamp", room: nil, home: nil), service: "Vendor"), homes: [home])
        XCTAssertEqual((asked["services"] as? [[String: Any]])?.count, 1)
    }

    func testStateOfUnknownDeviceThrows() async {
        do {
            _ = try await DeviceControl.state(selector("Nope"), homes: [world().home])
            XCTFail("expected an error")
        } catch { XCTAssertTrue(error is AddressingError) }
    }

    // MARK: - Control

    func testLockAndUnlock() async throws {
        let w = world()
        let unlocked = try await perform(BatchAction(name: "unlock"), "Front Door", w)
        XCTAssertEqual(w.lockTarget.writes.last as? Int, 0)
        XCTAssertEqual(unlocked["success"] as? Bool, true)
        let write = try XCTUnwrap((unlocked["writes"] as? [[String: Any]])?.first)
        XCTAssertEqual(write["characteristic"] as? String, "LockTargetState")
        XCTAssertEqual(write["previous"] as? Int, 1)
        XCTAssertEqual(write["confirmed"] as? Bool, true)
        _ = try await perform(BatchAction(name: "lock"), "Front Door", w)
        XCTAssertEqual(w.lockTarget.writes.last as? Int, 1)
    }

    func testBlindsOpenClosePositionAndStop() async throws {
        let w = world()
        _ = try await perform(BatchAction(name: "open"), "Blind", w)
        XCTAssertEqual(w.blindTarget.writes.last as? Int, 100)
        _ = try await perform(BatchAction(name: "close"), "Blind", w)
        XCTAssertEqual(w.blindTarget.writes.last as? Int, 0)
        _ = try await perform(BatchAction(name: "position", value: 40), "Blind", w)
        XCTAssertEqual(w.blindTarget.writes.last as? Int, 40)
        _ = try await perform(BatchAction(name: "stop"), "Blind", w)
        XCTAssertEqual(w.hold.writes.last as? Bool, true)
    }

    func testGarageDoorUsesDoorStateNotPosition() async throws {
        let target = int(T.doorTarget, 1, valid: [0, 1])
        let garage = FakeAccessory("Garage", services: [FakeService("Garage", type: T.garage, isPrimary: true, characteristics: [target])])
        let home = FakeHome("Home", accessories: [garage])
        _ = try await DeviceControl.perform(BatchAction(name: "open"), on: selector("Garage"), homes: [home])
        XCTAssertEqual(target.writes.last as? Int, 0)
        _ = try await DeviceControl.perform(BatchAction(name: "close"), on: selector("Garage"), homes: [home])
        XCTAssertEqual(target.writes.last as? Int, 1)
    }

    func testAlarmActions() async throws {
        let w = world()
        for (action, value) in [("arm_home", 0), ("arm_away", 1), ("arm_night", 2), ("disarm", 3)] {
            _ = try await perform(BatchAction(name: action), "Alarm", w)
            XCTAssertEqual(w.alarm.writes.last as? Int, value)
        }
    }

    func testColorWritesHueAndSaturation() async throws {
        let w = world()
        let done = try await perform(BatchAction(name: "color", value: ["hue": 120, "saturation": 80]), "Lamp", w)
        XCTAssertEqual((w.hue.writes.last as? NSNumber)?.doubleValue, 120)
        XCTAssertEqual((w.saturation.writes.last as? NSNumber)?.doubleValue, 80)
        XCTAssertEqual((done["writes"] as? [[String: Any]])?.count, 2)
        do {
            _ = try await perform(BatchAction(name: "color", value: ["hue": 120]), "Lamp", w)
            XCTFail("expected an error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("saturation")) }
    }

    func testToggleInvertsPowerAndAliasesWork() async throws {
        let w = world()
        _ = try await perform(BatchAction(name: "toggle"), "Lamp", w)
        XCTAssertEqual(w.lampPower.writes.last as? Bool, false)
        _ = try await perform(BatchAction(name: "toggle"), "Lamp", w)
        XCTAssertEqual(w.lampPower.writes.last as? Bool, true)
        _ = try await perform(BatchAction(name: "turn_off"), "Lamp", w)
        XCTAssertEqual(w.lampPower.writes.last as? Bool, false)
    }

    func testFanActionsAndActiveForPower() async throws {
        let w = world()
        (w.home.accessories[2] as? FakeAccessory)?.isReachable = true
        _ = try await perform(BatchAction(name: "on"), "Fan", w)
        XCTAssertEqual(w.fanActive.writes.last as? Int, 1)
        _ = try await perform(BatchAction(name: "toggle"), "Fan", w)
        XCTAssertEqual(w.fanActive.writes.last as? Int, 0)
        _ = try await perform(BatchAction(name: "speed", value: 60), "Fan", w)
        XCTAssertEqual(w.speed.writes.last as? Int, 60)
        _ = try await perform(BatchAction(name: "direction", value: "counter_clockwise"), "Fan", w)
        XCTAssertEqual(w.direction.writes.last as? Int, 1)
        _ = try await perform(BatchAction(name: "oscillate"), "Fan", w)
        XCTAssertEqual(w.swing.writes.last as? Int, 1)
        _ = try await perform(BatchAction(name: "oscillate", value: false), "Fan", w)
        XCTAssertEqual(w.swing.writes.last as? Int, 0)
    }

    func testFailuresSayWhetherTheDeviceWasAsked() async {
        let w = world()
        let cases: [(BatchAction, String, String)] = [
            (BatchAction(name: "on"), "Fan", "Device not reachable"),
            (BatchAction(name: "unlock"), "Lamp", "'Lamp' does not support action 'unlock'"),
            (BatchAction(name: "position", value: 400), "Blind", "outside the valid range")
        ]
        for (action, name, expected) in cases {
            do {
                _ = try await perform(action, name, w)
                XCTFail("expected an error for \(action.name)")
            } catch let error as DeviceError {
                XCTAssertTrue(error.message.contains(expected), error.message)
                XCTAssertFalse(error.attempted)
            } catch { XCTFail("\(error)") }
        }
        w.lockTarget.error = BatchBoom()
        do {
            _ = try await perform(BatchAction(name: "unlock"), "Front Door", w)
            XCTFail("expected an error")
        } catch let error as DeviceError {
            XCTAssertTrue(error.attempted)
        } catch { XCTFail("\(error)") }
    }

    func testUnknownActionIsRefusedWithTheList() async {
        do {
            _ = try await perform(BatchAction(name: "explode"), "Lamp", world())
            XCTFail("expected an error")
        } catch let error as BatchError {
            XCTAssertTrue((error.fields["actions"] as? [String] ?? []).contains("unlock"))
        } catch { XCTFail("\(error)") }
    }

    func testBatchCanLockEveryLockInARoom() async throws {
        let w = world()
        w.lockTarget.value = 0
        let result = try await BatchExecutor.control(.filter(BatchFilter(room: "Hall", type: "lock")), action: BatchAction(name: "lock"), homes: [w.home])
        XCTAssertEqual(w.lockTarget.writes.last as? Int, 1)
        XCTAssertEqual((result["summary"] as? [String: Any])?["succeeded"] as? Int, 1)
        XCTAssertTrue(w.alarm.writes.isEmpty)
    }
}
