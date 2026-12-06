import XCTest
@testable import AppleHomeCore

final class DeviceResolverTests: XCTestCase {
    // Two homes. "Lamp" exists in two rooms of the main home; "Heater" exists once in each home.
    let office = FakeRoom("Office")
    let bedroom = FakeRoom("Bedroom")
    let cabinLounge = FakeRoom("Lounge")

    lazy var officeLamp = FakeAccessory("Lamp", room: office, services: [.info(), .lightbulb()])
    lazy var bedroomLamp = FakeAccessory("Lamp", room: bedroom, services: [.lightbulb()])
    lazy var desk = FakeAccessory("Desk Light", room: office, services: [.lightbulb()])
    lazy var heater = FakeAccessory("Heater", room: office)
    lazy var cabinHeater = FakeAccessory("Heater", room: cabinLounge)
    /// Sits in the default room, which `rooms` does not list.
    lazy var hub = FakeAccessory("Hub", room: FakeRoom("Default Room"))

    lazy var main = FakeHome("Main", rooms: [office, bedroom],
                             accessories: [officeLamp, bedroomLamp, desk, heater, hub])
    lazy var cabin = FakeHome("Cabin", isPrimary: false, rooms: [cabinLounge], accessories: [cabinHeater])
    lazy var resolver = DeviceResolver(homes: [main, cabin])

    private func resolve(_ arguments: [String: Any]) throws -> ResolvedDevice {
        try resolver.resolve(DeviceSelector(arguments: arguments))
    }

    private func assertThrows(_ arguments: [String: Any], _ expected: AddressingError,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try resolve(arguments), file: file, line: line) { error in
            XCTAssertEqual(error as? AddressingError, expected, file: file, line: line)
        }
    }

    // MARK: - By id

    func testResolvesByAccessoryIDInAnyCase() throws {
        for id in [desk.id, desk.id.lowercased(), desk.id.uppercased()] {
            let device = try resolve(["id": id])
            XCTAssertEqual(device.accessory.id, desk.id)
            XCTAssertEqual(device.home.name, "Main")
            XCTAssertEqual(device.room?.name, "Office")
            XCTAssertNil(device.service)
        }
    }

    func testResolvesByServiceIDToAccessoryAndService() throws {
        let light = officeLamp.services[1]
        let device = try resolve(["id": light.id.lowercased()])
        XCTAssertEqual(device.accessory.id, officeLamp.id)
        XCTAssertEqual(device.service?.id, light.id)
    }

    func testUnknownIDIsNotFound() {
        assertThrows(["id": "nope"], .deviceNotFound(query: "nope"))
    }

    // MARK: - By name

    func testResolvesByNameIgnoringCaseAndSpaces() throws {
        let device = try resolve(["name": "  desk LIGHT "])
        XCTAssertEqual(device.accessory.id, desk.id)
        XCTAssertEqual(device.home.id, main.id)
        XCTAssertEqual(device.room?.id, office.id)
    }

    func testSameNameInTwoRoomsIsAmbiguousAndListsBoth() {
        let candidates = [
            DeviceCandidate(id: officeLamp.id, name: "Lamp", room: "Office", home: "Main"),
            DeviceCandidate(id: bedroomLamp.id, name: "Lamp", room: "Bedroom", home: "Main")
        ]
        assertThrows(["name": "lamp"], .ambiguousDevice(name: "lamp", candidates: candidates))
    }

    func testRoomDisambiguates() throws {
        XCTAssertEqual(try resolve(["name": "Lamp", "room": "bedroom "]).accessory.id, bedroomLamp.id)
        XCTAssertEqual(try resolve(["name": "Lamp", "room": "OFFICE"]).accessory.id, officeLamp.id)
    }

    func testSameNameInTwoHomesIsDisambiguatedByHome() throws {
        XCTAssertThrowsError(try resolve(["name": "Heater"])) { error in
            guard case .ambiguousDevice(_, let candidates)? = error as? AddressingError else {
                return XCTFail("expected ambiguity, got \(error)")
            }
            XCTAssertEqual(candidates.map(\.home), ["Main", "Cabin"])
        }
        let device = try resolve(["name": "Heater", "home": "cabin"])
        XCTAssertEqual(device.accessory.id, cabinHeater.id)
        XCTAssertEqual(device.home.id, cabin.id)
    }

    func testUnknownNameIsNotFoundWithTodaysWording() {
        assertThrows(["name": "Toaster"], .deviceNotFound(query: "Toaster"))
        XCTAssertEqual(AddressingError.deviceNotFound(query: "Toaster").message, "Device not found: Toaster")
    }

    func testKnownNameInAnotherRoomIsNotFound() {
        assertThrows(["name": "Desk Light", "room": "Bedroom"], .deviceNotFound(query: "Desk Light"))
    }

    func testUnknownRoomSaysSo() {
        let error = AddressingError.roomNotFound(room: "Attic", available: ["Office", "Bedroom", "Default Room", "Lounge"])
        assertThrows(["name": "Lamp", "room": "Attic"], error)
        XCTAssertEqual(error.message, "Room not found: Attic")
    }

    func testRoomIsLookedUpOnlyInTheNamedHome() {
        assertThrows(["name": "Heater", "room": "Office", "home": "Cabin"],
                     .roomNotFound(room: "Office", available: ["Lounge"]))
    }

    func testDefaultRoomCountsAsARoom() throws {
        XCTAssertEqual(try resolve(["name": "Hub", "room": "default room"]).accessory.id, hub.id)
    }

    func testUnknownHomeSaysSo() {
        let error = AddressingError.homeNotFound(home: "Office HQ", available: ["Main", "Cabin"])
        assertThrows(["name": "Lamp", "home": "Office HQ"], error)
        XCTAssertEqual(error.message, "Home not found: Office HQ")
    }

    // MARK: - Error payloads

    func testErrorFieldsAreJSONSerialisable() throws {
        let service = ServiceCandidate(id: "s1", name: "Light", typeUUID: FakeType.lightbulb)
        let errors: [AddressingError] = [
            .missingDevice,
            .notAString(field: "name"),
            .deviceNotFound(query: "Lamp"),
            .homeNotFound(home: "X", available: ["Main"]),
            .roomNotFound(room: "X", available: ["Office"]),
            .ambiguousDevice(name: "Lamp", candidates: [
                DeviceCandidate(id: "a1", name: "Lamp", room: "Office", home: "Main"),
                DeviceCandidate(id: "a2", name: "Lamp", room: nil, home: "Main")
            ]),
            .noControllableService,
            .serviceNotFound(query: "X", available: [service]),
            .ambiguousService(accessory: "Fan", candidates: [service, service])
        ]
        for error in errors {
            XCTAssertFalse(error.message.isEmpty)
            XCTAssertEqual(error.localizedDescription, error.message)
            var payload = error.fields
            payload["error"] = error.message
            XCTAssertTrue(JSONSerialization.isValidJSONObject(payload), "\(error)")
            XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: payload))
        }
    }

    func testAmbiguousDeviceFieldsCarryCandidates() throws {
        XCTAssertThrowsError(try resolve(["name": "Lamp"])) { error in
            let candidates = (error as? AddressingError)?.fields["candidates"] as? [[String: Any]]
            XCTAssertEqual(candidates?.count, 2)
            XCTAssertEqual(candidates?.first?["id"] as? String, officeLamp.id)
            XCTAssertEqual(candidates?.first?["name"] as? String, "Lamp")
            XCTAssertEqual(candidates?.first?["room"] as? String, "Office")
            XCTAssertEqual(candidates?.first?["home"] as? String, "Main")
        }
    }
}
