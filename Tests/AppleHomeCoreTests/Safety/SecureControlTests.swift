import XCTest
@testable import AppleHomeCore

@MainActor
final class SecureControlTests: XCTestCase {
    private enum T {
        static let lock = "00000045-0000-1000-8000-0026BB765291"
        static let garage = "00000041-0000-1000-8000-0026BB765291"
        static let door = "00000081-0000-1000-8000-0026BB765291"
        static let security = "0000007E-0000-1000-8000-0026BB765291"
        static let lockTarget = "0000001E-0000-1000-8000-0026BB765291"
        static let doorTarget = "00000032-0000-1000-8000-0026BB765291"
        static let securityTarget = "00000067-0000-1000-8000-0026BB765291"
        static let targetPosition = "0000007C-0000-1000-8000-0026BB765291"
    }

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    private func device(_ serviceType: String, _ characteristicType: String, value: Int = 1,
                        extra: [FakeService] = []) -> (ResolvedDevice, FakeCharacteristic) {
        let target = FakeCharacteristic(characteristicType, value: value, metadata: .init(format: "uint8"))
        let accessory = FakeAccessory("Thing", services: extra + [FakeService("S", type: serviceType, characteristics: [target])])
        let home = FakeHome("Home", rooms: [], accessories: [accessory])
        return (ResolvedDevice(home: home, accessory: accessory, service: nil), target)
    }

    func testLockAndUnlockWriteLockTargetState() async throws {
        let (lock, target) = device(T.lock, T.lockTarget)
        let unlocked = try await SecureControl.perform("unlock", on: lock)
        XCTAssertEqual(target.writes.last as? Int, 0)
        XCTAssertEqual(unlocked["previous"] as? Int, 1)
        XCTAssertEqual(unlocked["confirmed"] as? Bool, true)
        XCTAssertEqual(unlocked["action"] as? String, "unlock")
        _ = try await SecureControl.perform(" Lock ", on: lock)
        XCTAssertEqual(target.writes.last as? Int, 1)
        XCTAssertEqual(SecureControl.available(on: lock), ["lock", "unlock"])
    }

    func testOpenAndCloseOnAGarageDoor() async throws {
        let (garage, target) = device(T.garage, T.doorTarget)
        _ = try await SecureControl.perform("open", on: garage)
        XCTAssertEqual(target.writes.last as? Int, 0)
        _ = try await SecureControl.perform("close", on: garage)
        XCTAssertEqual(target.writes.last as? Int, 1)
    }

    func testOpenAndCloseOnADoorUsePosition() async throws {
        let (door, target) = device(T.door, T.targetPosition, value: 0)
        _ = try await SecureControl.perform("open", on: door)
        XCTAssertEqual(target.writes.last as? Int, 100)
        _ = try await SecureControl.perform("close", on: door)
        XCTAssertEqual(target.writes.last as? Int, 0)
    }

    func testSecuritySystemStates() async throws {
        let (alarm, target) = device(T.security, T.securityTarget, value: 3)
        for (action, value) in [("arm_home", 0), ("arm_away", 1), ("arm_night", 2), ("disarm", 3)] {
            _ = try await SecureControl.perform(action, on: alarm)
            XCTAssertEqual(target.writes.last as? Int, value, action)
        }
    }

    func testActionTheDeviceLacksIsRefusedWithWhatItSupports() async {
        let (lock, target) = device(T.lock, T.lockTarget)
        do {
            _ = try await SecureControl.perform("open", on: lock)
            XCTFail("expected a throw")
        } catch let error as SecureControlError {
            XCTAssertEqual(error.fields["availableActions"] as? [String], ["lock", "unlock"])
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(target.writes.isEmpty)
    }

    func testOrdinaryDevicesAndUnknownActionsAreRefused() async {
        let light = FakeAccessory("Lamp", services: [.lightbulb()])
        let lamp = ResolvedDevice(home: FakeHome("Home", rooms: [], accessories: [light]), accessory: light, service: nil)
        for action in ["unlock", "on", "disarm"] {
            do {
                _ = try await SecureControl.perform(action, on: lamp)
                XCTFail("expected a throw for \(action)")
            } catch { XCTAssertTrue(error is SecureControlError) }
        }
        XCTAssertTrue(SecureControl.available(on: lamp).isEmpty)
    }

    func testOnlyTheLockOnAMixedAccessoryIsWritten() async throws {
        let light = FakeService.lightbulb("Porch Light")
        let (lock, target) = device(T.lock, T.lockTarget, extra: [light])
        _ = try await SecureControl.perform("unlock", on: lock)
        XCTAssertEqual(target.writes.count, 1)
        XCTAssertTrue(light.characteristics.allSatisfy { ($0 as? FakeCharacteristic)?.writes.isEmpty ?? true })
    }

    func testGenericWriteStillRefusesAndNamesTheTool() async {
        let (lock, target) = device(T.lock, T.lockTarget)
        do {
            _ = try await CharacteristicAccess.write("LockTargetState", value: 0, on: lock)
            XCTFail("expected a throw")
        } catch let error as CharacteristicError {
            XCTAssertEqual(error.fields["useTool"] as? String, "control_secure_device")
            XCTAssertTrue(error.message.contains("control_secure_device"))
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(target.writes.isEmpty)
    }

    func testAnnotationsFollowTheRiskTier() {
        XCTAssertEqual(RiskTier.read.annotations["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(RiskTier.control.annotations["readOnlyHint"] as? Bool, false)
        XCTAssertEqual(RiskTier.control.annotations["destructiveHint"] as? Bool, false)
        XCTAssertEqual(RiskTier.secure.annotations["destructiveHint"] as? Bool, true)
    }
}
