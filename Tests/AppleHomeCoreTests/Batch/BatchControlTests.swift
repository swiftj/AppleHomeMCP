import XCTest
@testable import AppleHomeCore

@MainActor
final class BatchControlTests: XCTestCase {
    private let hall = FakeRoom("Hall")
    private let office = FakeRoom("Office")

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    private func home(_ accessories: [FakeAccessory]) -> [HomeModel] {
        [FakeHome("Home", rooms: [hall, office], accessories: accessories)]
    }

    private func sensor(_ name: String, room: FakeRoom) -> FakeAccessory {
        let motion = FakeCharacteristic(BatchFakeType.motionDetected, value: false,
                                        properties: .init(readable: true, writable: false, notifying: true),
                                        metadata: .init(format: "bool"))
        return FakeAccessory(name, room: room, services: [FakeService(name, type: BatchFakeType.motionSensor, characteristics: [motion])])
    }

    private func entry(_ name: String, in result: BatchResult) -> BatchDeviceResult? {
        result.devices.first { $0.name == name }
    }

    private func refusal<T>(_ body: () async throws -> T) async -> Error? {
        do { _ = try await body(); return nil } catch { return error }
    }

    // MARK: Secure devices

    func testRoomWithALockLeavesTheLockUntouchedAndListsItAsSkipped() async throws {
        let lamp = FakeLight("Lamp", room: hall)
        let spot = FakeLight("Spot", room: hall)
        let lock = FakeLock("Front Door", room: hall)
        let elsewhere = FakeLight("Desk", room: office)
        let homes = home([lamp.accessory, spot.accessory, lock.accessory, sensor("Motion", room: hall), elsewhere.accessory])

        let plan = try BatchPlanner.plan(.filter(BatchFilter(room: "hall")), action: .off, homes: homes)
        XCTAssertEqual(plan.steps.map(\.target.accessory.name), ["Lamp", "Spot"])
        XCTAssertEqual(plan.skipped.map(\.target.accessory.name), ["Front Door"])
        XCTAssertEqual(plan.skipped.first?.reason, .secure)
        XCTAssertEqual(plan.ignored, 1, "the motion sensor cannot be switched and is not listed")

        let result = try await BatchExecutor.run(plan)
        XCTAssertEqual(lamp.power.value as? Bool, false)
        XCTAssertEqual(spot.power.value as? Bool, false)
        XCTAssertEqual(elsewhere.power.value as? Bool, true)
        XCTAssertTrue(lock.target.writes.isEmpty)
        XCTAssertEqual(lock.target.value as? Int, 1)

        XCTAssertEqual(result.summary, .init(succeeded: 2, failed: 0, skipped: 1, unreachable: 0))
        let skipped = try XCTUnwrap(entry("Front Door", in: result))
        XCTAssertEqual(skipped.status, .skipped)
        XCTAssertEqual(skipped.dictionary["reason"] as? String, "secure")
        XCTAssertEqual(skipped.dictionary["riskTier"] as? String, "secure")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result.dictionary))
    }

    func testExplicitlyListedSecureDevicesAreSkippedToo() async throws {
        let lamp = FakeLight("Lamp", room: hall, on: false)
        let lock = FakeLock("Front Door", room: hall)
        let homes = home([lamp.accessory, lock.accessory])
        let selection = BatchSelection.devices([DeviceSelector(target: .id(lock.accessory.id)),
                                                DeviceSelector(target: .id(lamp.accessory.id))])

        let result = try await BatchExecutor.run(BatchPlanner.plan(selection, action: .on, homes: homes))
        XCTAssertEqual(result.summary, .init(succeeded: 1, failed: 0, skipped: 1, unreachable: 0))
        XCTAssertEqual(lamp.power.value as? Bool, true)
        XCTAssertTrue(lock.target.writes.isEmpty)
    }

    func testRawSecureCharacteristicIsSkippedByIdByServiceIdAndInPairs() async throws {
        let lock = FakeLock("Front Door", room: hall)
        let homes = home([lock.accessory])
        let unlock = BatchAction.characteristic("LockTargetState", value: 0)
        let serviceID = lock.accessory.services[1].id

        for selection in [
            BatchSelection.devices([DeviceSelector(target: .id(lock.accessory.id))]),
            .devices([DeviceSelector(target: .id(serviceID))]),
            .devices([DeviceSelector(target: .name("Front Door", room: nil, home: nil), service: "LockMechanism")]),
            .pairs([BatchPair(device: DeviceSelector(target: .id(lock.accessory.id)), action: unlock)]),
            .filter(BatchFilter(type: "lock"))
        ] {
            let plan = try BatchPlanner.plan(selection, action: unlock, homes: homes)
            XCTAssertTrue(plan.steps.isEmpty)
            XCTAssertEqual(plan.skipped.map(\.reason), [.secure])
            let result = try await BatchExecutor.run(plan)
            XCTAssertEqual(result.summary.skipped, 1)
        }
        XCTAssertTrue(lock.target.writes.isEmpty)
    }

    func testGarageDoorWithALightSwitchesOnlyTheLight() async throws {
        let door = FakeCharacteristic(BatchFakeType.doorTarget, value: 1, metadata: .init(format: "uint8"))
        let power = FakeCharacteristic.power(true)
        let garage = FakeAccessory("Garage", room: hall, services: [
            FakeService("Door", type: BatchFakeType.garage, isPrimary: true, characteristics: [door]),
            FakeService("Garage Light", type: FakeType.lightbulb, characteristics: [power])
        ])
        let alarm = FakeAccessory("Alarm", room: hall, services: [
            FakeService("Alarm", type: BatchFakeType.securitySystem, characteristics: [
                FakeCharacteristic(BatchFakeType.securityTarget, value: 1, metadata: .init(format: "uint8"))
            ])
        ])

        let result = try await BatchExecutor.run(BatchPlanner.plan(.filter(BatchFilter()), action: .off, homes: home([garage, alarm])))
        XCTAssertEqual(power.value as? Bool, false)
        XCTAssertTrue(door.writes.isEmpty)
        XCTAssertEqual(result.summary, .init(succeeded: 1, failed: 0, skipped: 2, unreachable: 0))
    }

    // MARK: Limit and dry run

    func testFilterOverTheLimitIsRefusedUnlessDryRun() async throws {
        let lights = (1...4).map { FakeLight("Light \($0)", room: hall) }
        let homes = home(lights.map(\.accessory))
        let selection = BatchSelection.filter(BatchFilter(room: "Hall", type: "light"))

        let error = await refusal { try BatchPlanner.plan(selection, action: .off, homes: homes, limit: 3) }
        guard case .overLimit(let count, let limit)? = error as? BatchError else { return XCTFail("expected overLimit, got \(String(describing: error))") }
        XCTAssertEqual(count, 4)
        XCTAssertEqual(limit, 3)
        XCTAssertEqual((error as? BatchError)?.fields["count"] as? Int, 4)
        XCTAssertEqual((error as? BatchError)?.fields["limit"] as? Int, 3)

        let dry = try await BatchExecutor.control(selection, action: .off, homes: homes, limit: 3, dryRun: true)
        XCTAssertEqual(dry["dryRun"] as? Bool, true)
        XCTAssertEqual(dry["count"] as? Int, 4)
        let writes = try XCTUnwrap(dry["writes"] as? [[String: Any]])
        XCTAssertEqual(writes.count, 4)
        XCTAssertEqual(writes[0]["name"] as? String, "Light 1")
        XCTAssertEqual(writes[0]["service"] as? String, "Light 1")
        XCTAssertEqual(writes[0]["characteristic"] as? String, "PowerState")
        XCTAssertEqual(writes[0]["value"] as? Bool, false)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(dry))
        XCTAssertTrue(lights.allSatisfy { $0.power.writes.isEmpty })

        // At the limit is fine, and explicit lists are not limited.
        XCTAssertEqual(try BatchPlanner.plan(selection, action: .off, homes: homes, limit: 4).steps.count, 4)
        let explicit = BatchSelection.devices(lights.map { DeviceSelector(target: .id($0.accessory.id)) })
        XCTAssertEqual(try BatchPlanner.plan(explicit, action: .off, homes: homes, limit: 1).steps.count, 4)
    }

    func testDryRunPlanCannotBeExecuted() async throws {
        let lamp = FakeLight("Lamp", room: hall)
        let plan = try BatchPlanner.plan(.filter(BatchFilter()), action: .off, homes: home([lamp.accessory]), dryRun: true)
        let error = await refusal { try await BatchExecutor.run(plan) }
        guard case .dryRunPlan? = error as? BatchError else { return XCTFail("expected dryRunPlan") }
        XCTAssertTrue(lamp.power.writes.isEmpty)
    }

    // MARK: Execution

    func testOneFailingDeviceDoesNotStopTheRest() async throws {
        let first = FakeLight("First", room: hall)
        let broken = FakeLight("Broken", room: hall)
        let last = FakeLight("Last", room: hall)
        broken.power.error = BatchBoom()

        let result = try await BatchExecutor.run(
            BatchPlanner.plan(.filter(BatchFilter(room: "Hall")), action: .off, homes: home([first.accessory, broken.accessory, last.accessory])))

        XCTAssertEqual(result.devices.map(\.name), ["First", "Broken", "Last"])
        XCTAssertEqual(result.devices.map(\.status), [.succeeded, .failed, .succeeded])
        XCTAssertEqual(result.summary, .init(succeeded: 2, failed: 1, skipped: 0, unreachable: 0))
        XCTAssertNotNil(result.devices[1].error)

        let write = try XCTUnwrap(result.devices[0].writes.first)
        XCTAssertEqual(write["characteristic"] as? String, "PowerState")
        XCTAssertEqual(write["previous"] as? Bool, true)
        XCTAssertEqual(write["requested"] as? Bool, false)
        XCTAssertEqual(write["readBack"] as? Bool, false)
        XCTAssertEqual(write["confirmed"] as? Bool, true)
        XCTAssertEqual(last.power.value as? Bool, false)
    }

    func testSlowDeviceTimesOutWithoutHoldingUpTheOthers() async throws {
        let quick = FakeLight("Quick", room: hall)
        let slowPower = SlowCharacteristic(FakeType.powerState, value: true, metadata: .init(format: "bool"), writeDelay: 5)
        let slowService = FakeService("Slow", type: FakeType.lightbulb)
        slowService.characteristics = [slowPower]
        let slow = FakeAccessory("Slow", room: hall, services: [slowService])

        let plan = try BatchPlanner.plan(.filter(BatchFilter(room: "Hall")), action: .off, homes: home([slow, quick.accessory]))
        let started = Date()
        let result = try await BatchExecutor.run(plan, timeout: 0.2)

        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(result.devices.map(\.status), [.failed, .succeeded])
        XCTAssertEqual(result.devices[0].dictionary["timedOut"] as? Bool, true)
        XCTAssertEqual(result.devices[0].error, "Timed out after 0.2 seconds")
        XCTAssertEqual(quick.power.value as? Bool, false)
        XCTAssertEqual(result.summary, .init(succeeded: 1, failed: 1, skipped: 0, unreachable: 0))
    }

    func testUnreachableDevicesAreCountedSeparately() async throws {
        let lamp = FakeLight("Lamp", room: hall)
        let away = FakeLight("Away", room: hall, reachable: false)
        let result = try await BatchExecutor.run(
            BatchPlanner.plan(.filter(BatchFilter()), action: .off, homes: home([lamp.accessory, away.accessory])))
        XCTAssertEqual(result.summary, .init(succeeded: 1, failed: 0, skipped: 0, unreachable: 1))
        XCTAssertEqual(entry("Away", in: result)?.status, .unreachable)
        XCTAssertTrue(away.power.writes.isEmpty)
    }

    func testServicesOfOneAccessoryAreAllWritten() async throws {
        let first = FakeCharacteristic.power(true)
        let second = FakeCharacteristic.power(true)
        let strip = FakeAccessory("Strip", room: hall, services: [
            FakeService("Socket 1", type: BatchFakeType.outlet, characteristics: [first]),
            FakeService("Socket 2", type: BatchFakeType.outlet, characteristics: [second])
        ])
        let homes = home([strip])

        let result = try await BatchExecutor.run(BatchPlanner.plan(.filter(BatchFilter(type: "outlet")), action: .off, homes: homes))
        XCTAssertEqual(result.summary.succeeded, 2)
        XCTAssertEqual(first.value as? Bool, false)
        XCTAssertEqual(second.value as? Bool, false)

        // Named explicitly, the same accessory is ambiguous: neither socket is primary.
        let explicit = try BatchPlanner.plan(.devices([DeviceSelector(target: .id(strip.id))]), action: .on, homes: homes)
        XCTAssertTrue(explicit.steps.isEmpty)
        XCTAssertEqual((explicit.failed.first?.fields["candidates"] as? [[String: Any]])?.count, 2)
    }

    // MARK: Actions

    func testBrightnessIsValidatedWhenPlanning() async throws {
        let lamp = FakeLight("Lamp", room: hall, brightness: 80)
        let plug = FakeAccessory("Plug", room: hall, services: [
            FakeService("Plug", type: FakeType.lightbulb, characteristics: [.power(true)])
        ])
        let homes = home([lamp.accessory, plug])

        let plan = try BatchPlanner.plan(.filter(BatchFilter(type: "lights")), action: .brightness(40), homes: homes)
        XCTAssertEqual(plan.steps.count, 1)
        XCTAssertEqual(plan.steps[0].writes.first?.characteristic, "Brightness")
        XCTAssertEqual(plan.steps[0].writes.first?.json as? Int, 40)
        XCTAssertEqual(plan.skipped.map(\.reason), [.unsupportedAction], "a type filter lists what it could not act on")

        let result = try await BatchExecutor.run(plan)
        XCTAssertEqual(lamp.level.value as? Int, 40)
        XCTAssertEqual(result.devices[0].writes.first?["previous"] as? Int, 80)

        let invalid = try BatchPlanner.plan(.filter(BatchFilter(type: "light")), action: .brightness(150), homes: homes)
        XCTAssertTrue(invalid.steps.isEmpty)
        XCTAssertEqual(invalid.failed.first?.fields["nearest"] as? Int, 100)
        XCTAssertEqual(invalid.failed.first?.device["name"] as? String, "Lamp")
    }

    func testPairsApplyDifferentActionsAndReportBadOnesPerItem() async throws {
        let lamp = FakeLight("Lamp", room: hall, on: false, brightness: 10)
        let spot = FakeLight("Spot", room: hall)
        let selection = BatchSelection.pairs([
            BatchPair(device: DeviceSelector(target: .id(lamp.accessory.id)), action: .on),
            BatchPair(device: DeviceSelector(target: .id(lamp.accessory.id)), action: .brightness(60)),
            BatchPair(device: DeviceSelector(target: .name("Spot", room: "Hall", home: nil)), action: .characteristic("PowerState", value: false)),
            BatchPair(device: DeviceSelector(target: .id(spot.accessory.id)), action: BatchAction(name: "explode")),
            BatchPair(device: DeviceSelector(target: .name("Nowhere", room: nil, home: nil)), action: .on)
        ])

        let result = try await BatchExecutor.run(BatchPlanner.plan(selection, homes: home([lamp.accessory, spot.accessory])))
        XCTAssertEqual(result.summary, .init(succeeded: 3, failed: 2, skipped: 0, unreachable: 0))
        XCTAssertEqual(lamp.power.value as? Bool, true)
        XCTAssertEqual(lamp.level.value as? Int, 60)
        XCTAssertEqual(spot.power.value as? Bool, false)
        XCTAssertEqual(result.devices.filter { $0.status == .failed }.compactMap(\.error),
                       ["Unknown action: explode", "Device not found: Nowhere"])
    }

    func testActionProblemsRefuseTheWholeCall() async {
        let lamp = FakeLight("Lamp", room: hall)
        let homes = home([lamp.accessory])
        let everything = BatchSelection.filter(BatchFilter())

        var error = await refusal { try BatchPlanner.plan(everything, action: BatchAction(name: "explode"), homes: homes) }
        guard case .unknownAction(_, let available)? = error as? BatchError else { return XCTFail("expected unknownAction") }
        XCTAssertEqual(available, ["on", "off", "brightness", "characteristic"])

        error = await refusal { try BatchPlanner.plan(everything, action: BatchAction(name: "brightness"), homes: homes) }
        guard case .missingValue? = error as? BatchError else { return XCTFail("expected missingValue") }

        error = await refusal { try BatchPlanner.plan(everything, homes: homes) }
        guard case .missingAction? = error as? BatchError else { return XCTFail("expected missingAction") }
    }

    func testRepeatedDevicesAreWrittenOnce() async throws {
        let lamp = FakeLight("Lamp", room: hall)
        let twice = BatchSelection.devices([DeviceSelector(target: .id(lamp.accessory.id)),
                                            DeviceSelector(target: .name("lamp", room: nil, home: nil))])
        let result = try await BatchExecutor.run(BatchPlanner.plan(twice, action: .off, homes: home([lamp.accessory])))
        XCTAssertEqual(result.devices.count, 1)
        XCTAssertEqual(lamp.power.writes.count, 1)
    }

    // MARK: Filters

    func testFilterErrorsNameWhatIsAvailable() async {
        let homes = home([FakeLight("Lamp", room: hall).accessory])

        var error = await refusal { try BatchPlanner.plan(.filter(BatchFilter(room: "Attic")), action: .off, homes: homes) }
        XCTAssertEqual(error as? AddressingError, .roomNotFound(room: "Attic", available: ["Hall", "Office"]))

        error = await refusal { try BatchPlanner.plan(.filter(BatchFilter(home: "Cabin")), action: .off, homes: homes) }
        XCTAssertEqual(error as? AddressingError, .homeNotFound(home: "Cabin", available: ["Home"]))

        error = await refusal { try BatchPlanner.plan(.filter(BatchFilter(type: "toaster")), action: .off, homes: homes) }
        guard case .unknownType(_, let available)? = error as? BatchError else { return XCTFail("expected unknownType") }
        XCTAssertTrue(available.contains("light"))
        XCTAssertFalse(available.contains("accessory_information"))
    }

    func testZoneFilterNeedsTheLookupHook() async throws {
        let lamp = FakeLight("Lamp", room: hall)
        let desk = FakeLight("Desk", room: office)
        let homes = home([lamp.accessory, desk.accessory])
        let downstairs = BatchSelection.filter(BatchFilter(zone: "Downstairs"))

        var error = await refusal { try BatchPlanner.plan(downstairs, action: .off, homes: homes) }
        guard case .zonesNotSupported? = error as? BatchError else { return XCTFail("expected zonesNotSupported") }

        let lookup: BatchResolver.ZoneLookup = { zone, _ in zone.lowercased() == "downstairs" ? ["Hall"] : nil }
        let plan = try BatchPlanner.plan(downstairs, action: .off, homes: homes, zoneRooms: lookup)
        XCTAssertEqual(plan.steps.map(\.target.accessory.name), ["Lamp"])

        error = await refusal {
            try BatchPlanner.plan(.filter(BatchFilter(zone: "Roof")), action: .off, homes: homes, zoneRooms: lookup)
        }
        guard case .zoneNotFound? = error as? BatchError else { return XCTFail("expected zoneNotFound") }
    }

    // MARK: Arguments

    func testSelectionAndActionFromArguments() throws {
        guard case .devices(let selectors) = try BatchSelection(arguments: ["ids": ["A", " B "], "devices": [["name": "Lamp", "room": "Hall"]]]) else {
            return XCTFail("expected devices")
        }
        XCTAssertEqual(selectors, [DeviceSelector(target: .id("A")), DeviceSelector(target: .id("B")),
                                   DeviceSelector(target: .name("Lamp", room: "Hall", home: nil))])

        guard case .filter(let filter) = try BatchSelection(arguments: ["filter": ["room": "Hall", "type": "light", "home": NSNull()]]) else {
            return XCTFail("expected filter")
        }
        XCTAssertEqual(filter, BatchFilter(room: "Hall", type: "light"))

        guard case .pairs(let pairs) = try BatchSelection(arguments: ["actions": [["id": "A", "action": "Brightness", "value": 30],
                                                                                 ["name": "Lamp", "characteristic": "Hue", "value": 120]]]) else {
            return XCTFail("expected pairs")
        }
        XCTAssertEqual(pairs.map(\.action.name), ["brightness", "characteristic"])
        XCTAssertEqual(pairs[1].action.characteristic, "Hue")

        XCTAssertThrowsError(try BatchSelection(arguments: [:]))
        XCTAssertThrowsError(try BatchSelection(arguments: ["ids": ["A"], "filter": ["room": "Hall"]]))
        XCTAssertThrowsError(try BatchSelection(arguments: ["ids": [1, 2]]))
        XCTAssertThrowsError(try BatchAction(arguments: ["value": 1]))
        XCTAssertEqual(try BatchAction(arguments: ["action": " ON "]).name, "on")
    }

    // MARK: State

    func testStateOfASelectionReadsEveryDeviceIncludingSecureOnes() async throws {
        let lamp = FakeLight("Lamp", room: hall, on: true, brightness: 80)
        lamp.level.freshValue = 55
        let lock = FakeLock("Front Door", room: hall)
        let away = FakeLight("Away", room: hall, on: false, reachable: false)
        let homes = home([lamp.accessory, lock.accessory, away.accessory, FakeLight("Desk", room: office).accessory])

        let state = try await BatchState.read(.filter(BatchFilter(room: "Hall")), homes: homes)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(state))
        let devices = try XCTUnwrap(state["devices"] as? [[String: Any]])
        XCTAssertEqual(devices.map { $0["name"] as? String }, ["Lamp", "Front Door", "Away"])

        func characteristics(_ device: [String: Any]) -> [[String: Any]] {
            ((device["services"] as? [[String: Any]])?.first?["characteristics"] as? [[String: Any]]) ?? []
        }
        let level = try XCTUnwrap(characteristics(devices[0]).first { $0["characteristic"] as? String == "Brightness" })
        XCTAssertEqual(level["value"] as? Int, 55)
        XCTAssertEqual(level["cached"] as? Bool, false)
        XCTAssertEqual((devices[0]["services"] as? [[String: Any]])?.count, 1, "AccessoryInformation is left out")

        let lockState = try XCTUnwrap(characteristics(devices[1]).first { $0["characteristic"] as? String == "LockCurrentState" })
        XCTAssertEqual(lockState["label"] as? String, "secured")

        XCTAssertEqual(devices[2]["reachable"] as? Bool, false)
        XCTAssertEqual(devices[2]["values"] as? String, "cached")
        XCTAssertEqual(characteristics(devices[2]).first?["cached"] as? Bool, true)
        XCTAssertEqual(characteristics(devices[2]).first?["value"] as? Bool, false)

        let summary = try XCTUnwrap(state["summary"] as? [String: Int])
        XCTAssertEqual(summary, ["devices": 3, "reachable": 2, "unreachable": 1, "timedOut": 0, "failed": 0])
        XCTAssertTrue(lamp.power.writes.isEmpty)
    }

    func testStateFallsBackToCachedValuesWhenADeviceIsSlow() async throws {
        let slowPower = SlowCharacteristic(FakeType.powerState, value: true, metadata: .init(format: "bool"), readDelay: 2)
        let service = FakeService("Slow", type: FakeType.switchService)
        service.characteristics = [slowPower]
        let slow = FakeAccessory("Slow", room: hall, services: [service])
        let lamp = FakeLight("Lamp", room: hall)
        let selection = BatchSelection.devices([DeviceSelector(target: .id(slow.id)), DeviceSelector(target: .id(lamp.accessory.id)),
                                                DeviceSelector(target: .id("missing"))])

        let state = try await BatchState.read(selection, homes: home([slow, lamp.accessory]), timeout: 0.2)
        let devices = try XCTUnwrap(state["devices"] as? [[String: Any]])
        XCTAssertEqual(devices[0]["timedOut"] as? Bool, true)
        XCTAssertEqual(devices[0]["values"] as? String, "cached")
        XCTAssertEqual(devices[1]["values"] as? String, "fresh")
        XCTAssertEqual((state["failed"] as? [[String: Any]])?.first?["error"] as? String, "Device not found: missing")
        XCTAssertEqual((state["summary"] as? [String: Int])?["timedOut"], 1)
    }
}
