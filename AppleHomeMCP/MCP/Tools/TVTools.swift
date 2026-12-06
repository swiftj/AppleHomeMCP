import Foundation
import HomeKit

/// Televisions (roadmap item 2). The logic is `TVAccess` in Core/Television; these tools
/// find the TV, translate errors and record every write in the change log.
enum TVTools {
    static var all: [MCPTool] {
        [listTVs, getTVState, setTVPower, setTVInput, sendTVKey, setTVVolume]
    }

    private static let tvProperties: [String: Any] = [
        "id": ["type": "string", "description": "The TV id from list_tvs. Preferred over name."],
        "name": ["type": "string", "description": "The name of the TV. Use with room and home if the name is not unique."],
        "room": ["type": "string", "description": "Room name, to tell apart TVs that share a name"],
        "home": ["type": "string", "description": "Home name, to tell apart TVs that share a name"]
    ]

    private static func schema(_ extra: [String: Any] = [:], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": tvProperties.merging(extra) { current, _ in current }, "required": required]
    }

    @MainActor
    private static func television(_ arguments: [String: Any]) throws -> Television {
        try TVAccess.television(ToolSupport.resolve(arguments))
    }

    /// A whole number from a JSON number or a numeric string; nil when absent.
    private static func integer(_ key: String, in arguments: [String: Any]) throws -> Int? {
        guard let raw = arguments[key], !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber, !MCPJSON.isBoolean(number), let value = Int(exactly: number.doubleValue) { return value }
        if let text = raw as? String, let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return value }
        throw MCPToolError("'\(key)' must be a whole number")
    }

    static let listTVs = MCPTool(
        name: "list_tvs",
        description: "Every television in each home: id, name, room, whether it is reachable, power and current input, from the values HomeKit has cached.",
        riskTier: .read
    ) { _ in
        let tvs = await MainActor.run {
            TVAccess.televisions(in: HomeKitManager.shared.deviceResolver().homes).map(TVAccess.summary)
        }
        log("  -> Found \(tvs.count) TVs")
        return ["tvs": tvs, "count": tvs.count]
    }

    static let getTVState = MCPTool(
        name: "get_tv_state",
        description: "One television's state, read fresh from the device: power, current input, the inputs it offers, the remote keys it accepts, and what its speaker can do (step, absolute volume, mute).",
        inputSchema: schema(),
        riskTier: .read,
        timeout: 30
    ) { arguments in
        try await ToolSupport.perform { await TVAccess.state(of: try television(arguments)) }
    }

    static let setTVPower = MCPTool(
        name: "set_tv_power",
        description: "Turn a television on or off, and read the result back.",
        inputSchema: schema(["power": ["type": "string", "enum": ["on", "off"], "description": "on or off"]], required: ["power"]),
        riskTier: .control,
        timeout: 30
    ) { arguments in
        let on: Bool
        switch arguments["power"] {
        case let text as String where ["on", "off"].contains(text.lowercased()): on = text.lowercased() == "on"
        case let number as NSNumber where MCPJSON.isBoolean(number): on = number.boolValue
        default: throw MCPToolError("'power' must be on or off")
        }
        let result = try await ToolSupport.audited(tool: "set_tv_power", arguments: arguments, characteristic: "Active") {
            try await TVAccess.setPower(on, on: try television(arguments))
        }
        log("  -> Turned '\(result["device"] as? String ?? "")' \(on ? "on" : "off")")
        return result
    }

    static let setTVInput = MCPTool(
        name: "set_tv_input",
        description: "Switch a television to one of its inputs, by the input's name or identifier from get_tv_state, and read the result back.",
        inputSchema: schema(["input": ["description": "The input's name (such as HDMI 1) or its identifier"]], required: ["input"]),
        riskTier: .control,
        timeout: 30
    ) { arguments in
        let result = try await ToolSupport.audited(tool: "set_tv_input", arguments: arguments, characteristic: "ActiveIdentifier") {
            try await TVAccess.setInput(arguments["input"], on: try television(arguments))
        }
        log("  -> Switched '\(result["device"] as? String ?? "")' input")
        return result
    }

    static let sendTVKey = MCPTool(
        name: "send_tv_key",
        description: "Press a remote key on a television: arrow_up, arrow_down, arrow_left, arrow_right, select, back, exit, play_pause, information, rewind, fast_forward, next_track, previous_track. Short forms such as up, ok and info are accepted. A key press cannot be read back.",
        inputSchema: schema([
            "key": ["type": "string", "description": "The key to press"],
            "count": ["type": "integer", "minimum": 1, "maximum": 20, "description": "How many times to press it (default 1)"]
        ], required: ["key"]),
        riskTier: .control,
        timeout: 60
    ) { arguments in
        guard let key = arguments["key"] as? String else { throw MCPToolError("Missing 'key'") }
        let count = try integer("count", in: arguments) ?? 1
        let result = try await ToolSupport.audited(tool: "send_tv_key", arguments: arguments, characteristic: "RemoteKey") {
            try await TVAccess.sendKey(key, count: count, to: try television(arguments))
        }
        log("  -> Sent \(result["key"] as? String ?? key) x\(count) to '\(result["device"] as? String ?? "")'")
        return result
    }

    static let setTVVolume = MCPTool(
        name: "set_tv_volume",
        description: "Change a television's volume through its speaker: up or down in steps, set to an absolute level where the TV allows it, or mute and unmute. get_tv_state says which of these the TV supports.",
        inputSchema: schema([
            "action": ["type": "string", "enum": ["up", "down", "set", "mute", "unmute"], "description": "What to do"],
            "level": ["type": "integer", "minimum": 0, "maximum": 100, "description": "The level for set, 0 to 100"],
            "steps": ["type": "integer", "minimum": 1, "maximum": 20, "description": "How many steps for up or down (default 1)"]
        ], required: ["action"]),
        riskTier: .control,
        timeout: 60
    ) { arguments in
        guard let action = arguments["action"] as? String else { throw MCPToolError("Missing 'action'") }
        let level = try integer("level", in: arguments)
        let steps = try integer("steps", in: arguments) ?? 1
        let result = try await ToolSupport.audited(tool: "set_tv_volume", arguments: arguments, characteristic: nil) {
            try await TVAccess.setVolume(action, level: level, steps: steps, on: try television(arguments))
        }
        log("  -> Volume \(action) on '\(result["device"] as? String ?? "")'")
        return result
    }
}
