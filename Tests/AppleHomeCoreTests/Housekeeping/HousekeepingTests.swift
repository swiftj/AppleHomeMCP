import XCTest
@testable import AppleHomeCore

final class FakeZone: ZoneModel {
    let id = UUID().uuidString
    var name: String
    var rooms: [RoomModel]
    init(_ name: String, rooms: [FakeRoom] = []) { self.name = name; self.rooms = rooms }
}

final class FakeGroup: ServiceGroupModel {
    let id = UUID().uuidString
    var name: String
    var services: [ServiceModel]
    init(_ name: String, services: [FakeService] = []) { self.name = name; self.services = services }
}

final class FakeHousekeepingHome: HousekeepingHomeModel {
    struct Refused: Error {}

    let id = UUID().uuidString
    var name: String
    var isPrimary: Bool
    var rooms: [RoomModel]
    var accessories: [AccessoryModel]
    var defaultRoom: RoomModel = FakeRoom("Default Room")
    var zones: [ZoneModel]
    var groups: [ServiceGroupModel]
    var log: [String] = []
    var refuses = false

    init(_ name: String = "Home", isPrimary: Bool = true, rooms: [FakeRoom] = [], accessories: [FakeAccessory] = [],
         zones: [FakeZone] = [], groups: [FakeGroup] = []) {
        self.name = name
        self.isPrimary = isPrimary
        self.rooms = rooms
        self.accessories = accessories
        self.zones = zones
        self.groups = groups
    }

    private func note(_ entry: String) throws {
        if refuses { throw Refused() }
        log.append(entry)
    }

    func rename(accessory: AccessoryModel, to name: String) async throws { try note("rename accessory \(accessory.name) \(name)"); (accessory as! FakeAccessory).name = name }
    func rename(service: ServiceModel, to name: String) async throws { try note("rename service \(service.name) \(name)"); (service as! FakeService).name = name }
    func move(_ accessory: AccessoryModel, to room: RoomModel) async throws { try note("move \(accessory.name) \(room.name)"); (accessory as! FakeAccessory).room = room }

    func addRoom(named name: String) async throws -> RoomModel { try note("add room \(name)"); let room = FakeRoom(name); rooms.append(room); return room }
    func rename(room: RoomModel, to name: String) async throws { try note("rename room \(room.name) \(name)"); (room as! FakeRoom).name = name }
    func remove(room: RoomModel) async throws { try note("remove room \(room.name)"); rooms.removeAll { $0.id == room.id } }

    func addZone(named name: String) async throws -> ZoneModel { try note("add zone \(name)"); let zone = FakeZone(name); zones.append(zone); return zone }
    func rename(zone: ZoneModel, to name: String) async throws { try note("rename zone \(zone.name) \(name)"); (zone as! FakeZone).name = name }
    func remove(zone: ZoneModel) async throws { try note("remove zone \(zone.name)"); zones.removeAll { $0.id == zone.id } }
    func add(room: RoomModel, to zone: ZoneModel) async throws { try note("zone \(zone.name) + \(room.name)"); (zone as! FakeZone).rooms.append(room) }
    func remove(room: RoomModel, from zone: ZoneModel) async throws { try note("zone \(zone.name) - \(room.name)"); (zone as! FakeZone).rooms.removeAll { $0.id == room.id } }

    func addGroup(named name: String) async throws -> ServiceGroupModel { try note("add group \(name)"); let group = FakeGroup(name); groups.append(group); return group }
    func rename(group: ServiceGroupModel, to name: String) async throws { try note("rename group \(group.name) \(name)"); (group as! FakeGroup).name = name }
    func remove(group: ServiceGroupModel) async throws { try note("remove group \(group.name)"); groups.removeAll { $0.id == group.id } }
    func add(service: ServiceModel, to group: ServiceGroupModel) async throws { try note("group \(group.name) + \(service.name)"); (group as! FakeGroup).services.append(service) }
    func remove(service: ServiceModel, from group: ServiceGroupModel) async throws { try note("group \(group.name) - \(service.name)"); (group as! FakeGroup).services.removeAll { $0.id == service.id } }
}

