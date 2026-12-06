import XCTest
@testable import AppleHomeCore

final class RecordedValueTests: XCTestCase {
    func testWrapsWhatHomeKitAndJSONDeliver() {
        XCTAssertEqual(RecordedValue(nil), .null)
        XCTAssertEqual(RecordedValue(NSNull()), .null)
        XCTAssertEqual(RecordedValue(true), .bool(true))
        XCTAssertEqual(RecordedValue(NSNumber(value: false)), .bool(false))
        XCTAssertEqual(RecordedValue(1), .integer(1))
        XCTAssertEqual(RecordedValue(NSNumber(value: 0)), .integer(0))
        XCTAssertEqual(RecordedValue(NSNumber(value: UInt8(255))), .integer(255))
        XCTAssertEqual(RecordedValue(21.5), .double(21.5))
        XCTAssertEqual(RecordedValue(NSNumber(value: 3.0)), .double(3.0), "a float stays a float even when whole")
        XCTAssertEqual(RecordedValue(Float(0.5)), .double(0.5))
        XCTAssertEqual(RecordedValue("on"), .string("on"))
        XCTAssertEqual(RecordedValue(Data([1, 2])), .data(Data([1, 2])))
        XCTAssertEqual(RecordedValue(RecordedValue.integer(7)), .integer(7))
        XCTAssertEqual(RecordedValue(Double.nan), .null)
        XCTAssertEqual(RecordedValue(Double.infinity), .null)
        XCTAssertEqual(RecordedValue([1, 2]), .string("[1, 2]"))
    }

    func testJSONDecodedValuesKeepTheirType() throws {
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"b": true, "i": 1, "d": 1.5, "s": "x", "n": null}"#.utf8)) as? [String: Any])
        XCTAssertEqual(RecordedValue(decoded["b"]), .bool(true))
        XCTAssertEqual(RecordedValue(decoded["i"]), .integer(1))
        XCTAssertEqual(RecordedValue(decoded["d"]), .double(1.5))
        XCTAssertEqual(RecordedValue(decoded["s"]), .string("x"))
        XCTAssertEqual(RecordedValue(decoded["n"]), .null)
    }

    func testJSONForm() {
        XCTAssertTrue(RecordedValue.null.json is NSNull)
        XCTAssertEqual(RecordedValue.bool(true).json as? Bool, true)
        XCTAssertTrue(MCPJSON.isBoolean(RecordedValue.bool(false).json))
        XCTAssertFalse(MCPJSON.isBoolean(RecordedValue.integer(1).json))
        XCTAssertEqual(RecordedValue.integer(-4).json as? Int, -4)
        XCTAssertEqual(RecordedValue.double(0.5).json as? Double, 0.5)
        XCTAssertTrue(RecordedValue.double(.nan).json is NSNull)
        XCTAssertEqual(RecordedValue.string("x").json as? String, "x")
        XCTAssertEqual(RecordedValue.data(Data([0xDE, 0xAD])).json as? String, "3q0=")
    }

    func testOnlyIntegersAndFloatsAreNumeric() {
        XCTAssertEqual(RecordedValue.integer(3).numeric, 3)
        XCTAssertEqual(RecordedValue.double(2.5).numeric, 2.5)
        XCTAssertNil(RecordedValue.bool(true).numeric)
        XCTAssertNil(RecordedValue.string("3").numeric)
        XCTAssertNil(RecordedValue.null.numeric)
        XCTAssertNil(RecordedValue.double(.infinity).numeric)
    }

    func testMatching() {
        XCTAssertTrue(RecordedValue.bool(true).matches(.integer(1)))
        XCTAssertTrue(RecordedValue.integer(0).matches(.bool(false)))
        XCTAssertFalse(RecordedValue.bool(true).matches(.integer(2)))
        XCTAssertTrue(RecordedValue.integer(50).matches(.double(50.00001)))
        XCTAssertFalse(RecordedValue.integer(50).matches(.double(50.1)))
        XCTAssertTrue(RecordedValue.null.matches(.null))
        XCTAssertFalse(RecordedValue.null.matches(.integer(0)))
        XCTAssertFalse(RecordedValue.string("1").matches(.integer(1)))
        XCTAssertTrue(RecordedValue.data(Data([1])).matches(.data(Data([1]))))
    }

    func testCharacteristicNames() {
        XCTAssertEqual(RecordedEvent.characteristicName("PowerState"), "PowerState")
        XCTAssertEqual(RecordedEvent.characteristicName(" on "), "PowerState")
        XCTAssertEqual(RecordedEvent.characteristicName("0x25"), "PowerState")
        XCTAssertEqual(RecordedEvent.characteristicName("00000008-0000-1000-8000-0026bb765291"), "Brightness")
        XCTAssertEqual(RecordedEvent.characteristicName("e863f10d-079e-48ff-8f27-9c2605a29f52"),
                       "E863F10D-079E-48FF-8F27-9C2605A29F52")
        XCTAssertEqual(RecordedEvent.characteristicName("Some Vendor Thing"), "Some Vendor Thing")
        // Canonical names are stable under a second pass.
        for entry in HAPCatalogue.characteristics {
            XCTAssertEqual(RecordedEvent.characteristicName(entry.name), entry.name)
        }
    }

    func testDatesAreStoredToTheMicrosecond() {
        let date = Date(timeIntervalSince1970: 1_800_000_000.123456)
        let micros = RecorderDate.microseconds(date)
        XCTAssertEqual(micros, 1_800_000_000_123_456)
        XCTAssertEqual(RecorderDate.microseconds(RecorderDate.date(microseconds: micros)), micros)
        XCTAssertEqual(RecorderDate.string(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(RecorderDate.microseconds(.distantFuture), 64_092_211_200_000_000)
        XCTAssertEqual(RecorderDate.microseconds(Date(timeIntervalSince1970: .greatestFiniteMagnitude)), .max)
    }
}
