import XCTest
@testable import AppleHomeCore

struct FakeAutomation: AutomationModel {
    var id = UUID().uuidString
    var name: String
    var isEnabled = true
    var lastFired: Date?
    var kind: AutomationKind
    var scenes: [SceneModel] = []
}

final class FakeAutomationHome: AutomationHomeModel {
    struct Refused: Error, LocalizedError { var errorDescription: String? { "HomeKit said no" } }

    let id = UUID().uuidString
    var name: String
    var isPrimary: Bool
    var rooms: [RoomModel] = []
    var accessories: [AccessoryModel]
    var scenes: [SceneModel]
    var automations: [AutomationModel]
    var created: [AutomationSpec] = []
    /// When false, a new automation stays disabled, as without a home hub.
    var canEnable = true
    var refuses = false

    init(_ name: String = "Home", isPrimary: Bool = true, accessories: [FakeAccessory] = [], scenes: [FakeScene] = [],
         automations: [FakeAutomation] = []) {
        self.name = name
        self.isPrimary = isPrimary
        self.accessories = accessories
        self.scenes = scenes
        self.automations = automations
    }

    func setEnabled(_ enabled: Bool, for automation: AutomationModel) async throws {
        if refuses { throw Refused() }
        automations = automations.map { item in
            guard item.id == automation.id, var fake = item as? FakeAutomation else { return item }
            fake.isEnabled = enabled
            return fake
        }
    }

    func createAutomation(_ spec: AutomationSpec) async throws -> AutomationModel {
        if refuses { throw Refused() }
        created.append(spec)
        let automation = FakeAutomation(name: spec.name, isEnabled: spec.enabled && canEnable,
                                        kind: .event(events: [], endEvents: [], conditions: nil, weekdays: spec.weekdays, once: false),
                                        scenes: spec.scenes)
        automations.append(automation)
        return automation
    }

    func deleteAutomation(_ automation: AutomationModel) async throws {
        if refuses { throw Refused() }
        automations.removeAll { $0.id == automation.id }
    }

    // Scene editing is not what these tests are about.
    func execute(_ scene: SceneModel) async throws {}
    func createScene(named name: String) async throws -> SceneModel { FakeScene(name) }
    func deleteScene(_ scene: SceneModel) async throws {}
    func rename(_ scene: SceneModel, to name: String) async throws {}
    func addWrite(of value: Any, to characteristic: CharacteristicModel, in scene: SceneModel) async throws {}
    func updateTarget(of action: SceneActionModel, in scene: SceneModel, to value: Any) async throws {}
    func removeAction(_ action: SceneActionModel, from scene: SceneModel) async throws {}
}

@MainActor
final class AutomationAccessTests: XCTestCase {
    private let lockCurrent = FakeCharacteristic(HAPUUID.normalize("1D"), value: 1,
                                                 properties: .init(readable: true, writable: false, notifying: true),
                                                 metadata: .init(format: "uint8", validValues: [0, 1, 2, 3]))
    private let silent = FakeCharacteristic(FakeType.brightness, value: 10,
                                            properties: .init(readable: true, writable: true, notifying: false),
                                            metadata: .init(format: "int", minimum: 0, maximum: 100))

    private func home(automations: [FakeAutomation] = []) -> FakeAutomationHome {
        let lockService = FakeService("Front Door", type: HAPUUID.normalize("45"), isPrimary: true, characteristics: [lockCurrent])
        let lock = FakeAccessory("Front Door", room: FakeRoom("Hall"), services: [lockService])
        let lamp = FakeAccessory("Lamp", services: [FakeService("Lamp", type: FakeType.lightbulb, isPrimary: true, characteristics: [.power(), silent])])
        return FakeAutomationHome(accessories: [lock, lamp], scenes: [FakeScene("Evening"), FakeScene("Morning")], automations: automations)
    }

    private func watched(_ home: FakeAutomationHome) -> AutomationCharacteristic {
        let lock = home.accessories[0]
        return AutomationCharacteristic(characteristic: lockCurrent, service: lock.services[0], accessory: lock)
    }

    // MARK: - Describing

    func testTriggerSummaries() {
        let h = home()
        func summary(_ events: [AutomationEvent], days: [Int] = [], conditions: String? = nil, once: Bool = false) -> String {
            AutomationAccess.triggerSummary(.event(events: events, endEvents: [], conditions: conditions, weekdays: days, once: once))
        }
        XCTAssertEqual(summary([.time(hour: 7, minute: 5)], days: [2, 3]), "When at 07:05, on Mon, Tue")
        XCTAssertEqual(summary([.sun(.sunset, offsetMinutes: -45)]), "When 45 minutes before sunset")
        XCTAssertEqual(summary([.sun(.sunrise, offsetMinutes: 0)], days: [1, 2, 3, 4, 5, 6, 7]), "When at sunrise")
        XCTAssertEqual(summary([.characteristic(watched(h), value: 0)]), "When Front Door LockCurrentState becomes unsecured")
        XCTAssertEqual(summary([.characteristic(watched(h), value: nil)], conditions: "x", once: true),
                       "When Front Door LockCurrentState changes, with conditions, once")
        XCTAssertEqual(summary([.range(watched(h), minimum: 2, maximum: nil), .presence("the first person arrives")]),
                       "When Front Door LockCurrentState rises to 2.0 or above, or the first person arrives")
        XCTAssertEqual(summary([]), "No trigger events reported by HomeKit")
        XCTAssertTrue(AutomationAccess.triggerSummary(.timer(fireDate: Date(timeIntervalSince1970: 0), recurrence: "every 1 day")).contains("repeating every 1 day"))
    }

