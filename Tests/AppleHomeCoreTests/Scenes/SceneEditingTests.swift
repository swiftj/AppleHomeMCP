import XCTest
@testable import AppleHomeCore

@MainActor
final class SceneEditingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SceneAccess.readBackDelay = 0
    }

    private func targets(of scene: SceneModel) -> [String: String] {
        var result: [String: String] = [:]
        for action in scene.actions {
            guard let write = action.write else { continue }
            let key = "\(write.accessory?.name ?? "?").\(HAPCatalogue.characteristicName(for: write.characteristic.typeUUID))"
            result[key] = write.targetValue.map { "\($0)" } ?? "nil"
        }
        return result
    }

    // MARK: Create

    func testCreateBuildsASceneFromDeviceCharacteristicValueTriples() async throws {
        let f = SceneFixture()
        let plan = try SceneAccess.planCreate(name: "  Movie ", actions: [
            ["name": "Lamp", "characteristic": "On", "value": "on"],
            ["id": f.lamp.id, "characteristic": "Brightness", "value": 40],
            ["name": "fan", "room": "Living Room", "characteristic": "PowerState", "value": false]
        ], in: [f.home])
        XCTAssertTrue(f.home.log.isEmpty, "planning changes nothing")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(plan.preview))
        XCTAssertEqual(plan.name, "Movie")
        XCTAssertEqual(plan.writes.map(\.change), ["add", "add", "add"])

        let result = try await SceneAccess.create(plan)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        XCTAssertEqual(f.home.log, ["create Movie", "add PowerState=true to Movie", "add Brightness=40 to Movie", "add PowerState=false to Movie"])
        XCTAssertEqual(result["success"] as? Bool, true)
        XCTAssertEqual(result["name"] as? String, "Movie")
        XCTAssertEqual(result["actionCount"] as? Int, 3)
        XCTAssertEqual(result["riskTier"] as? String, "control")
        XCTAssertEqual(result["id"] as? String, f.home.scenes[0].id)
        XCTAssertEqual(targets(of: f.home.scenes[0]), ["Lamp.PowerState": "true", "Lamp.Brightness": "40", "Fan.PowerState": "false"])
        XCTAssertEqual(f.lampPower.value as? Bool, false, "creating a scene writes to no device")
    }

    func testCreateRefusesBadActionsBeforeAnythingIsCreated() async {
        let f = SceneFixture()
        let good: [String: Any] = ["name": "Lamp", "characteristic": "On", "value": true]

        func refused(_ bad: [String: Any], file: StaticString = #filePath, line: UInt = #line) async -> (String, [String: Any])? {
            guard case .invalidAction(let list, let index, _, _)? = await sceneError({
                try SceneAccess.planCreate(name: "Movie", actions: [good, bad], in: [f.home])
            }) else {
                XCTFail("expected invalidAction", file: file, line: line)
                return nil
            }
            XCTAssertEqual(list, "actions", file: file, line: line)
            XCTAssertEqual(index, 1, file: file, line: line)
            let error = await sceneError({ try SceneAccess.planCreate(name: "Movie", actions: [good, bad], in: [f.home]) })!
            return (error.message, error.fields)
        }

        // Out of range, with the same hint a direct write gives.
        let range = await refused(["name": "Lamp", "characteristic": "Brightness", "value": 140])
        XCTAssertEqual(range?.0, "actions[1]: Invalid value for Brightness: 140 is outside the valid range 0 to 100")
        XCTAssertEqual(range?.1["nearest"] as? Int, 100)
        XCTAssertEqual(range?.1["action"] as? Int, 1)

        let type = await refused(["name": "Lamp", "characteristic": "On", "value": "sideways"])
        XCTAssertEqual(type?.0, "actions[1]: Invalid value for PowerState: expected true or false")

        let missingValue = await refused(["name": "Lamp", "characteristic": "On"])
        XCTAssertEqual(missingValue?.0, "actions[1]: Invalid value for PowerState: a value is required")

        let readOnly = await refused(["name": "Sensor", "characteristic": "CurrentTemperature", "value": 20])
        XCTAssertEqual(readOnly?.0, "actions[1]: CurrentTemperature is not writable")

        let unknownDevice = await refused(["name": "Toaster", "characteristic": "On", "value": true])
        XCTAssertEqual(unknownDevice?.0, "actions[1]: Device not found: Toaster")

        let unknownCharacteristic = await refused(["name": "Fan", "characteristic": "Brightness", "value": 1])
        XCTAssertEqual(unknownCharacteristic?.0, "actions[1]: Characteristic not found: Brightness")
        XCTAssertEqual(unknownCharacteristic?.1["available"] as? [String], ["PowerState"])

        let noCharacteristic = await refused(["name": "Fan", "value": 1])
        XCTAssertEqual(noCharacteristic?.0, "actions[1]: Missing 'characteristic'")

        let noDevice = await refused(["characteristic": "On", "value": true])
        XCTAssertEqual(noDevice?.0, "actions[1]: Missing device: give 'id' or 'name'")

        XCTAssertTrue(f.home.log.isEmpty)
        XCTAssertTrue(f.home.scenes.isEmpty)
    }

    func testCreateRefusesASecureActionAndSaysWhy() async {
        let f = SceneFixture()
        let error = await sceneError({
            try SceneAccess.planCreate(name: "Leave", actions: [
                ["name": "Lamp", "characteristic": "On", "value": false],
                ["name": "Front Door", "characteristic": "LockTargetState", "value": "secured"]
            ], in: [f.home])
        })
        guard case .secureAction(let index, let characteristic, let service, let device)? = error else {
            return XCTFail("expected secureAction")
        }
        XCTAssertEqual(index, 1)
        XCTAssertEqual(characteristic, "LockTargetState")
        XCTAssertEqual(service, "LockMechanism")
        XCTAssertEqual(device, "Front Door")
        XCTAssertEqual(error?.fields["riskTier"] as? String, "secure")
        XCTAssertEqual(error?.fields["action"] as? Int, 1)
        XCTAssertTrue(error?.message.contains("would make the scene Secure") ?? false)
        XCTAssertTrue(f.home.log.isEmpty)
        XCTAssertTrue(f.home.scenes.isEmpty)
    }

    func testCreateRefusesDuplicatesBlankAndTakenNames() async {
        let f = SceneFixture()
        f.scene("Movie", [f.lampOn])
        let on: [String: Any] = ["name": "Lamp", "characteristic": "On", "value": true]

        guard case .duplicateAction(_, let index, _, _)? = await sceneError({
            try SceneAccess.planCreate(name: "Dinner", actions: [on, ["id": f.light.id, "characteristic": "PowerState", "value": false]], in: [f.home])
        }) else { return XCTFail("expected duplicateAction") }
        XCTAssertEqual(index, 1)

        guard case .invalidName? = await sceneError({ try SceneAccess.planCreate(name: "  ", actions: [on], in: [f.home]) }) else {
            return XCTFail("expected invalidName")
        }
        guard case .nameTaken? = await sceneError({ try SceneAccess.planCreate(name: "movie", actions: [on], in: [f.home]) }) else {
            return XCTFail("expected nameTaken")
        }
        XCTAssertTrue(f.home.log.isEmpty)
    }

    func testCreatePicksTheHomeAndKeepsActionsInsideIt() async throws {
        let f = SceneFixture()
        let cabinLamp = FakeAccessory("Stove Light", services: [.lightbulb()])
        let cabin = FakeSceneHome("Cabin", isPrimary: false, accessories: [cabinLamp])
        let homes: [SceneHomeModel] = [f.home, cabin]
        let on: [String: Any] = ["name": "Lamp", "characteristic": "On", "value": true]

        XCTAssertEqual(try SceneAccess.planCreate(name: "A", actions: [on], in: homes).home.name, "Home", "the primary home by default")
        XCTAssertEqual(try SceneAccess.planCreate(name: "A", actions: [["name": "Stove Light", "characteristic": "On", "value": true]],
                                                  home: "cabin", in: homes).home.name, "Cabin")

        // A device from another home cannot go into this home's scene.
        guard case .invalidAction? = await sceneError({ try SceneAccess.planCreate(name: "A", actions: [on], home: "Cabin", in: homes) }) else {
            return XCTFail("expected invalidAction")
        }
        guard case .homeNotFound? = await sceneError({ try SceneAccess.planCreate(name: "A", actions: [on], home: "Boat", in: homes) }) else {
            return XCTFail("expected homeNotFound")
        }
        f.home.isPrimary = false
        guard case .homeRequired? = await sceneError({ try SceneAccess.planCreate(name: "A", actions: [on], in: homes) }) else {
            return XCTFail("expected homeRequired")
        }
    }

    func testCreateRemovesTheHalfBuiltSceneWhenHomeKitRefusesAnAction() async {
        let f = SceneFixture()
        f.home.failing = ["add"]
        let error = await sceneError({
            try await SceneAccess.create(try SceneAccess.planCreate(
                name: "Movie", actions: [["name": "Lamp", "characteristic": "On", "value": true]], in: [f.home]))
        })
        guard case .applyFailed? = error else { return XCTFail("expected applyFailed") }
        XCTAssertEqual(error?.fields["rolledBack"] as? Bool, true)
        XCTAssertEqual(error?.message, "HomeKit refused to add PowerState on 'Lamp': HomeKit said no")
        XCTAssertTrue(f.home.scenes.isEmpty)
        XCTAssertEqual(f.home.log, ["create Movie", "delete Movie"])
    }

    // MARK: Update

    func testUpdateOfAMixedSceneKeepsItsOpaqueAction() async throws {
        let f = SceneFixture()
        let media = FakeSceneAction.opaque("HMMediaPlaybackAction")
        let scene = f.scene("Movie", [f.lampOn, media, f.lampDim])

        let plan = try SceneAccess.planUpdate(scene, rename: "Film", set: [
            ["name": "Lamp", "characteristic": "Brightness", "value": 20],      // retarget
            ["name": "Fan", "characteristic": "On", "value": true],             // add
            ["name": "Lamp", "characteristic": "On", "value": true]             // already so
        ], remove: [])
        XCTAssertTrue(f.home.log.isEmpty)
        XCTAssertEqual(plan.writes.map(\.change), ["change", "add", "unchanged"])
        XCTAssertEqual(plan.preview["opaqueActionsKept"] as? Int, 1)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(plan.preview))

        let result = try await SceneAccess.update(plan)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        XCTAssertEqual(f.home.log, ["rename Movie to Film", "update Brightness=20 in Film", "add PowerState=true to Film"])
        XCTAssertEqual(result["name"] as? String, "Film")
        XCTAssertEqual(result["actionCount"] as? Int, 4)
        XCTAssertEqual(result["opaqueActions"] as? Int, 1)
        XCTAssertEqual((result["applied"] as? [[String: Any]])?.compactMap { $0["change"] as? String }, ["rename", "change", "add"])
        XCTAssertEqual((result["unchanged"] as? [[String: Any]])?.count, 1)

        XCTAssertTrue(scene.scene.actions.contains { $0.id == media.id && $0.isOpaque }, "the opaque action must survive")
        XCTAssertEqual(targets(of: scene.scene), ["Lamp.PowerState": "true", "Lamp.Brightness": "20", "Fan.PowerState": "true"])
    }

    func testUpdateRemovesWriteActionsByDeviceOrIdAndNothingElse() async throws {
        let f = SceneFixture()
        let media = FakeSceneAction.opaque()
        let fanOn = f.fanOn
        let scene = f.scene("Movie", [f.lampOn, f.lampDim, fanOn, media])

        let plan = try SceneAccess.planUpdate(scene, remove: [
            ["name": "Lamp", "characteristic": "Brightness"],
            ["actionId": fanOn.id]
        ])
        _ = try await SceneAccess.update(plan)
        XCTAssertEqual(targets(of: scene.scene), ["Lamp.PowerState": "true"])
        XCTAssertTrue(scene.scene.actions.contains { $0.id == media.id })
        XCTAssertEqual(f.home.log.count, 2)
    }

    func testUpdateRefusesToRemoveAnOpaqueAction() async {
        let f = SceneFixture()
        let media = FakeSceneAction.opaque()
        let scene = f.scene("Movie", [f.lampOn, media])
        let error = await sceneError({ try SceneAccess.planUpdate(scene, remove: [["actionId": media.id]]) })
        guard case .opaqueRemoval(let index, let id)? = error else { return XCTFail("expected opaqueRemoval") }
        XCTAssertEqual(index, 0)
        XCTAssertEqual(id, media.id)
        XCTAssertEqual(scene.scene.actions.count, 2)
        XCTAssertTrue(f.home.log.isEmpty)
    }

    func testUpdateRefusesAddingOrRetargetingASecureAction() async throws {
        let f = SceneFixture()
        let plain = f.scene("Leave", [f.lampOn])
        let lockSpec: [String: Any] = ["name": "Front Door", "characteristic": "LockTargetState", "value": 1]
        let adding = await sceneError({ try SceneAccess.planUpdate(plain, set: [lockSpec]) })
        guard case .secureAction? = adding else { return XCTFail("expected secureAction") }
        XCTAssertEqual(adding?.fields["riskTier"] as? String, "secure")
        XCTAssertTrue(adding?.message.contains("would make the scene Secure") ?? false)

        // A scene made Secure in the Home app: its lock target cannot be flipped from here either.
        let secure = f.scene("Good Night", kind: .sleep, [f.lockIt, f.lampOn])
        guard case .secureAction? = await sceneError({
            try SceneAccess.planUpdate(secure, set: [["name": "Front Door", "characteristic": "LockTargetState", "value": 0]])
        }) else { return XCTFail("expected secureAction") }

        XCTAssertTrue(f.home.log.isEmpty)
        XCTAssertEqual(plain.scene.actions.count, 1)
        XCTAssertEqual(SceneAccess.riskTier(of: plain.scene), .control)
    }

    func testUpdateCanEditOrStripASecureSceneWithoutTouchingTheLock() async throws {
        let f = SceneFixture()
        let lockIt = f.lockIt
        let scene = f.scene("Leave", [lockIt, f.lampOn])

        _ = try await SceneAccess.update(try SceneAccess.planUpdate(scene, set: [["name": "Fan", "characteristic": "On", "value": false]]))
        XCTAssertEqual(SceneAccess.riskTier(of: scene.scene), .secure, "still Secure, still refused by run")
        guard case .secureScene? = await sceneError({ try await SceneAccess.run(scene) }) else { return XCTFail("expected secureScene") }

        _ = try await SceneAccess.update(try SceneAccess.planUpdate(scene, remove: [["actionId": lockIt.id]]))
        XCTAssertEqual(SceneAccess.riskTier(of: scene.scene), .control)
        XCTAssertTrue(f.lockTarget.writes.isEmpty)
        XCTAssertTrue(f.home.executions.isEmpty)
    }

    func testBuiltInScenesCannotBeRenamedButTheirActionsCanChange() async throws {
        let f = SceneFixture()
        let scene = f.scene("Good Morning", kind: .wakeUp, [f.lampOn])
        let error = await sceneError({ try SceneAccess.planUpdate(scene, rename: "Sunrise") })
        guard case .protectedScene(_, let kind, let operation)? = error else { return XCTFail("expected protectedScene") }
        XCTAssertEqual(kind, .wakeUp)
        XCTAssertEqual(operation, "renamed")
        XCTAssertEqual(error?.message, "'Good Morning' is a built-in scene (wake_up). Built-in scenes cannot be renamed")
        XCTAssertEqual(error?.fields["builtIn"] as? Bool, true)

        _ = try await SceneAccess.update(try SceneAccess.planUpdate(scene, rename: "Good Morning",
                                                                    set: [["name": "Lamp", "characteristic": "Brightness", "value": 60]]))
        XCTAssertEqual(f.home.log, ["add Brightness=60 to Good Morning"])
    }

    func testUpdateRefusesEmptyConflictingAndUnknownEdits() async {
        let f = SceneFixture()
        f.scene("Dinner", [])
        let scene = f.scene("Movie", [f.lampOn])

        guard case .nothingToChange? = await sceneError({ try SceneAccess.planUpdate(scene) }) else { return XCTFail("expected nothingToChange") }
        guard case .nothingToChange? = await sceneError({
            try SceneAccess.planUpdate(scene, rename: "Movie", set: [["name": "Lamp", "characteristic": "On", "value": true]])
        }) else { return XCTFail("expected nothingToChange") }
        guard case .conflictingEdit? = await sceneError({
            try SceneAccess.planUpdate(scene, set: [["name": "Lamp", "characteristic": "On", "value": false]],
                                       remove: [["name": "Lamp", "characteristic": "On"]])
        }) else { return XCTFail("expected conflictingEdit") }
        guard case .actionNotInScene? = await sceneError({ try SceneAccess.planUpdate(scene, remove: [["name": "Fan", "characteristic": "On"]]) }) else {
            return XCTFail("expected actionNotInScene")
        }
        guard case .actionNotInScene? = await sceneError({ try SceneAccess.planUpdate(scene, remove: [["actionId": "nope"]]) }) else {
            return XCTFail("expected actionNotInScene")
        }
        guard case .nameTaken? = await sceneError({ try SceneAccess.planUpdate(scene, rename: "dinner") }) else { return XCTFail("expected nameTaken") }
        guard case .invalidAction(let list, _, _, _)? = await sceneError({
            try SceneAccess.planUpdate(scene, set: [["name": "Lamp", "characteristic": "Brightness", "value": 12.5]])
        }) else { return XCTFail("expected invalidAction") }
        XCTAssertEqual(list, "set")
        XCTAssertTrue(f.home.log.isEmpty)
    }

    func testUpdateReportsWhatWasAppliedWhenHomeKitRefusesAStep() async {
        let f = SceneFixture()
        let scene = f.scene("Movie", [f.lampOn])
        f.home.failing = ["add"]
        let error = await sceneError({
            try await SceneAccess.update(try SceneAccess.planUpdate(scene, rename: "Film",
                                                                    set: [["name": "Fan", "characteristic": "On", "value": true]]))
        })
        guard case .applyFailed? = error else { return XCTFail("expected applyFailed") }
        XCTAssertEqual(error?.message, "HomeKit refused to add PowerState on 'Fan': HomeKit said no")
        XCTAssertEqual((error?.fields["applied"] as? [[String: Any]])?.compactMap { $0["change"] as? String }, ["rename"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(error?.fields ?? [:]))
    }

    // MARK: Delete

    func testDeleteRemovesAUserScene() async throws {
        let f = SceneFixture()
        let scene = f.scene("Movie", [f.lampOn, .opaque()])
        let result = try await SceneAccess.delete(scene)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        XCTAssertEqual(result["deleted"] as? Bool, true)
        XCTAssertEqual(result["name"] as? String, "Movie")
        XCTAssertEqual((result["actions"] as? [[String: Any]])?.count, 2)
        XCTAssertTrue(f.home.scenes.isEmpty)
        XCTAssertEqual(f.home.log, ["delete Movie"])
    }

    func testDeleteRefusesBuiltInAndAutomationScenesWithTheReason() async {
        let f = SceneFixture()
        let builtIn = f.scene("Good Night", kind: .sleep, [f.lampOn])
        let error = await sceneError({ try await SceneAccess.delete(builtIn) })
        guard case .protectedScene? = error else { return XCTFail("expected protectedScene") }
        XCTAssertEqual(error?.message, "'Good Night' is a built-in scene (sleep). Built-in scenes cannot be deleted")
        XCTAssertEqual(error?.fields["type"] as? String, "sleep")

        let owned = f.scene("Automation 1", kind: .triggerOwned, [f.lampOn])
        let ownedError = await sceneError({ try await SceneAccess.delete(owned) })
        XCTAssertEqual(ownedError?.message, "'Automation 1' belongs to an automation and cannot be deleted as a scene")

        XCTAssertEqual(f.home.scenes.count, 2)
        XCTAssertTrue(f.home.log.isEmpty)
    }
}
