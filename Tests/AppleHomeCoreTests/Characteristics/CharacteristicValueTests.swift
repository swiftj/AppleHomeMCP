import XCTest
@testable import AppleHomeCore

final class CharacteristicValueTests: XCTestCase {
    private let brightness = HAPCatalogue.characteristic(named: "Brightness")
    private let doorState = HAPCatalogue.characteristic(named: "TargetDoorState")
    private let percent = CharacteristicMetadata(format: "int", minimum: 0, maximum: 100, step: 1)

    private func coerce(_ input: Any?, _ kind: CharacteristicValue.Kind,
                        _ metadata: CharacteristicMetadata? = nil,
                        _ entry: HAPCharacteristicEntry? = nil) throws -> Any {
        try CharacteristicValue.coerce(input, name: "X", kind: kind, metadata: metadata, catalogue: entry)
    }

    private func fields(_ body: @autoclosure () throws -> Any) -> [String: Any]? {
        do { _ = try body(); return nil } catch let error as CharacteristicError { return error.fields } catch { return nil }
    }

    func testKindComesFromMetadataThenCatalogue() {
        XCTAssertEqual(CharacteristicValue.kind(metadataFormat: "uint8", catalogue: nil), .integer)
        XCTAssertEqual(CharacteristicValue.kind(metadataFormat: "bool", catalogue: brightness), .bool)
        XCTAssertEqual(CharacteristicValue.kind(metadataFormat: nil, catalogue: brightness), .integer)
        XCTAssertEqual(CharacteristicValue.kind(metadataFormat: "tlv8", catalogue: nil), .unsupported("tlv8"))
        XCTAssertNil(CharacteristicValue.kind(metadataFormat: nil, catalogue: nil))
    }

    func testBooleansAcceptTrueOneAndStrings() throws {
        for input in [true, 1, "true", "ON", " yes "] as [Any] {
            XCTAssertEqual(try coerce(input, .bool) as? Bool, true, "\(input)")
        }
        for input in [false, 0, "false", "off", "0"] as [Any] {
            XCTAssertEqual(try coerce(input, .bool) as? Bool, false, "\(input)")
        }
        XCTAssertThrowsError(try coerce(2, .bool))
        XCTAssertThrowsError(try coerce("maybe", .bool))
        XCTAssertThrowsError(try coerce(nil, .bool))
    }

    func testIntegersAcceptNumbersStringsBooleansAndLabels() throws {
        XCTAssertEqual(try coerce(50, .integer, percent) as? Int, 50)
        XCTAssertEqual(try coerce("50", .integer, percent) as? Int, 50)
        XCTAssertEqual(try coerce(50.0, .integer, percent) as? Int, 50)
        XCTAssertEqual(try coerce(true, .integer) as? Int, 1)
        XCTAssertEqual(try coerce("closed", .integer, nil, doorState) as? Int, 1)
        XCTAssertEqual(try coerce("Open", .integer, nil, doorState) as? Int, 0)
    }

    func testFractionForIntegerIsRefusedWithNearest() {
        XCTAssertEqual(fields(try coerce(49.6, .integer, percent))?["nearest"] as? Int, 50)
    }

    func testUnknownLabelListsValidValues() {
        let valid = fields(try coerce("ajar", .integer, nil, doorState))?["validValues"] as? [[String: Any]]
        XCTAssertEqual(valid?.compactMap { $0["label"] as? String }, ["open", "closed"])
    }

    func testOutOfRangeIsRefusedWithRangeAndNearest() {
        let high = fields(try coerce(150, .integer, percent))
        XCTAssertEqual(high?["nearest"] as? Int, 100)
        XCTAssertEqual(high?["minimum"] as? Double, 0)
        XCTAssertEqual(high?["maximum"] as? Double, 100)
        XCTAssertEqual(fields(try coerce(-5, .integer, percent))?["nearest"] as? Int, 0)
    }

    func testStepErrorGivesNearestValidValue() throws {
        let thermostat = CharacteristicMetadata(format: "float", minimum: 10, maximum: 38, step: 0.5)
        XCTAssertEqual(try coerce(21.5, .float, thermostat) as? Double, 21.5)
        XCTAssertEqual(fields(try coerce(21.3, .float, thermostat))?["nearest"] as? Double, 21.5)
        XCTAssertEqual(fields(try coerce(35, .float, thermostat))?["nearest"] as? Double, nil)

        let fives = CharacteristicMetadata(format: "int", minimum: 0, maximum: 100, step: 5)
        XCTAssertEqual(fields(try coerce(42, .integer, fives))?["nearest"] as? Int, 40)
        XCTAssertEqual(fields(try coerce(99, .integer, fives))?["nearest"] as? Int, 100)
    }

    func testValidValuesAreEnforcedWithLabels() throws {
        let metadata = CharacteristicMetadata(format: "uint8", validValues: [0, 1])
        XCTAssertEqual(try coerce(1, .integer, metadata, doorState) as? Int, 1)
        let refused = fields(try coerce(3, .integer, metadata, doorState))
        XCTAssertEqual(refused?["nearest"] as? Int, 1)
        XCTAssertEqual((refused?["validValues"] as? [[String: Any]])?.count, 2)
    }

    func testStringsAndUnsupportedFormats() throws {
        XCTAssertEqual(try coerce("Lamp", .string) as? String, "Lamp")
        XCTAssertThrowsError(try coerce(5, .string))
        XCTAssertThrowsError(try coerce("AA==", .unsupported("tlv8")))
    }

    func testErrorFieldsAreJSONSerialisable() {
        let refused = fields(try coerce(150, .integer, percent)) ?? [:]
        XCTAssertTrue(JSONSerialization.isValidJSONObject(refused))
    }

    func testJSONPresentation() {
        XCTAssertEqual(CharacteristicValue.json(NSNumber(value: 1), kind: .bool) as? Bool, true)
        XCTAssertEqual(CharacteristicValue.json(NSNumber(value: 42), kind: .integer) as? Int, 42)
        XCTAssertEqual(CharacteristicValue.json(21.5, kind: .float) as? Double, 21.5)
        XCTAssertEqual(CharacteristicValue.json(Data([1, 2]), kind: .unsupported("data")) as? String, "AQI=")
        XCTAssertTrue(CharacteristicValue.json(nil, kind: .integer) is NSNull)
        XCTAssertTrue(CharacteristicValue.json(Double.nan, kind: .float) is NSNull)
    }

    func testMatches() {
        XCTAssertTrue(CharacteristicValue.matches(NSNumber(value: 1), true))
        XCTAssertTrue(CharacteristicValue.matches(50, 50.0))
        XCTAssertFalse(CharacteristicValue.matches(50, 51))
        XCTAssertFalse(CharacteristicValue.matches(nil, 1))
    }
}
