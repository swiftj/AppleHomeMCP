import XCTest
@testable import AppleHomeCore

/// A small home shared by the scene tests: a lamp and a fan in the living room,
/// a lock and a temperature sensor in the hall.
@MainActor
final class SceneFixture {
    let living = FakeRoom("Living Room")
    let hall = FakeRoom("Hall")

    let lampPower = FakeCharacteristic.power(false)
    let lampLevel = FakeCharacteristic(FakeType.brightness, value: 100,
                                       metadata: .init(format: "int", units: "percentage", minimum: 0, maximum: 100, step: 1))
    let fanPower = FakeCharacteristic.power(false)
    let lockTarget = FakeCharacteristic(SceneFakeType.lockTarget, value: 0,
                                        metadata: .init(format: "uint8", validValues: [0, 1]))
    let temperature = FakeCharacteristic(SceneFakeType.currentTemperature, value: 21.5,
                                         properties: .init(readable: true, writable: false, notifying: true),
                                         metadata: .init(format: "float"))

    let light: FakeService
    let fanService: FakeService
    let lockService: FakeService
    let lamp: FakeAccessory
    let fan: FakeAccessory
    let lock: FakeAccessory
    let sensor: FakeAccessory
    let home: FakeSceneHome

    init() {
        light = FakeService("Light", type: FakeType.lightbulb, isPrimary: true, characteristics: [lampPower, lampLevel])
        fanService = FakeService("Fan", type: FakeType.fan, isPrimary: true, characteristics: [fanPower])
        lockService = FakeService("Lock", type: SceneFakeType.lock, isPrimary: true, characteristics: [lockTarget])
        lamp = FakeAccessory("Lamp", room: living, services: [.info(), light])
        fan = FakeAccessory("Fan", room: living, services: [fanService])
        lock = FakeAccessory("Front Door", room: hall, services: [lockService])
        sensor = FakeAccessory("Sensor", room: hall, services: [
            FakeService("Temperature", type: "0000008A-0000-1000-8000-0026BB765291", characteristics: [temperature])
        ])
        home = FakeSceneHome("Home", rooms: [living, hall], accessories: [lamp, fan, lock, sensor])
    }

    var lampOn: FakeSceneAction { .write(lampPower, to: true, service: light, accessory: lamp) }
    var lampDim: FakeSceneAction { .write(lampLevel, to: 40, service: light, accessory: lamp) }
    var fanOn: FakeSceneAction { .write(fanPower, to: true, service: fanService, accessory: fan) }
    var lockIt: FakeSceneAction { .write(lockTarget, to: 1, service: lockService, accessory: lock) }

    @discardableResult
    func scene(_ name: String, kind: SceneKind = .user, _ actions: [FakeSceneAction]) -> ResolvedScene {
        let scene = FakeScene(name, kind: kind, actions: actions)
        home.scenes.append(scene)
        return ResolvedScene(home: home, scene: scene)
    }
}

@MainActor
func sceneError(_ body: () async throws -> Any) async -> SceneError? {
    do { _ = try await body(); return nil } catch { return error as? SceneError }
}

