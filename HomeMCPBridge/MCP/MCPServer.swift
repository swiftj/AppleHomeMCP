import Foundation

// MARK: - MCP Server

class MCPServer {
    private let homeKit = HomeKitManager.shared
    private var isRunning = false

    private let tools: [[String: Any]] = [
        [
            "name": "list_devices",
            "description": "List all HomeKit devices with their names, rooms, types, source, and reachability status.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        [
            "name": "list_rooms",
            "description": "List all rooms in all HomeKit homes.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        [
            "name": "get_device_state",
            "description": "Get the current state of a HomeKit device (on/off, brightness, color, etc.).",
            "inputSchema": [
                "type": "object",
                "properties": ["name": ["type": "string", "description": "The name of the device"]],
                "required": ["name"]
            ]
        ],
        [
            "name": "control_device",
            "description": "Control a HomeKit device. Actions: on, off, toggle, brightness (0-100), color ({hue, saturation}), lock, unlock, open, close.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "The name of the device"],
                    "action": ["type": "string", "description": "Action: on, off, toggle, brightness, color, lock, unlock, open, close"],
                    "value": ["description": "Value for the action"]
                ],
                "required": ["name", "action"]
            ]
        ],
        [
            "name": "list_homes",
            "description": "List all HomeKit homes configured on this Mac.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        // Camera tools
        [
            "name": "list_cameras",
            "description": "List all HomeKit cameras.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        [
            "name": "capture_snapshot",
            "description": "Capture a snapshot from a HomeKit camera. Returns base64-encoded JPEG image.",
            "inputSchema": [
                "type": "object",
                "properties": ["name": ["type": "string", "description": "The name of the camera"]],
                "required": ["name"]
            ]
        ],
        // Motion sensor tools
        [
            "name": "list_motion_sensors",
            "description": "List all motion sensors, occupancy sensors, and doorbells in HomeKit.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        [
            "name": "get_motion_state",
            "description": "Get the current motion detection state of a sensor.",
            "inputSchema": [
                "type": "object",
                "properties": ["name": ["type": "string", "description": "The name of the motion sensor"]],
                "required": ["name"]
            ]
        ],
        [
            "name": "subscribe_events",
            "description": "Enable motion event buffering. Events will be stored and can be retrieved with get_pending_events.",
            "inputSchema": ["type": "object", "properties": [:], "required": []]
        ],
        [
            "name": "get_pending_events",
            "description": "Get buffered motion/doorbell events. Use this to poll for new motion events.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "since": ["type": "string", "description": "ISO8601 timestamp to filter events after this time"],
                    "limit": ["type": "integer", "description": "Maximum number of events to return (default 50)"],
                    "clear": ["type": "boolean", "description": "Clear events after retrieving (default false)"]
                ],
                "required": []
            ]
        ]
    ]

    func run() {
        isRunning = true
        log("MCP Server listening on stdin...")

        while isRunning {
            guard let line = readLine() else { break }
            guard let data = line.data(using: .utf8) else { continue }

            do {
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    handleMessage(json)
                }
            } catch {
                log("JSON parse error: \(error.localizedDescription)")
            }
        }
    }

    private func handleMessage(_ message: [String: Any]) {
        let method = message["method"] as? String ?? ""
        let id = message["id"] as? Int
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            log("MCP: Initialize request")
            respond(id: id, result: [
                "protocolVersion": "2024-11-05",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "HomeMCPBridge", "version": "1.0.0"]
            ])

        case "notifications/initialized":
            log("MCP: Client initialized")

        case "tools/list":
            log("MCP: Tools list request")
            respond(id: id, result: ["tools": tools])

        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            log("MCP: Tool call -> \(toolName)")
            handleToolCall(id: id, name: toolName, arguments: args)

        default:
            log("MCP: Unknown method -> \(method)")
            respondError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func handleToolCall(id: Int?, name: String, arguments: [String: Any]) {
        switch name {
        case "list_devices":
            let deviceDicts = homeKit.listDevices().map { d -> [String: Any] in
                [
                    "id": d["id"] as? String ?? "",
                    "name": d["name"] as? String ?? "",
                    "room": d["room"] as? String ?? "Unknown",
                    "type": d["type"] as? String ?? "unknown",
                    "reachable": d["reachable"] as? Bool ?? false,
                    "source": "HomeKit",
                    "manufacturer": d["manufacturer"] as? String ?? "Unknown",
                    "model": d["model"] as? String ?? "Unknown"
                ]
            }
            log("  -> Found \(deviceDicts.count) devices")
            respondToolResult(id: id, result: ["devices": deviceDicts, "count": deviceDicts.count])

        case "list_rooms":
            let rooms = homeKit.listRooms()
            log("  -> Found \(rooms.count) rooms")
            respondToolResult(id: id, result: ["rooms": rooms, "count": rooms.count])

        case "list_homes":
            let homes = homeKit.listHomes()
            log("  -> Found \(homes.count) homes")
            respondToolResult(id: id, result: ["homes": homes, "count": homes.count])

        case "get_device_state":
            guard let deviceName = arguments["name"] as? String else {
                respondToolResult(id: id, result: ["error": "Missing 'name' parameter"])
                return
            }

            guard homeKit.hasDevice(name: deviceName) else {
                respondToolResult(id: id, result: ["error": "Device not found: \(deviceName)", "success": false])
                return
            }

            let semaphore = DispatchSemaphore(value: 0)
            var result: [String: Any] = [:]

            homeKit.getDeviceState(name: deviceName) { state in
                result = state
                result["success"] = true
                semaphore.signal()
            }

            _ = semaphore.wait(timeout: .now() + 15)
            log("  -> State for '\(deviceName)'")
            respondToolResult(id: id, result: result)

        case "control_device":
            guard let deviceName = arguments["name"] as? String,
                  let action = arguments["action"] as? String else {
                respondToolResult(id: id, result: ["error": "Missing 'name' or 'action' parameter"])
                return
            }

            guard homeKit.hasDevice(name: deviceName) else {
                respondToolResult(id: id, result: ["error": "Device not found: \(deviceName)", "success": false])
                return
            }

            let value = arguments["value"]

            let semaphore = DispatchSemaphore(value: 0)
            var result: [String: Any] = [:]

            homeKit.controlDevice(name: deviceName, action: action, value: value) { res in
                result = [
                    "success": res["success"] as? Bool ?? false,
                    "action": action,
                    "newState": res,
                    "error": res["error"] as? String ?? NSNull()
                ]
                semaphore.signal()
            }

            _ = semaphore.wait(timeout: .now() + 15)
            respondToolResult(id: id, result: result)

        // Camera tools
        case "list_cameras":
            let cameras = CameraManager.shared.listCameras()
            log("  -> Found \(cameras.count) cameras")
            respondToolResult(id: id, result: ["cameras": cameras, "count": cameras.count])

        case "capture_snapshot":
            guard let cameraName = arguments["name"] as? String else {
                respondToolResult(id: id, result: ["error": "Missing 'name' parameter", "success": false])
                return
            }

            let semaphore = DispatchSemaphore(value: 0)
            var result: [String: Any] = [:]

            Task {
                do {
                    let imageData = try await CameraManager.shared.captureSnapshot(cameraName: cameraName)
                    let base64 = imageData.base64EncodedString()
                    result = [
                        "success": true,
                        "camera": cameraName,
                        "image": base64,
                        "mimeType": "image/jpeg",
                        "size": imageData.count
                    ]
                } catch {
                    result = ["error": error.localizedDescription, "success": false]
                }
                semaphore.signal()
            }

            _ = semaphore.wait(timeout: .now() + 35)
            log("  -> Snapshot for '\(cameraName)'")
            respondToolResult(id: id, result: result)

        // Motion sensor tools
        case "list_motion_sensors":
            let sensors = MotionSensorManager.shared.listMotionSensors()
            log("  -> Found \(sensors.count) motion sensors")
            respondToolResult(id: id, result: ["sensors": sensors, "count": sensors.count])

        case "get_motion_state":
            guard let sensorName = arguments["name"] as? String else {
                respondToolResult(id: id, result: ["error": "Missing 'name' parameter", "success": false])
                return
            }

            let semaphore = DispatchSemaphore(value: 0)
            var result: [String: Any] = [:]

            Task {
                do {
                    result = try await MotionSensorManager.shared.getMotionState(sensorName: sensorName)
                } catch {
                    result = ["error": error.localizedDescription, "success": false]
                }
                semaphore.signal()
            }

            _ = semaphore.wait(timeout: .now() + 15)
            log("  -> Motion state for '\(sensorName)'")
            respondToolResult(id: id, result: result)

        case "subscribe_events":
            MotionSensorManager.shared.subscribeToEvents()
            ContactSensorManager.shared.subscribeToEvents()
            log("  -> Subscribed to motion and contact events")
            respondToolResult(id: id, result: [
                "success": true,
                "message": "Subscribed to motion and contact events. Use get_pending_events to poll for new events."
            ])

        case "get_pending_events":
            var since: Date? = nil
            if let sinceString = arguments["since"] as? String {
                since = ISO8601DateFormatter().date(from: sinceString)
            }
            let limit = arguments["limit"] as? Int ?? 50
            let shouldClear = arguments["clear"] as? Bool ?? false

            let events = MotionSensorManager.shared.getPendingEvents(since: since, limit: limit)
            if shouldClear {
                MotionSensorManager.shared.clearEvents()
            }

            log("  -> Retrieved \(events.count) pending events")
            respondToolResult(id: id, result: [
                "events": events,
                "count": events.count,
                "cleared": shouldClear
            ])

        default:
            respondToolResult(id: id, result: ["error": "Unknown tool: \(name)"])
        }
    }

    private func respond(id: Int?, result: [String: Any]) {
        let response: [String: Any] = ["jsonrpc": "2.0", "id": id as Any, "result": result]
        sendResponse(response)
    }

    private func respondError(id: Int?, code: Int, message: String) {
        let response: [String: Any] = ["jsonrpc": "2.0", "id": id as Any, "error": ["code": code, "message": message]]
        sendResponse(response)
    }

    private func respondToolResult(id: Int?, result: [String: Any]) {
        let response: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id as Any,
            "result": ["content": [["type": "text", "text": jsonString(result)]]]
        ]
        sendResponse(response)
    }

    private func sendResponse(_ response: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: response),
           let string = String(data: data, encoding: .utf8) {
            print(string)
            fflush(stdout)
        }
    }

    private func jsonString(_ dict: [String: Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
           let string = String(data: data, encoding: .utf8) {
            return string
        }
        return "{}"
    }
}
