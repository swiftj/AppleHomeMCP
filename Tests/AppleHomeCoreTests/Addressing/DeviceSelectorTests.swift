import XCTest
@testable import AppleHomeCore

final class DeviceSelectorTests: XCTestCase {
    func testParsesID() throws {
        let selector = try DeviceSelector(arguments: ["id": " ABC "])
        XCTAssertEqual(selector, DeviceSelector(target: .id("ABC")))
    }

    func testParsesNameWithRoomHomeAndService() throws {
        let selector = try DeviceSelector(arguments: [
            "name": "Lamp", "room": "Office", "home": "Beach House", "service": "Light"
        ])
        XCTAssertEqual(selector, DeviceSelector(target: .name("Lamp", room: "Office", home: "Beach House"),
                                                service: "Light"))
    }

    func testIDWinsOverName() throws {
        let selector = try DeviceSelector(arguments: ["id": "ABC", "name": "Lamp", "room": "Office"])
        XCTAssertEqual(selector.target, .id("ABC"))
    }

    func testMissingNullAndBlankDeviceAreRejected() {
        for arguments: [String: Any] in [[:], ["room": "Office"], ["name": "  "], ["id": NSNull()]] {
            XCTAssertThrowsError(try DeviceSelector(arguments: arguments)) { error in
                XCTAssertEqual(error as? AddressingError, .missingDevice)
            }
        }
        XCTAssertEqual(AddressingError.missingDevice.message, "Missing device: give 'id' or 'name'")
    }

    func testNonStringValuesAreRejectedByField() {
        let cases: [(String, [String: Any])] = [
            ("id", ["id": 42]),
            ("name", ["name": ["Lamp"]]),
            ("room", ["name": "Lamp", "room": 3]),
            ("home", ["name": "Lamp", "home": true]),
            ("service", ["name": "Lamp", "service": 1.5])
        ]
        for (field, arguments) in cases {
            XCTAssertThrowsError(try DeviceSelector(arguments: arguments)) { error in
                XCTAssertEqual(error as? AddressingError, .notAString(field: field))
                XCTAssertEqual((error as? AddressingError)?.message, "'\(field)' must be a string")
            }
        }
    }
}