@MainActor
final class SceneAccessTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SceneAccess.readBackDelay = 0
    }

    private func actions(_ result: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> [[String: Any]] {
        try XCTUnwrap(result["actions"] as? [[String: Any]], file: file, line: line)
    }

    private func action(_ characteristic: String, on accessory: String, in result: [String: Any],
                        file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        try XCTUnwrap(actions(result).first {
            $0["characteristic"] as? String == characteristic && $0["accessory"] as? String == accessory
        }, file: file, line: line)
    }

    // MARK: List

    func testListGivesEachHomeItsScenesWithKindCountAndLastRun() throws {
        let f = SceneFixture()
        f.scene("Movie", [f.lampOn, f.lampDim])
        f.scene("Good Night", kind: .sleep, [f.lockIt])
        f.scene("Automation 1", kind: .triggerOwned, [f.fanOn])
        (f.home.scenes[0] as! FakeScene).lastExecuted = Date(timeIntervalSince1970: 1_700_000_000)
        let other = FakeSceneHome("Cabin", isPrimary: false)

        let listed = SceneAccess.list([f.home, other])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(listed))
        XCTAssertEqual(listed.map { $0["home"] as? String }, ["Home", "Cabin"])
        XCTAssertEqual((listed[1]["scenes"] as? [[String: Any]])?.count, 0)

        let scenes = try XCTUnwrap(listed[0]["scenes"] as? [[String: Any]])
        XCTAssertEqual(scenes.map { $0["name"] as? String }, ["Good Night", "Movie"], "automation-owned sets are not scenes")
        XCTAssertEqual(scenes[0]["builtIn"] as? Bool, true)
        XCTAssertEqual(scenes[0]["type"] as? String, "sleep")
        XCTAssertEqual(scenes[0]["riskTier"] as? String, "secure")
        XCTAssertTrue(scenes[0]["lastRun"] is NSNull)
        XCTAssertEqual(scenes[1]["builtIn"] as? Bool, false)
        XCTAssertEqual(scenes[1]["type"] as? String, "user")
        XCTAssertEqual(scenes[1]["actionCount"] as? Int, 2)
        XCTAssertEqual(scenes[1]["lastRun"] as? String, "2023-11-14T22:13:20Z")
        XCTAssertEqual(scenes[1]["riskTier"] as? String, "control")
        XCTAssertEqual(scenes[1]["id"] as? String, f.home.scenes[0].id)
    }

    // MARK: Find

    func testFindByIdAndByNameIgnoringCase() throws {
        let f = SceneFixture()
        let movie = f.scene("Movie", [f.lampOn])
        XCTAssertEqual(try SceneAccess.find(SceneSelector(arguments: ["id": movie.scene.id.lowercased()]), in: [f.home]).scene.id, movie.scene.id)
        XCTAssertEqual(try SceneAccess.find(SceneSelector(arguments: ["name": " movie "]), in: [f.home]).scene.id, movie.scene.id)
    }

    func testFindReportsMissingAmbiguousAndUnknownHome() async throws {
        let f = SceneFixture()
        f.scene("Movie", [f.lampOn])
        let cabin = FakeSceneHome("Cabin", isPrimary: false, scenes: [FakeScene("Movie")])
        let homes: [SceneHomeModel] = [f.home, cabin]

        guard case .ambiguousScene(_, let candidates)? = await sceneError({ try SceneAccess.find(.init(target: .name("Movie", home: nil)), in: homes) }) else {
            return XCTFail("expected ambiguousScene")
        }
        XCTAssertEqual(candidates.compactMap { $0["home"] as? String }, ["Home", "Cabin"])
        XCTAssertEqual(try SceneAccess.find(.init(target: .name("Movie", home: "cabin")), in: homes).home.name, "Cabin")

        guard case .sceneNotFound(_, let available)? = await sceneError({ try SceneAccess.find(.init(target: .name("Dinner", home: nil)), in: homes) }) else {
            return XCTFail("expected sceneNotFound")
        }
        XCTAssertEqual(available, ["Movie", "Movie"])

        guard case .homeNotFound? = await sceneError({ try SceneAccess.find(.init(target: .name("Movie", home: "Boat")), in: homes) }) else {
            return XCTFail("expected homeNotFound")
        }
        guard case .missingScene? = await sceneError({ try SceneSelector(arguments: ["name": "  "]) }) else {
            return XCTFail("expected missingScene")
        }
    }

    // MARK: Describe

    func testDescribeGivesTargetCurrentAndFlagsPerAction() async throws {
        let f = SceneFixture()
        f.lampPower.value = true            // already at target
        f.lampLevel.value = 100             // differs from the target of 40
        let scene = f.scene("Movie", [f.lampOn, f.lampDim])

        let described = await SceneAccess.describe(scene)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(described))
        XCTAssertEqual(described["name"] as? String, "Movie")
        XCTAssertEqual(described["home"] as? String, "Home")
        XCTAssertEqual(described["riskTier"] as? String, "control")

        let power = try action("PowerState", on: "Lamp", in: described)
        XCTAssertEqual(power["room"] as? String, "Living Room")
        XCTAssertEqual(power["service"] as? String, "Light")
        XCTAssertEqual(power["serviceType"] as? String, "Lightbulb")
        XCTAssertEqual(power["target"] as? Bool, true)
        XCTAssertEqual(power["current"] as? Bool, true)
        XCTAssertEqual(power["reachable"] as? Bool, true)
        XCTAssertEqual(power["unreachable"] as? Bool, false)
        XCTAssertEqual(power["atTarget"] as? Bool, true)
        XCTAssertEqual(power["mismatch"] as? Bool, false)
        XCTAssertEqual(power["cached"] as? Bool, false)

        let level = try action("Brightness", on: "Lamp", in: described)
        XCTAssertEqual(level["target"] as? Int, 40)
        XCTAssertEqual(level["current"] as? Int, 100)
        XCTAssertEqual(level["atTarget"] as? Bool, false)
        XCTAssertEqual(level["mismatch"] as? Bool, true)

        let summary = try XCTUnwrap(described["summary"] as? [String: Int])
        XCTAssertEqual(summary, ["actions": 2, "writes": 2, "opaque": 0, "unreachable": 0, "atTarget": 1, "mismatch": 1])
    }

    func testDescribeReadsFreshValuesFromReachableAccessories() async throws {
        let f = SceneFixture()
        f.lampLevel.value = 100
        f.lampLevel.freshValue = 40
        let level = try action("Brightness", on: "Lamp", in: await SceneAccess.describe(f.scene("Movie", [f.lampDim])))
        XCTAssertEqual(level["current"] as? Int, 40)
        XCTAssertEqual(level["atTarget"] as? Bool, true)
    }

    func testDescribeFlagsAnUnreachableAccessoryAndUsesItsCachedValue() async throws {
        let f = SceneFixture()
        f.fan.isReachable = false
        f.fanPower.freshValue = true        // would be returned by a read; it must not be attempted
        let described = await SceneAccess.describe(f.scene("Movie", [f.lampOn, f.fanOn]))

        let fan = try action("PowerState", on: "Fan", in: described)
        XCTAssertEqual(fan["unreachable"] as? Bool, true)
        XCTAssertEqual(fan["reachable"] as? Bool, false)
        XCTAssertEqual(fan["cached"] as? Bool, true)
        XCTAssertEqual(fan["current"] as? Bool, false)
        XCTAssertEqual(fan["readError"] as? String, "Device not reachable")
        XCTAssertEqual(try action("PowerState", on: "Lamp", in: described)["unreachable"] as? Bool, false)
        XCTAssertEqual((described["summary"] as? [String: Int])?["unreachable"], 1)
    }

    func testDescribeFallsBackToTheCachedValueWhenAReadFails() async throws {
        let f = SceneFixture()
        f.lampPower.error = FakeSceneHome.Refused()
        let power = try action("PowerState", on: "Lamp", in: await SceneAccess.describe(f.scene("Movie", [f.lampOn])))
        XCTAssertEqual(power["cached"] as? Bool, true)
        XCTAssertEqual(power["current"] as? Bool, false)
        XCTAssertEqual(power["readError"] as? String, "HomeKit said no")
        XCTAssertEqual(power["unreachable"] as? Bool, false)
    }

    func testDescribeLabelsEnumsAndListsOpaqueActionsAsOpaque() async throws {
        let f = SceneFixture()
        let media = FakeSceneAction.opaque("HMMediaPlaybackAction")
        let described = await SceneAccess.describe(f.scene("Good Night", kind: .sleep, [f.lockIt, media]))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(described))
        XCTAssertEqual(described["riskTier"] as? String, "secure")
        XCTAssertEqual(described["builtIn"] as? Bool, true)

        let lock = try action("LockTargetState", on: "Front Door", in: described)
        XCTAssertEqual(lock["target"] as? Int, 1)
        XCTAssertEqual(lock["targetLabel"] as? String, "secured")
        XCTAssertEqual(lock["current"] as? Int, 0)
        XCTAssertEqual(lock["currentLabel"] as? String, "unsecured")
        XCTAssertEqual(lock["writeTier"] as? String, "secure")

        let opaque = try XCTUnwrap(actions(described).last)
        XCTAssertEqual(opaque["type"] as? String, "opaque")
        XCTAssertEqual(opaque["id"] as? String, media.id)
        XCTAssertEqual(opaque["description"] as? String, "HMMediaPlaybackAction")
        XCTAssertEqual((described["summary"] as? [String: Int])?["opaque"], 1)
        XCTAssertEqual(described["actionCount"] as? Int, 2)
    }

    // MARK: Risk tier

    func testRiskTierIsSecureWhenAnyActionIsASecureWrite() {
        let f = SceneFixture()
        XCTAssertEqual(SceneAccess.riskTier(of: f.scene("Movie", [f.lampOn, .opaque()]).scene), .control)
        XCTAssertEqual(SceneAccess.riskTier(of: f.scene("Empty", []).scene), .control)
        XCTAssertEqual(SceneAccess.riskTier(of: f.scene("Leave", [f.lampOn, f.lockIt]).scene), .secure)
    }

    func testRiskTierFollowsTheServiceAndSurvivesAMissingOne() {
        let f = SceneFixture()
        // TargetPosition is Control on a blind and Secure on a door.
        let position = FakeCharacteristic(SceneFakeType.targetPosition, value: 0, metadata: .init(format: "uint8"))
        let doorService = FakeService("Door", type: SceneFakeType.door, characteristics: [position])
        let door = FakeAccessory("Patio Door", services: [doorService])
        XCTAssertEqual(SceneAccess.riskTier(of: f.scene("Air", [.write(position, to: 100, service: doorService, accessory: door)]).scene), .secure)

        // A lock write whose service HomeKit no longer reports is still Secure.
        let orphan = FakeSceneAction.write(f.lockTarget, to: 0, service: nil, accessory: nil)
        XCTAssertEqual(SceneAccess.riskTier(of: f.scene("Orphan", [orphan]).scene), .secure)
    }

    // MARK: Run

    func testRunRefusesASceneWithALockAndExecutesNothing() async throws {
        let f = SceneFixture()
        let scene = f.scene("Leave", [f.lampOn, f.lockIt, .opaque()])

        guard case .secureScene(let name, let secure)? = await sceneError({ try await SceneAccess.run(scene) }) else {
            return XCTFail("expected secureScene")
        }
        XCTAssertEqual(name, "Leave")
        XCTAssertEqual(secure.count, 1)
        XCTAssertEqual(secure[0]["characteristic"] as? String, "LockTargetState")
        XCTAssertEqual(secure[0]["accessory"] as? String, "Front Door")
        XCTAssertEqual(secure[0]["targetLabel"] as? String, "secured")

        XCTAssertTrue(f.home.log.isEmpty, "nothing may be executed")
        XCTAssertEqual(f.lampPower.value as? Bool, false)
        XCTAssertEqual(f.lockTarget.value as? Int, 0)
        XCTAssertTrue(f.lockTarget.writes.isEmpty)

        let error = SceneError.secureScene(name: name, actions: secure)
        XCTAssertEqual(error.fields["riskTier"] as? String, "secure")
        XCTAssertEqual((error.fields["secureActions"] as? [[String: Any]])?.count, 1)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(error.fields))
        XCTAssertTrue(error.message.contains("Secure"))
    }

    func testRunRefusesAnUnlockAndAGarageDoorToo() async {
        let f = SceneFixture()
        let unlock = FakeSceneAction.write(f.lockTarget, to: 0, service: f.lockService, accessory: f.lock)
        guard case .secureScene? = await sceneError({ try await SceneAccess.run(f.scene("Arrive", [unlock])) }) else {
            return XCTFail("expected secureScene")
        }
        let target = FakeCharacteristic(SceneFakeType.doorTarget, value: 1, metadata: .init(format: "uint8"))
        let service = FakeService("Garage", type: SceneFakeType.garage, characteristics: [target])
        let garage = FakeAccessory("Garage", services: [service])
        guard case .secureScene? = await sceneError({ try await SceneAccess.run(f.scene("Car", [.write(target, to: 0, service: service, accessory: garage)])) }) else {
            return XCTFail("expected secureScene")
        }
        XCTAssertTrue(f.home.executions.isEmpty)
    }

    func testRunReportsEveryActionThatTookEffect() async throws {
        let f = SceneFixture()
        f.fanPower.value = true     // already on before the run
        let result = try await SceneAccess.run(f.scene("Movie", [f.lampOn, f.lampDim, f.fanOn]))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        XCTAssertEqual(f.home.executions, ["execute Movie"])
        XCTAssertEqual(result["executed"] as? Bool, true)
        XCTAssertTrue(result["executionError"] is NSNull)
        XCTAssertEqual(result["allTookEffect"] as? Bool, true)

        let level = try action("Brightness", on: "Lamp", in: result)
        XCTAssertEqual(level["requested"] as? Int, 40)
        XCTAssertEqual(level["previous"] as? Int, 100)
        XCTAssertEqual(level["readBack"] as? Int, 40)
        XCTAssertEqual(level["tookEffect"] as? Bool, true)
        XCTAssertEqual(level["alreadyAtTarget"] as? Bool, false)
        XCTAssertEqual(try action("PowerState", on: "Fan", in: result)["alreadyAtTarget"] as? Bool, true)

        XCTAssertEqual(result["summary"] as? [String: Int],
                       ["actions": 3, "writes": 3, "tookEffect": 3, "notApplied": 0, "unverified": 0, "unreachable": 0, "opaque": 0])
    }

    func testRunReportsPartialEffect() async throws {
        let f = SceneFixture()
        f.home.ignoredCharacteristics = [f.lampLevel.id]
        let result = try await SceneAccess.run(f.scene("Movie", [f.lampOn, f.lampDim, f.fanOn]))

        XCTAssertEqual(result["executed"] as? Bool, true)
        XCTAssertEqual(result["allTookEffect"] as? Bool, false)
        let level = try action("Brightness", on: "Lamp", in: result)
        XCTAssertEqual(level["requested"] as? Int, 40)
        XCTAssertEqual(level["readBack"] as? Int, 100)
        XCTAssertEqual(level["tookEffect"] as? Bool, false)
        XCTAssertEqual(level["verified"] as? Bool, true)
        XCTAssertEqual(try action("PowerState", on: "Lamp", in: result)["tookEffect"] as? Bool, true)
        XCTAssertEqual(try action("PowerState", on: "Fan", in: result)["tookEffect"] as? Bool, true)

        let summary = try XCTUnwrap(result["summary"] as? [String: Int])
        XCTAssertEqual(summary["tookEffect"], 2)
        XCTAssertEqual(summary["notApplied"], 1)
    }

    func testRunFlagsAnUnreachableAccessoryAsUnverified() async throws {
        let f = SceneFixture()
        f.fan.isReachable = false
        let result = try await SceneAccess.run(f.scene("Movie", [f.lampOn, f.fanOn]))

        let fan = try action("PowerState", on: "Fan", in: result)
        XCTAssertEqual(fan["unreachable"] as? Bool, true)
        XCTAssertEqual(fan["verified"] as? Bool, false)
        XCTAssertTrue(fan["tookEffect"] is NSNull)
        XCTAssertTrue(fan["readBack"] is NSNull)
        XCTAssertEqual(fan["readError"] as? String, "Device not reachable")
        XCTAssertEqual(result["allTookEffect"] as? Bool, false)

        let summary = try XCTUnwrap(result["summary"] as? [String: Int])
        XCTAssertEqual(summary["tookEffect"], 1)
        XCTAssertEqual(summary["unverified"], 1)
        XCTAssertEqual(summary["unreachable"], 1)
        XCTAssertEqual(summary["notApplied"], 0)
    }

    func testRunReportsAnExecutionErrorAlongsideTheReadBack() async throws {
        let f = SceneFixture()
        f.home.failing = ["execute"]
        f.home.ignoredCharacteristics = [f.fanPower.id]
        let result = try await SceneAccess.run(f.scene("Movie", [f.lampOn, f.fanOn]))

        XCTAssertEqual(result["executed"] as? Bool, false)
        XCTAssertEqual(result["executionError"] as? String, "HomeKit said no")
        XCTAssertEqual(result["allTookEffect"] as? Bool, false)
        XCTAssertEqual(try actions(result).count, 2)
        XCTAssertEqual(try action("PowerState", on: "Lamp", in: result)["tookEffect"] as? Bool, true)
        XCTAssertEqual(try action("PowerState", on: "Fan", in: result)["tookEffect"] as? Bool, false)
    }

    func testRunListsOpaqueActionsWithoutJudgingThem() async throws {
        let f = SceneFixture()
        let result = try await SceneAccess.run(f.scene("Movie", [f.lampOn, .opaque()]))
        let opaque = try XCTUnwrap(actions(result).last)
        XCTAssertEqual(opaque["type"] as? String, "opaque")
        XCTAssertTrue(opaque["tookEffect"] is NSNull)
        XCTAssertEqual(result["allTookEffect"] as? Bool, true)
        XCTAssertEqual((result["summary"] as? [String: Int])?["opaque"], 1)
        XCTAssertEqual((result["summary"] as? [String: Int])?["writes"], 1)
    }

    func testRunWaitsTheConfiguredDelayBeforeReadingBack() async throws {
        let f = SceneFixture()
        SceneAccess.readBackDelay = 0.2
        let start = Date()
        _ = try await SceneAccess.run(f.scene("Movie", [f.lampOn]))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.19)
    }
}
