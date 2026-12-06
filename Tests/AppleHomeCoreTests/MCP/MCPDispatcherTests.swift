import XCTest
@testable import AppleHomeCore

final class MCPDispatcherTests: XCTestCase {
    private struct PlainError: Error, LocalizedError {
        var errorDescription: String? { "plain failure" }
    }

    // MARK: Fixtures

    private func makeDispatcher(extraTools: [MCPTool] = []) throws -> MCPDispatcher {
        let registry = MCPToolRegistry()
        try registry.register(MCPTool(
            name: "echo",
            description: "Returns its arguments.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string"],
                    "limit": ["type": "integer"],
                    "level": ["type": "number"],
                    "clear": ["type": "boolean"],
                    "options": ["type": "object"],
                    "tags": ["type": "array"],
                    "value": ["description": "Anything"]
                ],
                "required": ["name"]
            ],
            riskTier: .read
        ) { arguments in
            ["echo": arguments, "count": 2, "ok": true]
        })
        try registry.register(extraTools)
        return MCPDispatcher(serverName: "TestServer", serverVersion: "9.9.9", registry: registry)
    }

    /// Decodes a line of JSON the way the server's read loop does.
    private func decode(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    /// Serialises a reply the way the server writes it, then decodes it again.
    private func roundTrip(_ reply: [String: Any]?) throws -> [String: Any] {
        let reply = try XCTUnwrap(reply)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(reply))
        let data = try JSONSerialization.data(withJSONObject: reply)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func call(
        _ dispatcher: MCPDispatcher,
        tool: String,
        arguments: String = "{}"
    ) async throws -> (result: [String: Any], text: String, body: [String: Any]) {
        let message = try decode(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)
        let reply = try roundTrip(await dispatcher.handle(message))
        XCTAssertNil(reply["error"], "tool failures are results, not JSON-RPC errors")
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content[0]["type"] as? String, "text")
        let text = try XCTUnwrap(content[0]["text"] as? String)
        return (result, text, try decode(text))
    }

    // MARK: Ids and notifications

    func testIntegerIdIsEchoedAsInteger() async throws {
        let dispatcher = try makeDispatcher()
        let raw = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#))
        let reply = try XCTUnwrap(raw)
        let data = try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"id":7,"jsonrpc":"2.0","result":{}}"#)
    }

    func testStringIdIsEchoedAsString() async throws {
        let dispatcher = try makeDispatcher()
        let raw = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":"req-7","method":"ping"}"#))
        let reply = try XCTUnwrap(raw)
        let data = try JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"id":"req-7","jsonrpc":"2.0","result":{}}"#)
    }

    func testNumericStringIdStaysAString() async throws {
        let dispatcher = try makeDispatcher()
        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":"42","method":"tools/list"}"#)))
        XCTAssertEqual(reply["id"] as? String, "42")
    }

    func testIdParsing() {
        XCTAssertEqual(JSONRPCID(json: "a"), .string("a"))
        XCTAssertEqual(JSONRPCID(json: 3), .int(3))
        XCTAssertEqual(JSONRPCID(json: NSNumber(value: 3.0)), .int(3))
        XCTAssertNil(JSONRPCID(json: nil))
        XCTAssertNil(JSONRPCID(json: NSNull()))
        XCTAssertNil(JSONRPCID(json: 1.5))
        XCTAssertNil(JSONRPCID(json: true))
    }

    func testNotificationsGetNoReply() async throws {
        let dispatcher = try makeDispatcher()
        let initialized = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(initialized)
        let unknown = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","method":"notifications/whatever"}"#))
        XCTAssertNil(unknown)
        let response = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":3,"result":{}}"#))
        XCTAssertNil(response)
    }

    func testUnknownMethodReturnsMethodNotFound() async throws {
        let dispatcher = try makeDispatcher()
        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":"x","method":"resources/list"}"#)))
        XCTAssertEqual(reply["id"] as? String, "x")
        XCTAssertNil(reply["result"])
        let error = try XCTUnwrap(reply["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32601)
        XCTAssertEqual(error["message"] as? String, "Method not found: resources/list")
    }

    func testInvalidIdTypeIsAnInvalidRequest() async throws {
        let dispatcher = try makeDispatcher()
        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#)))
        XCTAssertTrue(reply["id"] is NSNull)
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32600)
    }

    func testToolCallWithoutNameIsInvalidParams() async throws {
        let dispatcher = try makeDispatcher()
        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{}}"#)))
        XCTAssertEqual((reply["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    // MARK: initialize

    func testInitializeReportsServerInfoAndToolsCapability() async throws {
        let dispatcher = try makeDispatcher()
        let message = try decode(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#)
        let reply = try roundTrip(await dispatcher.handle(message))
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        let serverInfo = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(serverInfo["name"] as? String, "TestServer")
        XCTAssertEqual(serverInfo["version"] as? String, "9.9.9")
        let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
        XCTAssertNotNil(capabilities["tools"] as? [String: Any])
    }

    func testProtocolVersionNegotiation() async throws {
        let dispatcher = try makeDispatcher()
        for version in ["2024-11-05", "2025-03-26", "2025-06-18"] {
            XCTAssertEqual(dispatcher.negotiatedProtocolVersion(requested: version), version)
        }
        XCTAssertEqual(dispatcher.negotiatedProtocolVersion(requested: "1999-01-01"), "2025-06-18")
        XCTAssertEqual(dispatcher.negotiatedProtocolVersion(requested: "2099-01-01"), "2025-06-18")
        XCTAssertEqual(dispatcher.negotiatedProtocolVersion(requested: nil), "2025-06-18")

        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2099-01-01"}}"#)))
        XCTAssertEqual((reply["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")

        let pinned = MCPDispatcher(serverName: "s", serverVersion: "1", registry: MCPToolRegistry(), supportedProtocolVersions: ["2024-11-05"])
        XCTAssertEqual(pinned.negotiatedProtocolVersion(requested: "2025-06-18"), "2024-11-05")
    }

    // MARK: tools/list

    func testToolsListThroughDispatcher() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "second", description: "Second tool.", riskTier: .control) { _ in [:] }
        ])
        let reply = try roundTrip(await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)))
        let tools = try XCTUnwrap((reply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.map { $0["name"] as? String }, ["echo", "second"])
        for tool in tools {
            XCTAssertEqual(Set(tool.keys), ["name", "description", "inputSchema", "annotations"])
        }
        let schema = try XCTUnwrap(tools[1]["inputSchema"] as? [String: Any])
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertEqual((schema["properties"] as? [String: Any])?.count, 0)
        XCTAssertEqual((schema["required"] as? [Any])?.count, 0)
    }

    // MARK: tools/call

    func testSuccessTextIsTheHandlersOutputAsPrettySortedJSON() async throws {
        let dispatcher = try makeDispatcher()
        let (result, text, body) = try await call(dispatcher, tool: "echo", arguments: #"{"name":"Lamp","limit":5,"clear":true}"#)

        XCTAssertNil(result["isError"])
        XCTAssertEqual(Set(result.keys), ["content"])
        let expected: [String: Any] = ["echo": ["name": "Lamp", "limit": 5, "clear": true], "count": 2, "ok": true]
        XCTAssertEqual(body as NSDictionary, expected as NSDictionary)

        // Same bytes as MCPServer.jsonString produced before the registry existed.
        let legacy = try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys])
        XCTAssertEqual(text, String(data: legacy, encoding: .utf8))
    }

    func testMissingArgumentsMemberMeansNoArguments() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "noargs", description: "No arguments.", riskTier: .read) { arguments in ["received": arguments.count] }
        ])
        let message = try decode(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"noargs"}}"#)
        let reply = try roundTrip(await dispatcher.handle(message))
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertNil(result["isError"])
    }

    func testMissingRequiredArgumentIsAnErrorAndSkipsTheHandler() async throws {
        let ran = Flag()
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(
                name: "needs_name",
                description: "Requires name.",
                inputSchema: ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]],
                riskTier: .read
            ) { _ in
                ran.set()
                return [:]
            }
        ])
        let (result, _, body) = try await call(dispatcher, tool: "needs_name")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["success"] as? Bool, false)
        XCTAssertEqual(body["error"] as? String, "Missing required argument: 'name'")
        XCTAssertEqual(body["missing"] as? [String], ["name"])
        XCTAssertFalse(ran.isSet)
    }

    func testWrongArgumentTypeIsAnError() async throws {
        let dispatcher = try makeDispatcher()
        let (result, _, body) = try await call(dispatcher, tool: "echo", arguments: #"{"name":"Lamp","limit":"ten"}"#)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["success"] as? Bool, false)
        XCTAssertEqual(body["error"] as? String, "Argument 'limit' must be an integer")
    }

    func testArgumentsThatAreNotAnObjectAreAnError() async throws {
        let dispatcher = try makeDispatcher()
        let (result, _, body) = try await call(dispatcher, tool: "echo", arguments: #"["Lamp"]"#)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["success"] as? Bool, false)
    }

    func testUnknownToolIsAnError() async throws {
        let dispatcher = try makeDispatcher()
        let (result, _, body) = try await call(dispatcher, tool: "nope")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["error"] as? String, "Unknown tool: nope")
        XCTAssertEqual(body["success"] as? Bool, false)
    }

    func testHandlerThrowingToolErrorCarriesMessageAndExtraFields() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "ambiguous", description: "Always ambiguous.", riskTier: .control) { _ in
                throw MCPToolError("More than one device is named 'Lamp'", extra: [
                    "candidates": [["id": "A", "room": "Office"], ["id": "B", "room": "Bedroom"]],
                    "success": true
                ])
            }
        ])
        let (result, _, body) = try await call(dispatcher, tool: "ambiguous")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["error"] as? String, "More than one device is named 'Lamp'")
        XCTAssertEqual(body["success"] as? Bool, false, "extra fields cannot override success")
        let candidates = try XCTUnwrap(body["candidates"] as? [[String: String]])
        XCTAssertEqual(candidates, [["id": "A", "room": "Office"], ["id": "B", "room": "Bedroom"]])
    }

    func testHandlerThrowingAnyErrorUsesItsDescription() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "broken", description: "Always fails.", riskTier: .read) { _ in throw PlainError() }
        ])
        let (result, _, body) = try await call(dispatcher, tool: "broken")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["error"] as? String, "plain failure")
        XCTAssertEqual(body["success"] as? Bool, false)
    }

    func testHandlerReturningNonJSONIsAnError() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "bad_output", description: "Returns a Date.", riskTier: .read) { _ in ["when": Date()] }
        ])
        let (result, _, body) = try await call(dispatcher, tool: "bad_output")
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["success"] as? Bool, false)
    }

    func testTimeoutIsAnError() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "slow", description: "Sleeps.", riskTier: .read, timeout: 0.05) { _ in
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return ["finished": true]
            }
        ])
        let started = Date()
        let (result, _, body) = try await call(dispatcher, tool: "slow")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(result["isError"] as? Bool, true)
        XCTAssertEqual(body["success"] as? Bool, false)
        XCTAssertEqual(body["error"] as? String, "Tool 'slow' timed out after 0.05 seconds")
        XCTAssertEqual(body["timedOut"] as? Bool, true)
    }

    func testTimeoutDoesNotWaitForAHandlerThatIgnoresCancellation() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "stuck", description: "Ignores cancellation.", riskTier: .read, timeout: 0.05) { _ in
                // Stands in for a callback API that never calls back.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { continuation.resume() }
                }
                return ["finished": true]
            }
        ])
        let started = Date()
        let (result, _, _) = try await call(dispatcher, tool: "stuck")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(result["isError"] as? Bool, true)

        // The dispatcher keeps serving afterwards.
        let reply = await dispatcher.handle(try decode(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#))
        XCTAssertNotNil(reply)
    }

    func testFastHandlerIsNotAffectedByItsTimeout() async throws {
        let dispatcher = try makeDispatcher(extraTools: [
            MCPTool(name: "quick", description: "Returns at once.", riskTier: .read, timeout: 30) { _ in ["ok": true] }
        ])
        let started = Date()
        let (result, _, body) = try await call(dispatcher, tool: "quick")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertNil(result["isError"])
        XCTAssertEqual(body["ok"] as? Bool, true)
    }
}

/// A thread-safe boolean for observing whether a handler ran.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