@MainActor
final class HousekeepingTests: XCTestCase {
    private let office = FakeRoom("Office"), den = FakeRoom("Den"), attic = FakeRoom("Attic")
    private lazy var lampLight = FakeService.lightbulb("Lamp", isPrimary: true)
    private lazy var comboLight = FakeService.lightbulb("Combo Light")
    private lazy var comboFan = FakeService.fan("Combo Fan")
    private lazy var lamp = FakeAccessory("Lamp", room: office, services: [.info(), lampLight])
    private lazy var combo = FakeAccessory("Combo", room: office, services: [.info(), comboLight, comboFan])
    private lazy var upstairs = FakeZone("Upstairs", rooms: [office])
    private lazy var lights = FakeGroup("Lights", services: [lampLight])
    private lazy var home = FakeHousekeepingHome(rooms: [office, den, attic], accessories: [lamp, combo], zones: [upstairs], groups: [lights])

    private func message(_ body: () throws -> HousekeepingPlan) -> String {
        do { _ = try body(); return "no error" } catch let error as HousekeepingError { return error.message
        } catch let error as AddressingError { return error.message } catch { return "\(error)" }
    }

    // MARK: - Devices

    func testRenameAccessoryAndService() async throws {
        let plan = try Housekeeping.planRename(["name": "Lamp", "new_name": " Desk Lamp "], in: [home])
        XCTAssertEqual(plan.detail, "rename accessory 'Lamp' -> 'Desk Lamp' and its 1 service of the same name")
        XCTAssertEqual(plan.preview["previousName"] as? String, "Lamp")
        XCTAssertTrue(home.log.isEmpty)
        let done = try await plan.apply()
        XCTAssertEqual(done["success"] as? Bool, true)
        XCTAssertEqual(lamp.name, "Desk Lamp")
        // The service named like the accessory follows it; the information service does not.
        XCTAssertEqual(lampLight.name, "Desk Lamp")
        XCTAssertEqual((plan.preview["servicesRenamed"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(home.log, ["rename accessory Lamp Desk Lamp", "rename service Lamp Desk Lamp"])
        // Services with their own names are left alone, and a leftover service name is caught up.
        let keeps = try Housekeeping.planRename(["name": "Combo", "new_name": "Combo"], in: [home])
        XCTAssertNil(keeps.preview["servicesRenamed"])
        lampLight.name = "desk lamp"
        let catchUp = try Housekeeping.planRename(["id": lamp.id, "new_name": "Desk Lamp"], in: [home])
        XCTAssertEqual(catchUp.preview["changed"] as? Bool, true)
        _ = try await catchUp.apply()
        XCTAssertEqual(lampLight.name, "Desk Lamp")

        let service = try Housekeeping.planRename(["id": combo.id, "service": "Fan", "new_name": "Ceiling Fan"], in: [home])
        XCTAssertEqual(service.preview["kind"] as? String, "service")
        XCTAssertEqual(service.preview["accessory"] as? String, "Combo")
        _ = try await service.apply()
        XCTAssertEqual(comboFan.name, "Ceiling Fan")

        let byServiceID = try Housekeeping.planRename(["id": comboLight.id, "new_name": "Glow"], in: [home])
        XCTAssertEqual(byServiceID.preview["previousName"] as? String, "Combo Light")

        let same = try Housekeeping.planRename(["id": lamp.id, "new_name": "Desk Lamp"], in: [home])
        let count = home.log.count
        let unchanged = try await same.apply()
        XCTAssertEqual(unchanged["changed"] as? Bool, false)
        XCTAssertEqual(home.log.count, count)
    }

    func testRenameRefusals() {
        XCTAssertTrue(message { try Housekeeping.planRename(["name": "Lamp"], in: [home]) }.contains("new_name"))
        XCTAssertTrue(message { try Housekeeping.planRename(["name": "Ghost", "new_name": "X"], in: [home]) }.contains("not found"))
        XCTAssertTrue(message { try Housekeeping.planRename(["name": "Combo", "service": "Nope", "new_name": "X"], in: [home]) }.contains("Nope"))
    }

    func testMove() async throws {
        let plan = try Housekeeping.planMove(["name": "Lamp", "to_room": "den"], in: [home])
        XCTAssertEqual(plan.detail, "move from room 'Office' -> 'Den'")
        _ = try await plan.apply()
        XCTAssertEqual(lamp.room?.name, "Den")
        let stay = try Housekeeping.planMove(["name": "Lamp", "to_room": "Den"], in: [home])
        XCTAssertEqual(stay.preview["changed"] as? Bool, false)
        _ = try await stay.apply()
        XCTAssertEqual(home.log, ["move Lamp Den"])
        let away = try Housekeeping.planMove(["name": "Lamp", "to_room": "default"], in: [home])
        XCTAssertEqual(away.preview["room"] as? String, "Default Room")
        XCTAssertTrue(message { try Housekeeping.planMove(["name": "Lamp", "to_room": "Cellar"], in: [home]) }.contains("Room not found"))
        XCTAssertTrue(message { try Housekeeping.planMove(["name": "Lamp"], in: [home]) }.contains("to_room"))
    }

    // MARK: - Rooms

    func testRoomCreateRenameDelete() async throws {
        let created = try await Housekeeping.planRoom(["action": "create", "name": "Cellar"], in: [home]).apply()
        XCTAssertNotNil(created["id"])
        XCTAssertEqual(home.rooms.count, 4)
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "create", "name": "office"], in: [home]) }.contains("already exists"))

