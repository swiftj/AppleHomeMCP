import XCTest
@testable import AppleHomeCore

final class MCPToolRegistryTests: XCTestCase {
    private func tool(_ name: String, tier: RiskTier = .read) -> MCPTool {
        MCPTool(name: name, description: "Tool \(name).", riskTier: tier) { _ in ["tool": name] }
    }

    func testListPayloadKeepsRegistrationOrderAndShape() throws {
        let registry = MCPToolRegistry()
        try registry.register([tool("zebra"), tool("alpha"), tool("mango")])

        let payload = registry.listPayload()
        XCTAssertEqual(payload.map { $0["name"] as? String }, ["zebra", "alpha", "mango"])
        for entry in payload {
            XCTAssertEqual(Set(entry.keys), ["name", "description", "inputSchema", "annotations"])
            XCTAssertTrue(entry["inputSchema"] is [String: Any])
        }
        XCTAssertEqual(payload[1]["description"] as? String, "Tool alpha.")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(payload))
    }

    func testDuplicateNameIsRejectedAndTheFirstToolKept() throws {
        let registry = MCPToolRegistry()
        try registry.register(tool("lights", tier: .control))

        XCTAssertThrowsError(try registry.register(tool("lights", tier: .secure))) { error in
            XCTAssertEqual(error as? MCPToolRegistryError, .duplicateName("lights"))
        }
        XCTAssertEqual(registry.tools.count, 1)
        XCTAssertEqual(registry.tool(named: "lights")?.riskTier, .control)
    }

    func testLookupByName() throws {
        let registry = MCPToolRegistry()
        try registry.register([tool("a"), tool("b", tier: .configure)])

        XCTAssertEqual(registry.tool(named: "b")?.riskTier, .configure)
        XCTAssertEqual(registry.tool(named: "a")?.timeout, MCPTool.defaultTimeout)
        XCTAssertNil(registry.tool(named: "c"))
    }
}
