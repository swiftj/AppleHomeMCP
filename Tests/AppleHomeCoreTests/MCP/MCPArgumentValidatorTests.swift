import XCTest
@testable import AppleHomeCore

final class MCPArgumentValidatorTests: XCTestCase {
    private let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "name": ["type": "string"],
            "limit": ["type": "integer"],
            "level": ["type": "number"],
            "clear": ["type": "boolean"],
            "options": ["type": "object"],
            "tags": ["type": "array"],
            "value": ["description": "No type: anything goes"]
        ],
        "required": ["name"]
    ]

    /// Arguments as they reach the validator in the server: decoded by JSONSerialization.
    private func arguments(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func message(for json: String) throws -> String? {
        do {
            try MCPArgumentValidator.validate(try arguments(json), against: schema)
            return nil
        } catch let error as MCPToolError {
            return error.message
        }
    }

    func testValidArgumentsPass() throws {
        XCTAssertNil(try message(for: #"{"name":"Lamp"}"#))
        XCTAssertNil(try message(for: #"{"name":"Lamp","limit":5,"level":0.5,"clear":false,"options":{"a":1},"tags":["x"]}"#))
        XCTAssertNil(try message(for: #"{"name":"Lamp","level":3}"#), "an integer is a number")
        XCTAssertNil(try message(for: #"{"name":"Lamp","limit":5.0}"#), "a whole number is an integer")
    }

    func testMissingRequiredArgument() throws {
        XCTAssertEqual(try message(for: "{}"), "Missing required argument: 'name'")
        XCTAssertEqual(try message(for: #"{"name":null}"#), "Missing required argument: 'name'")
    }

    func testAllMissingArgumentsAreListed() {
        let schema: [String: Any] = ["type": "object", "required": ["name", "action"]]
        XCTAssertThrowsError(try MCPArgumentValidator.validate([:], against: schema)) { error in
            let toolError = error as? MCPToolError
            XCTAssertEqual(toolError?.message, "Missing required arguments: 'name', 'action'")
            XCTAssertEqual(toolError?.extra["missing"] as? [String], ["name", "action"])
        }
    }

    func testWrongTypes() throws {
        XCTAssertEqual(try message(for: #"{"name":5}"#), "Argument 'name' must be a string")
        XCTAssertEqual(try message(for: #"{"name":"L","limit":"5"}"#), "Argument 'limit' must be an integer")
        XCTAssertEqual(try message(for: #"{"name":"L","limit":1.5}"#), "Argument 'limit' must be an integer")
        XCTAssertEqual(try message(for: #"{"name":"L","level":"high"}"#), "Argument 'level' must be a number")
        XCTAssertEqual(try message(for: #"{"name":"L","clear":"yes"}"#), "Argument 'clear' must be a boolean")
        XCTAssertEqual(try message(for: #"{"name":"L","options":[1]}"#), "Argument 'options' must be an object")
        XCTAssertEqual(try message(for: #"{"name":"L","tags":{"a":1}}"#), "Argument 'tags' must be an array")
    }

    func testBooleansAndNumbersAreNotInterchangeable() throws {
        XCTAssertEqual(try message(for: #"{"name":"L","clear":1}"#), "Argument 'clear' must be a boolean")
        XCTAssertEqual(try message(for: #"{"name":"L","limit":true}"#), "Argument 'limit' must be an integer")
        XCTAssertEqual(try message(for: #"{"name":"L","level":false}"#), "Argument 'level' must be a number")
    }

    func testUntypedUnknownAndNullArgumentsAreAccepted() throws {
        XCTAssertNil(try message(for: #"{"name":"L","value":42}"#))
        XCTAssertNil(try message(for: #"{"name":"L","value":{"hue":10}}"#))
        XCTAssertNil(try message(for: #"{"name":"L","notInSchema":[1,2]}"#))
        XCTAssertNil(try message(for: #"{"name":"L","limit":null}"#), "null counts as absent")
    }

    func testSwiftNativeValuesValidateLikeDecodedOnes() throws {
        let native: [String: Any] = ["name": "L", "limit": 5, "level": 0.5, "clear": true]
        XCTAssertNoThrow(try MCPArgumentValidator.validate(native, against: schema))
        XCTAssertThrowsError(try MCPArgumentValidator.validate(["name": "L", "clear": 1], against: schema))
    }

    func testSchemaWithoutPropertiesOrRequiredAcceptsAnything() {
        XCTAssertNoThrow(try MCPArgumentValidator.validate(["x": 1], against: ["type": "object"]))
        XCTAssertNoThrow(try MCPArgumentValidator.validate([:], against: MCPTool.emptySchema))
    }
}