        _ = try await Housekeeping.planRoom(["action": "rename", "name": "Den", "new_name": "Snug"], in: [home]).apply()
        XCTAssertEqual(den.name, "Snug")
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "rename", "name": "Snug", "new_name": "Office"], in: [home]) }.contains("already exists"))
        // Changing only the case of a room's own name is allowed.
        XCTAssertEqual(try Housekeeping.planRoom(["action": "rename", "name": "Snug", "new_name": "SNUG"], in: [home]).preview["changed"] as? Bool, true)

        let delete = try Housekeeping.planRoom(["action": "delete", "name": "Office"], in: [home])
        XCTAssertEqual(delete.preview["accessoriesMoved"] as? Int, 2)
        XCTAssertEqual(delete.preview["accessories"] as? [String], ["Lamp", "Combo"])
        XCTAssertEqual(delete.preview["movedTo"] as? String, "Default Room")
        XCTAssertEqual(delete.preview["removedFromZones"] as? [String], ["Upstairs"])
        XCTAssertNotNil(delete.preview["note"])
        XCTAssertTrue(delete.detail.contains("Lamp, Combo"))
        // No dry run is demanded first: the plan applies directly.
        _ = try await delete.apply()
        XCTAssertFalse(home.rooms.contains { $0.name == "Office" })

        let empty = try Housekeeping.planRoom(["action": "delete", "id": attic.id], in: [home])
        XCTAssertEqual(empty.preview["accessoriesMoved"] as? Int, 0)
        XCTAssertNil(empty.preview["note"])
    }

    func testRoomRefusals() {
        XCTAssertTrue(message { try Housekeeping.planRoom(["name": "X"], in: [home]) }.contains("Missing 'action'"))
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "paint", "name": "X"], in: [home]) }.contains("Unknown action"))
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "delete"], in: [home]) }.contains("Missing room"))
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "delete", "name": "Cellar"], in: [home]) }.contains("Room not found"))
        let other = FakeHousekeepingHome("Cabin", isPrimary: false, rooms: [FakeRoom("Office")])
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "delete", "name": "Office"], in: [self.home, other]) }.contains("2 rooms"))
        XCTAssertEqual(try? Housekeeping.planRoom(["action": "delete", "name": "Office", "home": "Cabin"], in: [home, other]).preview["home"] as? String, "Cabin")
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "create", "name": "X", "home": "Nowhere"], in: [self.home]) }.contains("Home not found"))
        let a = FakeHousekeepingHome("A", isPrimary: false), b = FakeHousekeepingHome("B", isPrimary: false)
        XCTAssertTrue(message { try Housekeeping.planRoom(["action": "create", "name": "X"], in: [a, b]) }.contains("give 'home'"))
    }

    // MARK: - Zones

    func testZones() async throws {
        let listed = Housekeeping.listZones([home])[0]["zones"] as? [[String: Any]]
        XCTAssertEqual(listed?.first?["rooms"] as? [String], ["Office"])

        let created = try await Housekeeping.planZone(["action": "create", "name": "Downstairs", "rooms": ["Den", attic.id]], in: [home]).apply()
        XCTAssertEqual(created["rooms"] as? [String], ["Den", "Attic"])
        XCTAssertEqual(home.log, ["add zone Downstairs", "zone Downstairs + Den", "zone Downstairs + Attic"])

        let add = try Housekeeping.planZone(["action": "add_rooms", "name": "Upstairs", "rooms": ["Office", "Den"]], in: [home])
        XCTAssertEqual(add.preview["added"] as? [String], ["Den"])
        XCTAssertEqual(add.preview["rooms"] as? [String], ["Office", "Den"])
        _ = try await add.apply()
        let remove = try await Housekeeping.planZone(["action": "remove_rooms", "id": upstairs.id, "rooms": ["Office", "Attic"]], in: [home]).apply()
        XCTAssertEqual(remove["removed"] as? [String], ["Office"])
        XCTAssertEqual(upstairs.rooms.map(\.name), ["Den"])

        _ = try await Housekeeping.planZone(["action": "rename", "name": "Upstairs", "new_name": "Top"], in: [home]).apply()
        XCTAssertEqual(upstairs.name, "Top")
        let delete = try Housekeeping.planZone(["action": "delete", "name": "Top"], in: [home])
        XCTAssertTrue(delete.detail.contains("Den"))
        _ = try await delete.apply()
        XCTAssertEqual(home.zones.map(\.name), ["Downstairs"])

        XCTAssertTrue(message { try Housekeeping.planZone(["action": "add_rooms", "name": "Downstairs"], in: [self.home]) }.contains("at least one room"))
        XCTAssertTrue(message { try Housekeeping.planZone(["action": "add_rooms", "name": "Downstairs", "rooms": ["Cellar"]], in: [self.home]) }.contains("Room not found"))
        XCTAssertTrue(message { try Housekeeping.planZone(["action": "create", "name": "downstairs"], in: [self.home]) }.contains("already exists"))
        XCTAssertTrue(message { try Housekeeping.planZone(["action": "delete", "name": "Nope"], in: [self.home]) }.contains("Zone not found"))
    }

    // MARK: - Groups

    func testGroups() async throws {
        let listed = (Housekeeping.listGroups([home])[0]["groups"] as? [[String: Any]])?.first
        let first = (listed?["services"] as? [[String: Any]])?.first
        XCTAssertEqual(first?["accessory"] as? String, "Lamp")
        XCTAssertEqual(first?["type"] as? String, "Lightbulb")
        XCTAssertEqual(first?["room"] as? String, "Office")

        let created = try await Housekeeping.planGroup(["action": "create", "name": "Fans", "services": [["name": "Combo", "service": "Combo Fan"]]], in: [home]).apply()
        XCTAssertNotNil(created["id"])
        XCTAssertEqual(home.log, ["add group Fans", "group Fans + Combo Fan"])

        let add = try Housekeeping.planGroup(["action": "add_services", "name": "Lights",
                                              "services": [["name": "Lamp"], ["id": comboLight.id]]], in: [home])
        XCTAssertEqual((add.preview["added"] as? [[String: Any]])?.map { $0["name"] as? String }, ["Combo Light"])
        XCTAssertEqual(add.preview["serviceCount"] as? Int, 2)
        XCTAssertTrue(add.detail.contains(comboLight.id))
        _ = try await add.apply()
        _ = try await Housekeeping.planGroup(["action": "remove_services", "name": "Lights", "services": [["name": "Lamp"]]], in: [home]).apply()
        XCTAssertEqual(lights.services.map(\.name), ["Combo Light"])

        _ = try await Housekeeping.planGroup(["action": "rename", "id": lights.id, "new_name": "Glow"], in: [home]).apply()
        XCTAssertEqual(lights.name, "Glow")
        _ = try await Housekeeping.planGroup(["action": "delete", "name": "Glow"], in: [home]).apply()
        XCTAssertEqual(home.groups.map(\.name), ["Fans"])

        // An accessory with two services must say which.
        XCTAssertTrue(message { try Housekeeping.planGroup(["action": "add_services", "name": "Fans", "services": [["name": "Combo"]]], in: [self.home]) }.contains("Combo"))
        XCTAssertTrue(message { try Housekeeping.planGroup(["action": "add_services", "name": "Fans"], in: [self.home]) }.contains("at least one service"))
        XCTAssertTrue(message { try Housekeeping.planGroup(["action": "add_services", "name": "Fans", "services": ["Lamp"]], in: [self.home]) }.contains("list of objects"))
    }

    func testHomeKitFailureSurfaces() async {
        let plan = try? Housekeeping.planRoom(["action": "create", "name": "Cellar"], in: [home])
        home.refuses = true
        do { _ = try await plan?.apply(); XCTFail("expected an error") } catch { XCTAssertTrue(error is FakeHousekeepingHome.Refused) }
    }
}
