import Foundation

enum EventTools {
    static var all: [MCPTool] {
        [listMotionSensors, getMotionState, subscribeEvents, getPendingEvents]
    }

    static let listMotionSensors = MCPTool(
        name: "list_motion_sensors",
        description: "List all motion sensors, occupancy sensors, and doorbells in HomeKit.",
        riskTier: .read
    ) { _ in
        let sensors = await MainActor.run { MotionSensorManager.shared.listMotionSensors() }
        log("  -> Found \(sensors.count) motion sensors")
        return ["sensors": sensors, "count": sensors.count]
    }

    static let getMotionState = MCPTool(
        name: "get_motion_state",
        description: "Get the current motion detection state of a sensor.",
        inputSchema: [
            "type": "object",
            "properties": ["name": ["type": "string", "description": "The name of the motion sensor"]],
            "required": ["name"]
        ],
        riskTier: .read
    ) { arguments in
        let name = arguments["name"] as? String ?? ""
        let state = try await MotionSensorManager.shared.getMotionState(sensorName: name)
        log("  -> Motion state for '\(name)'")
        return state
    }

    static let subscribeEvents = MCPTool(
        name: "subscribe_events",
        description: "Enable motion event buffering. Events will be stored and can be retrieved with get_pending_events.",
        riskTier: .read
    ) { _ in
        await MainActor.run {
            MotionSensorManager.shared.subscribeToEvents()
            ContactSensorManager.shared.subscribeToEvents()
        }
        log("  -> Subscribed to motion and contact events")
        return [
            "success": true,
            "message": "Subscribed to motion and contact events. Use get_pending_events to poll for new events."
        ]
    }

    static let getPendingEvents = MCPTool(
        name: "get_pending_events",
        description: "Get buffered motion/doorbell events. Use this to poll for new motion events.",
        inputSchema: [
            "type": "object",
            "properties": [
                "since": ["type": "string", "description": "ISO8601 timestamp to filter events after this time"],
                "limit": ["type": "integer", "description": "Maximum number of events to return (default 50)"],
                "clear": ["type": "boolean", "description": "Clear events after retrieving (default false)"]
            ],
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        let since = (arguments["since"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        let limit = arguments["limit"] as? Int ?? 50
        let shouldClear = arguments["clear"] as? Bool ?? false

        let events = MotionSensorManager.shared.getPendingEvents(since: since, limit: limit)
        if shouldClear {
            MotionSensorManager.shared.clearEvents()
        }
        log("  -> Retrieved \(events.count) pending events")
        return ["events": events, "count": events.count, "cleared": shouldClear]
    }
}