    func testListAndDescribe() {
        let own = FakeScene("Own", kind: .triggerOwned, actions: [.write(lockCurrent, to: 1, service: nil, accessory: nil)])
        let h = home(automations: [
            FakeAutomation(name: "Zed", isEnabled: false, kind: .other("HMTrigger")),
            FakeAutomation(name: "Alarm", lastFired: Date(timeIntervalSince1970: 0),
                           kind: .event(events: [.characteristic(watched(home()), value: 0)], endEvents: [.duration(seconds: 60)],
                                        conditions: "hour > 20", weekdays: [7], once: false),
                           scenes: [FakeScene("Evening"), own])
        ])
        let listed = AutomationAccess.list([h])[0]["automations"] as? [[String: Any]]
        XCTAssertEqual(listed?.map { $0["name"] as? String }, ["Alarm", "Zed"])
        XCTAssertEqual(listed?[0]["scenes"] as? [String], ["Evening", "(its own 1 action)"])
        XCTAssertEqual(listed?[1]["enabled"] as? Bool, false)

        let detail = AutomationAccess.describe(ResolvedAutomation(home: h, automation: h.automations[1]))
        XCTAssertEqual(detail["type"] as? String, "event")
        XCTAssertEqual(detail["conditions"] as? String, "hour > 20")
        XCTAssertEqual(detail["days"] as? [String], ["sat"])
        let event = (detail["events"] as? [[String: Any]])?.first
        XCTAssertEqual(event?["label"] as? String, "unsecured")
        XCTAssertEqual(event?["device"] as? String, "Front Door")
        XCTAssertEqual(((detail["endEvents"] as? [[String: Any]])?.first)?["type"] as? String, "duration")
        XCTAssertEqual((detail["scenes"] as? [[String: Any]])?.last?["ownedByAutomation"] as? Bool, true)
        XCTAssertNil(detail["note"])

        let empty = AutomationAccess.describe(ResolvedAutomation(home: h, automation: h.automations[0]))
        XCTAssertNotNil(empty["note"])
    }

    // MARK: - Finding

    func testFind() throws {
        let one = home(automations: [FakeAutomation(name: "Wake", kind: .other("x")), FakeAutomation(name: "Night", kind: .other("x"))])
        XCTAssertEqual(try AutomationAccess.find(["name": " wake "], in: [one]).automation.name, "Wake")
        XCTAssertEqual(try AutomationAccess.find(["id": one.automations[1].id], in: [one]).automation.name, "Night")
        XCTAssertThrowsError(try AutomationAccess.find([:], in: [one]))
        XCTAssertThrowsError(try AutomationAccess.find(["name": "Nope"], in: [one])) { error in
            XCTAssertEqual((error as? AutomationError)?.fields["automations"] as? [String], ["Wake", "Night"])
        }
        let twin = home(automations: [FakeAutomation(name: "Wake", kind: .other("x")), FakeAutomation(name: "wake", kind: .other("x"))])
        XCTAssertThrowsError(try AutomationAccess.find(["name": "Wake"], in: [twin])) { error in
            XCTAssertTrue((error as? AutomationError)?.message.contains("2 automations") ?? false)
        }
    }

    // MARK: - Enabling

    func testSetEnabledReportsBeforeAndAfter() async throws {
        let h = home(automations: [FakeAutomation(name: "Wake", isEnabled: true, kind: .other("x"))])
        let off = try await AutomationAccess.setEnabled(false, for: try AutomationAccess.find(["name": "Wake"], in: [h]))
        XCTAssertEqual(off["previous"] as? Bool, true)
        XCTAssertEqual(off["enabled"] as? Bool, false)
        XCTAssertEqual(off["confirmed"] as? Bool, true)
        let again = try await AutomationAccess.setEnabled(false, for: try AutomationAccess.find(["name": "Wake"], in: [h]))
        XCTAssertEqual(again["changed"] as? Bool, false)
        h.refuses = true
        do {
            _ = try await AutomationAccess.setEnabled(true, for: try AutomationAccess.find(["name": "Wake"], in: [h]))
            XCTFail("expected an error")
        } catch { XCTAssertTrue(error is FakeAutomationHome.Refused) }
    }

    // MARK: - Creating

