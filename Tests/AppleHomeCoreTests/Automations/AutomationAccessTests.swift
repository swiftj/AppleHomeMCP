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
    var refusesDelete = false
    var refusesRename = false
    var writes: [(scene: String, value: Any)] = []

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

    private func change(_ automation: AutomationModel, _ body: (inout FakeAutomation) -> Void) throws {
        if refuses { throw Refused() }
        automations = automations.map { item in
            guard item.id == automation.id, var fake = item as? FakeAutomation else { return item }
            body(&fake)
            return fake
        }
    }

    private func changeEvent(_ automation: AutomationModel,
                             _ body: (inout [AutomationEvent], inout String?, inout [Int]) -> Void) throws {
        try change(automation) { fake in
            guard case .event(let events, var endEvents, var conditions, var weekdays, let once) = fake.kind else { return }
            body(&endEvents, &conditions, &weekdays)
            fake.kind = .event(events: events, endEvents: endEvents, conditions: conditions, weekdays: weekdays, once: once)
        }
    }

    func rename(_ automation: AutomationModel, to name: String) async throws {
        if refusesRename { throw Refused() }
        try change(automation) { $0.name = name }
    }

    func setTrigger(_ trigger: AutomationTriggerSpec, for automation: AutomationModel) async throws {
        let event = AutomationAccess.event(for: trigger, home: self)
        try change(automation) { fake in
            guard case .event(_, let endEvents, let conditions, let weekdays, let once) = fake.kind else { return }
            fake.kind = .event(events: [event], endEvents: endEvents, conditions: conditions, weekdays: weekdays, once: once)
        }
    }

    func setEndDuration(_ seconds: Double?, for automation: AutomationModel) async throws {
        try changeEvent(automation) { endEvents, _, _ in
            endEvents = endEvents.filter { if case .duration = $0 { return false } else { return true } }
            if let seconds { endEvents.append(.duration(seconds: seconds)) }
        }
    }

    func setWeekdays(_ weekdays: [Int], for automation: AutomationModel) async throws {
        try changeEvent(automation) { _, _, days in days = weekdays }
    }

    func setCondition(_ condition: AutomationCondition?, for automation: AutomationModel) async throws {
        try changeEvent(automation) { _, conditions, _ in conditions = condition?.text }
    }

    func addScene(_ scene: SceneModel, to automation: AutomationModel) async throws { try change(automation) { $0.scenes.append(scene) } }

    func removeScene(_ scene: SceneModel, from automation: AutomationModel) async throws {
        try change(automation) { fake in fake.scenes.removeAll { $0.id == scene.id } }
    }

    func createAutomation(_ spec: AutomationSpec) async throws -> AutomationModel {
        if refuses { throw Refused() }
        created.append(spec)
        let automation = FakeAutomation(name: spec.name, isEnabled: spec.enabled && canEnable,
                                        kind: .event(events: [AutomationAccess.event(for: spec.trigger, home: self)],
                                                     endEvents: spec.endAfterSeconds.map { [.duration(seconds: $0)] } ?? [],
                                                     conditions: spec.condition?.text, weekdays: spec.weekdays, once: false),
                                        scenes: spec.scenes)
        automations.append(automation)
        return automation
    }

    func deleteAutomation(_ automation: AutomationModel) async throws {
        if refuses || refusesDelete { throw Refused() }
        automations.removeAll { $0.id == automation.id }
    }

    // Scene editing is not what these tests are about.
    func execute(_ scene: SceneModel) async throws {}
    func createScene(named name: String) async throws -> SceneModel {
        let scene = FakeScene(name)
        scenes.append(scene)
        return scene
    }
    func deleteScene(_ scene: SceneModel) async throws { scenes.removeAll { $0.id == scene.id } }
    func rename(_ scene: SceneModel, to name: String) async throws {}
    func addWrite(of value: Any, to characteristic: CharacteristicModel, in scene: SceneModel) async throws {
        writes.append((scene.name, value))
    }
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

    // MARK: - Updating

    func testUpdate() async throws {
        let h = home()
        h.automations = [
            FakeAutomation(name: "Porch", kind: .event(events: [.time(hour: 7, minute: 0)], endEvents: [.duration(seconds: 120)],
                                                       conditions: nil, weekdays: [1, 2, 3, 4, 5, 6, 7], once: false),
                           scenes: [h.scenes[0]]),
            FakeAutomation(name: "Other", kind: .timer(fireDate: Date(), recurrence: nil))
        ]
        let arguments: [String: Any] = ["name": "Porch", "new_name": "Porch Light", "end_after_seconds": 180, "days": ["sat", "sun"],
                                        "condition": "night", "add_scenes": ["Morning", "Evening"], "remove_scenes": ["Evening"]]
        let expected = ["rename 'Porch' -> 'Porch Light'", "end after 120s -> 180s", "days every day -> sun,sat",
                        "conditions none -> only between sunset and sunrise", "add scenes: Morning", "remove scenes: Evening"]
        let dry = try await AutomationAccess.update(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["changes"] as? [String], expected)
        XCTAssertEqual(try AutomationAccess.planChanges(arguments, in: [h]), expected)
        XCTAssertEqual(dry["previousEndAfterSeconds"] as? Double, 120)
        XCTAssertEqual(h.automations[0].name, "Porch")

        let done = try await AutomationAccess.update(arguments, in: [h], dryRun: false)
        XCTAssertEqual(done["success"] as? Bool, true)
        XCTAssertEqual(done["scenes"] as? [String], ["Morning"])
        let now = h.automations[0]
        XCTAssertEqual(now.name, "Porch Light")
        XCTAssertEqual(AutomationAccess.endDuration(now), 180)
        guard case .event(_, _, let conditions, let weekdays, _) = now.kind else { return XCTFail("expected an event automation") }
        XCTAssertEqual(conditions, "only between sunset and sunrise")
        XCTAssertEqual(weekdays, [1, 7])

        let same = try await AutomationAccess.update(["name": "Porch Light", "end_after_seconds": 180, "days": ["sun", "sat"]], in: [h], dryRun: false)
        XCTAssertEqual(same["changed"] as? Bool, false)
        let cleared = try await AutomationAccess.update(["name": "Porch Light", "end_after_seconds": 0, "condition": "none", "days": [String]()],
                                                        in: [h], dryRun: false)
        XCTAssertEqual(cleared["changes"] as? [String], ["end after 180s -> none", "days sun,sat -> every day",
                                                         "conditions only between sunset and sunrise -> none"])
        XCTAssertNil(AutomationAccess.endDuration(h.automations[0]))

        let cases: [([String: Any], String)] = [
            (["name": "Porch Light"], "nothing to change"),
            (["name": "Porch Light", "end_after_seconds": "soon"], "number of seconds"),
            (["name": "Porch Light", "end_after_seconds": -5], "number of seconds"),
            (["name": "Other", "end_after_seconds": 60], "timer"),
            (["name": "Other", "condition": "night"], "timer"),
            (["name": "Porch Light", "new_name": "other"], "already exists"),
            (["name": "Porch Light", "condition": "sometimes"], "expected night, day"),
            (["name": "Porch Light", "condition": ["after": "25:00"]], "HH:MM"),
            (["name": "Porch Light", "condition": ["after": "sunset", "before": "sunset"]], "the same"),
            (["name": "Porch Light", "add_scenes": ["Nope"]], "Scene not found"),
            (["name": "Porch Light", "remove_scenes": ["Evening"]], "Scene not found")
        ]
        for (arguments, expected) in cases {
            do {
                _ = try await AutomationAccess.update(arguments, in: [h], dryRun: false)
                XCTFail("expected an error containing '\(expected)'")
            } catch let error as AutomationError {
                XCTAssertTrue(error.message.localizedCaseInsensitiveContains(expected), "\(error.message) vs \(expected)")
            } catch { XCTFail("\(error)") }
        }
    }

    func testUpdateTriggerInPlace() async throws {
        let h = home()
        h.automations = [
            FakeAutomation(name: "Porch", kind: .event(events: [.time(hour: 7, minute: 0)], endEvents: [], conditions: nil, weekdays: [], once: false),
                           scenes: [h.scenes[0]]),
            FakeAutomation(name: "Timer", kind: .timer(fireDate: Date(), recurrence: nil), scenes: [h.scenes[0]])
        ]
        let arguments: [String: Any] = ["name": "Porch", "trigger": ["type": "presence", "event": "last_leaves", "days": ["mon"]]]
        let dry = try await AutomationAccess.update(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["changes"] as? [String], ["trigger 'When at 07:00' -> 'When the last person leaves home (anyone in the home)'",
                                                     "days every day -> mon"])
        let done = try await AutomationAccess.update(arguments, in: [h], dryRun: false)
        XCTAssertEqual(done["trigger"] as? String, "When the last person leaves home (anyone in the home), on Mon")
        XCTAssertEqual(done["id"] as? String, h.automations[0].id)
        XCTAssertNil(done["previousId"])
        do {
            _ = try await AutomationAccess.update(["name": "Timer", "trigger": ["type": "sunset"]], in: [h], dryRun: true)
            XCTFail("expected an error")
        } catch let error as AutomationError { XCTAssertTrue(error.message.contains("recreate: true"), error.message) }
    }

    func testRecreate() async throws {
        let h = home()
        let lamp = h.accessories[1] as! FakeAccessory
        let power = lamp.services[0].characteristics[0] as! FakeCharacteristic
        let owned = FakeScene("x", kind: .triggerOwned, actions: [.write(power, to: true, service: nil, accessory: lamp)])
        let original = FakeAutomation(name: "Porch", kind: .event(events: [.characteristic(watched(h), value: 0)],
                                                                  endEvents: [.duration(seconds: 120)], conditions: nil, weekdays: [2], once: false),
                                      scenes: [owned, h.scenes[0]])
        h.automations = [original, FakeAutomation(name: "Timer", kind: .timer(fireDate: Date(), recurrence: nil), scenes: [h.scenes[1]])]
        let arguments: [String: Any] = ["name": "Porch", "recreate": true, "condition": "night", "end_after_seconds": 180]
        let dry = try await AutomationAccess.update(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["createdScenes"] as? [String], ["Porch"])
        XCTAssertEqual((dry["changes"] as? [String])?.suffix(2).first, "copy its own 1 action into new scene 'Porch'")
        XCTAssertEqual(h.automations.count, 2)

        let done = try await AutomationAccess.update(arguments, in: [h], dryRun: false)
        XCTAssertEqual(done["previousId"] as? String, original.id)
        XCTAssertNotEqual(done["id"] as? String, original.id)
        XCTAssertEqual(done["enabled"] as? Bool, true)
        XCTAssertEqual(done["scenes"] as? [String], ["Evening", "Porch"])
        XCTAssertEqual(h.automations.map(\.name).sorted(), ["Porch", "Timer"])
        let spec = try XCTUnwrap(h.created.last)
        XCTAssertEqual(spec.name, "Porch (replacement)")
        XCTAssertFalse(spec.enabled)
        XCTAssertEqual(spec.weekdays, [2])
        XCTAssertEqual(spec.condition, .night)
        XCTAssertEqual(spec.endAfterSeconds, 180)
        guard case .characteristic(_, let value) = spec.trigger else { return XCTFail("expected the same trigger") }
        XCTAssertEqual(value as? Int, 0)
        XCTAssertEqual(h.writes.map(\.scene), ["Porch"])

        // A timer becomes an event automation when a trigger is given.
        let timer = try await AutomationAccess.update(["name": "Timer", "recreate": true, "trigger": ["type": "time", "time": "06:30"]], in: [h], dryRun: false)
        XCTAssertEqual(timer["trigger"] as? String, "When at 06:30")

        // Existing conditions cannot be copied, nor a trigger HomeKit only describes.
        let cases: [([String: Any], String)] = [
            (["name": "Porch", "recreate": true], "cannot be copied; give 'condition'"),
            (["name": "Away", "recreate": true], "give 'trigger'"),
            (["name": "Media", "recreate": true], "not a device value")
        ]
        h.automations.append(FakeAutomation(name: "Away", kind: .event(events: [.presence("x")], endEvents: [], conditions: nil, weekdays: [], once: false),
                                            scenes: [h.scenes[0]]))
        h.automations.append(FakeAutomation(name: "Media", kind: .event(events: [.time(hour: 1, minute: 0)], endEvents: [], conditions: nil, weekdays: [], once: false),
                                            scenes: [FakeScene("y", kind: .triggerOwned, actions: [.opaque()])]))
        for (arguments, expected) in cases {
            do {
                _ = try await AutomationAccess.update(arguments, in: [h], dryRun: true)
                XCTFail("expected an error containing '\(expected)'")
            } catch let error as AutomationError { XCTAssertTrue(error.message.contains(expected), "\(error.message) vs \(expected)") }
        }
    }

    func testRecreateUndoesItselfWhenTheOriginalCannotBeDeleted() async throws {
        let h = home()
        let lamp = h.accessories[1] as! FakeAccessory
        let power = lamp.services[0].characteristics[0] as! FakeCharacteristic
        let owned = FakeScene("x", kind: .triggerOwned, actions: [.write(power, to: true, service: nil, accessory: lamp)])
        h.automations = [FakeAutomation(name: "Porch", kind: .event(events: [.time(hour: 7, minute: 0)], endEvents: [], conditions: nil, weekdays: [], once: false),
                                        scenes: [owned])]
        let before = h.scenes.count
        h.refusesDelete = true
        do {
            _ = try await AutomationAccess.update(["name": "Porch", "recreate": true], in: [h], dryRun: false)
            XCTFail("expected an error")
        } catch { XCTAssertTrue(error is FakeAutomationHome.Refused) }
        XCTAssertEqual(h.automations.map(\.name), ["Porch", "Porch (replacement)"], "the fake refuses every delete, so the replacement stays here")
        XCTAssertEqual(h.scenes.count, before)

        // Renaming fails after the original is gone: the error says where the replacement is.
        h.automations.removeLast()
        h.refusesDelete = false
        h.refusesRename = true
        do {
            _ = try await AutomationAccess.update(["name": "Porch", "recreate": true], in: [h], dryRun: false)
            XCTFail("expected an error")
        } catch let error as AutomationError {
            XCTAssertTrue(error.message.contains("Porch (replacement)"), error.message)
            XCTAssertEqual(error.fields["id"] as? String, h.automations.first?.id)
        }
        XCTAssertEqual(h.automations.map(\.name), ["Porch (replacement)"])
    }

    func testPresenceTriggerAndValueConditions() async throws {
        let h = home()
        let arguments: [String: Any] = [
            "name": "Lock up", "scenes": ["Evening"], "trigger": ["type": "presence", "event": "last_leaves", "who": "anyone"],
            "condition": ["time": "night", "devices": [
                ["name": "Front Door", "characteristic": "LockCurrentState", "value": "unsecured"],
                ["name": "Lamp", "characteristic": "Brightness", "comparison": ">=", "value": 50]
            ]]
        ]
        let dry = try await AutomationAccess.create(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["trigger"] as? String, "When the last person leaves home (anyone in the home)")
        XCTAssertEqual(dry["condition"] as? String,
                       "only between sunset and sunrise, when Front Door LockCurrentState is unsecured and Lamp Brightness is at least 50")
        _ = try await AutomationAccess.create(arguments, in: [h], dryRun: false)
        let spec = try XCTUnwrap(h.created.last)
        guard case .presence(.lastLeaves, .anyone) = spec.trigger else { return XCTFail("expected a presence trigger") }
        XCTAssertEqual(spec.condition?.values.map(\.comparison), [.equals, .greaterOrEqual])
        XCTAssertEqual(spec.condition?.values.first?.value as? Int, 0)

        let cases: [([String: Any], [String: Any]?, String)] = [
            (["type": "presence"], nil, "first_arrives"),
            (["type": "presence", "event": "arrives", "who": "bob"], nil, "anyone"),
            (["type": "sunset"], ["devices": [["name": "Front Door", "characteristic": "LockCurrentState", "comparison": "about", "value": "unsecured"]]], "not a comparison"),
            (["type": "sunset"], ["devices": [["name": "Lamp", "characteristic": "On", "comparison": "less_than", "value": true]]], "needs a number"),
            (["type": "sunset"], ["devices": [["name": "Nope", "characteristic": "On", "value": true]]], "Nope"),
            (["type": "sunset"], ["devices": [["name": "Lamp", "characteristic": "On"]]], "give the 'value'"),
            (["type": "sunset"], ["time": "night", "after": "sunset"], "not both"),
            (["type": "sunset"], [String: Any](), "give 'after'")
        ]
        for (trigger, condition, expected) in cases {
            var arguments: [String: Any] = ["name": "X", "scenes": ["Evening"], "trigger": trigger]
            if let condition { arguments["condition"] = condition }
            do {
                _ = try await AutomationAccess.create(arguments, in: [h], dryRun: true)
                XCTFail("expected an error containing '\(expected)'")
            } catch let error as AutomationError { XCTAssertTrue(error.message.contains(expected), "\(error.message) vs \(expected)") }
        }
    }

    func testConditions() throws {
        XCTAssertEqual(try AutomationAccess.condition([:]), .absent)
        XCTAssertEqual(try AutomationAccess.condition(["condition": "None"]), .remove)
        XCTAssertEqual(try AutomationAccess.condition(["condition": " Night "]), .set(.night))
        XCTAssertTrue(AutomationCondition.night.wrapsMidnight)
        XCTAssertFalse(AutomationCondition.day.wrapsMidnight)
        guard case .set(let late) = try AutomationAccess.condition(["condition": ["after": "22:30", "before": "06:00"]]) else { return XCTFail("expected a condition") }
        XCTAssertTrue(late.wrapsMidnight)
        XCTAssertEqual(late.text, "only between 22:30 and 06:00")
        guard case .set(let evening) = try AutomationAccess.condition(["condition": ["after": "sunset", "before": "23:00"]]) else { return XCTFail("expected a condition") }
        XCTAssertFalse(evening.wrapsMidnight)
        guard case .set(let open) = try AutomationAccess.condition(["condition": ["after": "sunset"]]) else { return XCTFail("expected a condition") }
        XCTAssertEqual(open.text, "only after sunset")
        XCTAssertFalse(open.wrapsMidnight)
    }

    func testCreateWithConditionAndEnd() async throws {
        let h = home()
        let arguments: [String: Any] = ["name": "Porch", "scenes": ["Evening"], "condition": "night", "end_after_seconds": 180,
                                        "trigger": ["type": "characteristic", "name": "Front Door", "characteristic": "LockCurrentState", "value": 0]]
        let dry = try await AutomationAccess.create(arguments, in: [h], dryRun: true)
        XCTAssertEqual(dry["condition"] as? String, "only between sunset and sunrise")
        XCTAssertEqual(dry["endAfterSeconds"] as? Double, 180)
        _ = try await AutomationAccess.create(arguments, in: [h], dryRun: false)
        XCTAssertEqual(h.created.last?.condition, .night)
        XCTAssertEqual(h.created.last?.endAfterSeconds, 180)
        _ = try await AutomationAccess.create(["name": "Plain", "scenes": ["Evening"], "trigger": ["type": "sunset"], "end_after_seconds": 0], in: [h], dryRun: false)
        XCTAssertNil(h.created.last?.condition)
        XCTAssertNil(h.created.last?.endAfterSeconds)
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
            (["name": "A", "trigger": ["type": "location"], "scenes": ["Evening"]], "cannot be created"),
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