    func testCreateTimeAutomation() async throws {
        let h = home()
        let arguments: [String: Any] = ["name": "Wake up", "trigger": ["type": "time", "time": "06:45", "days": ["Mon", "friday", "mon"]],
                                        "scenes": ["morning"]]
        let dry = try await AutomationAccess.create(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["dryRun"] as? Bool, true)
        XCTAssertEqual(dry["trigger"] as? String, "When at 06:45, on Mon, Fri")
        XCTAssertTrue(h.created.isEmpty)

        let done = try await AutomationAccess.create(arguments, in: [h], dryRun: false)
        XCTAssertEqual(done["success"] as? Bool, true)
        XCTAssertEqual(done["enabled"] as? Bool, true)
        XCTAssertEqual(h.created.first?.weekdays, [2, 6])
        XCTAssertEqual(h.created.first?.scenes.map(\.name), ["Morning"])
        guard case .time(let hour, let minute)? = h.created.first?.trigger else { return XCTFail("expected a time trigger") }
        XCTAssertEqual([hour, minute], [6, 45])
    }

    func testCreateSunAndCharacteristicAutomations() async throws {
        let h = home()
        _ = try await AutomationAccess.create(["name": "Dusk", "trigger": ["type": "sunset", "offset_minutes": -30], "scenes": ["Evening"], "enabled": false],
                                              in: [h], dryRun: false)
        guard case .sun(let sun, let offset)? = h.created.last?.trigger else { return XCTFail("expected a sun trigger") }
        XCTAssertEqual(sun, .sunset)
        XCTAssertEqual(offset, -30)
        XCTAssertEqual(h.created.last?.enabled, false)

        let dry = try await AutomationAccess.create(["name": "Unlocked", "scenes": ["Evening"],
                                                     "trigger": ["type": "characteristic", "name": "Front Door", "characteristic": "LockCurrentState", "value": "unsecured"]],
                                                    in: [h], dryRun: true)
        XCTAssertEqual(dry["trigger"] as? String, "When Front Door LockCurrentState becomes unsecured")
        _ = try await AutomationAccess.create(["name": "Unlocked", "scenes": ["Evening"],
                                               "trigger": ["type": "characteristic", "name": "Front Door", "characteristic": "LockCurrentState", "value": 0]],
                                              in: [h], dryRun: false)
        guard case .characteristic(let characteristic, let value)? = h.created.last?.trigger else { return XCTFail("expected a characteristic trigger") }
        XCTAssertEqual(characteristic.id, lockCurrent.id)
        XCTAssertEqual(value as? Int, 0)
    }

    func testCreateSaysWhenItCouldNotBeEnabled() async throws {
        let h = home()
        h.canEnable = false
        let done = try await AutomationAccess.create(["name": "Dusk", "trigger": ["type": "sunset"], "scenes": ["Evening"]], in: [h], dryRun: false)
        XCTAssertEqual(done["enabled"] as? Bool, false)
        XCTAssertNotNil(done["note"])
    }

    func testCreateRefusals() async {
        let h = home(automations: [FakeAutomation(name: "Taken", kind: .other("x"))])
        let ok: [String: Any] = ["type": "time", "time": "07:00"]
        let cases: [([String: Any], String)] = [
            (["trigger": ok, "scenes": ["Evening"]], "name"),
            (["name": "taken", "trigger": ok, "scenes": ["Evening"]], "already exists"),
            (["name": "A", "scenes": ["Evening"]], "trigger"),
            (["name": "A", "trigger": ["type": "time", "time": "25:00"], "scenes": ["Evening"]], "HH:MM"),
            (["name": "A", "trigger": ["type": "time", "time": "07:00", "days": ["someday"]], "scenes": ["Evening"]], "not a day"),
            (["name": "A", "trigger": ["type": "presence"], "scenes": ["Evening"]], "cannot be created"),
            (["name": "A", "trigger": ["type": "sunrise", "offset_minutes": 9000], "scenes": ["Evening"]], "offset_minutes"),
            (["name": "A", "trigger": ok], "scene"),
            (["name": "A", "trigger": ok, "scenes": ["Nope"]], "Scene not found"),
            (["name": "A", "scenes": ["Evening"], "trigger": ["type": "characteristic", "name": "Lamp", "characteristic": "Brightness", "value": 50]], "does not report changes"),
            (["name": "A", "scenes": ["Evening"], "trigger": ["type": "characteristic", "name": "Front Door", "characteristic": "LockCurrentState", "value": 9]], "LockCurrentState"),
            (["name": "A", "scenes": ["Evening"], "trigger": ["type": "characteristic", "name": "Ghost", "characteristic": "PowerState", "value": true]], "not found")
        ]
        for (arguments, expected) in cases {
            do {
                _ = try await AutomationAccess.create(arguments, in: [h], dryRun: false)
                XCTFail("expected an error containing '\(expected)'")
            } catch let error as AutomationError {
                XCTAssertTrue(error.message.localizedCaseInsensitiveContains(expected), "\(error.message) vs \(expected)")
            } catch { XCTFail("\(error)") }
        }
        XCTAssertTrue(h.created.isEmpty)
    }

    func testDelete() async throws {
        let h = home(automations: [FakeAutomation(name: "Wake", kind: .other("x"))])
        let done = try await AutomationAccess.delete(try AutomationAccess.find(["name": "Wake"], in: [h]))
        XCTAssertEqual((done["deleted"] as? [String: Any])?["name"] as? String, "Wake")
        XCTAssertTrue(h.automations.isEmpty)
    }
}
