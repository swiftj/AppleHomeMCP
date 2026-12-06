import Foundation
import HomeKit

/// Event history (roadmap item 10) over the recorder's database, and the four sensor
/// tools inherited from upstream, now thin wrappers over the same data.
enum EventTools {
    static var all: [MCPTool] {
        [getEvents, getDeviceHistory, getRecorderStatus, listMotionSensors, getMotionState, subscribeEvents, getPendingEvents]
    }

    private static let rangeProperties: [String: Any] = [
        "last": ["type": "string", "description": "How far back to look: a number and a unit, such as 30m, 2h, 7d"],
        "from": ["type": "string", "description": "Start of the period, ISO 8601 (instead of 'last')"],
        "to": ["type": "string", "description": "End of the period, ISO 8601. Defaults to now."]
    ]

    private static let deviceProperties: [String: Any] = [
        "id": ["type": "string", "description": "The device id from list_devices. Preferred over name."],
        "name": ["type": "string", "description": "The device name"]
    ]

    private static func store() throws -> EventStore {
        guard let store = HomeRecorder.shared.store else {
            throw MCPToolError("The event database is not available: \(HomeRecorder.shared.openError ?? "the recorder has not started")")
        }
        return store
    }

    private static func toolError(_ error: Error) -> MCPToolError {
        switch error {
        case let error as RecorderError: return MCPToolError(error.message, extra: error.fields)
        case let error as EventQueryError: return MCPToolError(error.message)
        default: return ToolSupport.toolError(error)
        }
    }

    /// The id of the device a call names, or nil when it names none. A name is looked
    /// up among the devices now in the home; an id is used as given, so the history of
    /// a device since removed can still be read.
    @MainActor
    private static func deviceID(_ arguments: [String: Any]) throws -> String? {
        if let id = (arguments["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        guard let name = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return try ToolSupport.resolve(["name": name, "room": arguments["room"] ?? NSNull(), "home": arguments["home"] ?? NSNull()]).accessory.id
    }

    /// The gaps in recording inside a period, newest last, capped so a long period stays readable.
    private static func gaps(_ store: EventStore, from: Date?, to: Date?) throws -> [[String: Any]] {
        guard let from else { return [] }
        return try store.gaps(from: from, to: to ?? Date(), minimumDuration: 60).suffix(50).map(\.dictionary)
    }

    static let getEvents = MCPTool(
        name: "get_events",
        description: "What changed in the home, newest first, from the recorder's history: characteristic changes with old and new values, devices going unreachable, accessories added or removed, and scene and automation runs. Each event is tagged 'self' (a write this server made) or 'external' (the Home app, Siri, an automation, the device). Filter by device, room, home, service, characteristic, kind, source and period. Events exist only for times the app was running; 'gaps' lists the times inside the period when it was not.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging(rangeProperties) { current, _ in current }.merging([
                "room": ["type": "string", "description": "Only events in this room"],
                "home": ["type": "string", "description": "Only events in this home"],
                "service": ["type": "string", "description": "Only this kind of service, such as MotionSensor, LockMechanism or Lightbulb"],
                "characteristic": ["type": "string", "description": "Only this characteristic, such as MotionDetected, LockCurrentState or PowerState"],
                "kind": ["type": "string", "enum": ["characteristic", "reachability", "accessory_added", "accessory_removed", "scene_run", "automation_run"],
                         "description": "Only this kind of event"],
                "source": ["type": "string", "enum": ["self", "external"], "description": "Only changes this server made, or only everyone else's"],
                "limit": ["type": "integer", "minimum": 1, "maximum": EventFilter.maximumLimit, "description": "Events per page (default \(EventFilter.defaultLimit))"],
                "cursor": ["type": "string", "description": "'nextCursor' of the previous page, with the other arguments unchanged"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        do {
            let store = try store()
            let device = try await MainActor.run { try deviceID(arguments) }
            let filter = try EventQuery.filter(arguments, deviceID: device)
            var result = try store.events(filter: filter).dictionary
            result["gaps"] = try gaps(store, from: filter.from, to: filter.to)
            result["recording"] = HomeRecorder.shared.isRecording
            log("  -> \(result["count"] ?? 0) events")
            return result
        } catch { throw toolError(error) }
    }

    static let getDeviceHistory = MCPTool(
        name: "get_device_history",
        description: "One device's changes over a period (default the last 24 hours): for each characteristic, its values with times and who caused them, how many changes there were, the last value, and the minimum and maximum for numbers. 'gaps' lists the times inside the period when nothing was being recorded.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging(rangeProperties) { current, _ in current }.merging([
                "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
                "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        do {
            let store = try store()
            guard let device = try await MainActor.run(body: { try deviceID(arguments) }) else {
                throw MCPToolError("Give the device's 'id' or 'name'")
            }
            let (from, to) = try EventQuery.range(arguments, defaultSpan: 86_400)
            let start = from ?? Date().addingTimeInterval(-86_400), end = to ?? Date()
            var result = try store.history(deviceID: device, from: start, to: end).dictionary
            result["gaps"] = try gaps(store, from: start, to: end)
            return result
        } catch { throw toolError(error) }
    }

    static let getRecorderStatus = MCPTool(
        name: "get_recorder_status",
        description: "Whether the event recorder is running and since when, how many events it holds and from when, the database size, how long events are kept, and the gaps in coverage over the last 7 days. Events are recorded only while the app runs.",
        riskTier: .read
    ) { _ in
        do {
            let store = try store()
            var result = try store.status().dictionary
            let recorder = HomeRecorder.shared
            result["recording"] = recorder.isRecording
            if !recorder.isRecording {
                result["note"] = recorder.openError ?? "Another copy of the app is recording into the same database; this one only reads it"
            }
            // Before the first session nothing was recorded at all; that is `coverageFrom`, not a gap.
            let week = Date().addingTimeInterval(-7 * 86_400)
            let first = try store.status().coverageFrom ?? Date()
            result["gaps"] = try gaps(store, from: max(week, first), to: nil)
            return result
        } catch { throw toolError(error) }
    }

    // MARK: - Sensors (kept from upstream)

    private static let sensorServices: [(service: String, type: String, characteristic: String)] = [
        ("MotionSensor", "motion", "MotionDetected"),
        ("OccupancySensor", "occupancy", "OccupancyDetected"),
        ("ContactSensor", "contact", "ContactSensorState"),
        ("Doorbell", "doorbell", "ProgrammableSwitchEvent")
    ]

    private static func sensorKind(of service: ServiceModel) -> (service: String, type: String, characteristic: String)? {
        let name = HAPCatalogue.serviceName(for: service.typeUUID)
        return sensorServices.first { $0.service == name }
    }

    static let listMotionSensors = MCPTool(
        name: "list_motion_sensors",
        description: "List the motion sensors, occupancy sensors, contact sensors and doorbells in HomeKit.",
        riskTier: .read
    ) { _ in
        let sensors: [[String: Any]] = await MainActor.run {
            HomeKitManager.shared.deviceResolver().homes.flatMap { home in
                home.accessories.flatMap { accessory in
                    accessory.services.compactMap { service -> [String: Any]? in
                        guard let kind = sensorKind(of: service) else { return nil }
                        return ["id": accessory.id, "name": accessory.name, "room": accessory.room?.name ?? NSNull(),
                                "home": home.name, "type": kind.type, "reachable": accessory.isReachable]
                    }
                }
            }
        }
        log("  -> Found \(sensors.count) sensors")
        return ["sensors": sensors, "count": sensors.count]
    }

    static let getMotionState = MCPTool(
        name: "get_motion_state",
        description: "Whether a motion or occupancy sensor detects something right now, read fresh. Address it by id or name.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "room": ["type": "string", "description": "Room name, to tell apart sensors that share a name"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        try await ToolSupport.perform {
            let device = try ToolSupport.resolve(arguments)
            guard let (service, kind) = device.accessory.services.lazy.compactMap({ service in
                sensorKind(of: service).map { (service, $0) }
            }).first(where: { $0.1.type == "motion" || $0.1.type == "occupancy" }) else {
                throw MCPToolError("'\(device.accessory.name)' has no motion or occupancy sensor")
            }
            let read = await CharacteristicAccess.read([kind.characteristic], on: device, service: service.id).first ?? [:]
            let detected = (read["value"] as? NSNumber).map { $0.doubleValue != 0 } ?? false
            var state: [String: Any] = [
                "id": device.accessory.id, "name": device.accessory.name, "reachable": device.accessory.isReachable,
                "room": device.accessory.room?.name ?? NSNull(), "home": device.home.name, "type": kind.type,
                "motionDetected": detected, "cached": read["cached"] ?? true, "success": true
            ]
            if let error = read["readError"] { state["readError"] = error }
            return state
        }
    }

    static let subscribeEvents = MCPTool(
        name: "subscribe_events",
        description: "Kept for older clients: events are now always recorded while the app runs, so there is nothing to subscribe to. Returns whether recording is on. Use get_events or get_pending_events to read them.",
        riskTier: .read
    ) { _ in
        ["success": true, "recording": HomeRecorder.shared.isRecording,
         "message": "Events are recorded whenever the app runs. Use get_events, or get_pending_events for sensor events."]
    }

    /// Events before this moment are hidden from `get_pending_events` after a call with `clear`.
    private static var clearedBefore: Date?
    private static let clearLock = NSLock()

    static let getPendingEvents = MCPTool(
        name: "get_pending_events",
        description: "Recent motion, occupancy, contact and doorbell events, oldest first. Kept for older clients; get_events covers every kind of change.",
        inputSchema: [
            "type": "object",
            "properties": [
                "since": ["type": "string", "description": "ISO 8601 time: only events after it"],
                "limit": ["type": "integer", "description": "Maximum number of events to return (default 50)"],
                "clear": ["type": "boolean", "description": "Hide the returned events from later calls (default false)"]
            ],
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        do {
            let store = try store()
            let limit = max(1, min((arguments["limit"] as? NSNumber)?.intValue ?? 50, EventFilter.maximumLimit))
            let shouldClear = (arguments["clear"] as? NSNumber)?.boolValue ?? false
            var from = try EventQuery.date("since", in: arguments)
            if let cleared = clearLock.withLock({ clearedBefore }), from.map({ $0 < cleared }) ?? true { from = cleared }

            var events: [[String: Any]] = []
            for kind in sensorServices {
                let page = try store.events(filter: EventFilter(kind: .characteristic, service: kind.service,
                                                                characteristic: kind.characteristic, from: from, limit: limit))
                events += page.events.map { event -> [String: Any] in
                    let detected: Bool
                    switch event.newValue {
                    case .bool(let value): detected = value
                    case .integer(let value): detected = kind.type == "doorbell" ? true : value != 0
                    default: detected = false
                    }
                    return ["id": String(event.id ?? 0), "sensorName": event.accessoryName ?? "", "sensorId": event.accessoryID ?? "",
                            "room": event.room ?? "", "home": event.home ?? "", "eventType": kind.type,
                            "detected": detected, "timestamp": RecorderDate.string(event.time)]
                }
            }
            events.sort { ($0["timestamp"] as? String ?? "") < ($1["timestamp"] as? String ?? "") }
            events = Array(events.suffix(limit))
            if shouldClear { clearLock.withLock { clearedBefore = Date() } }
            log("  -> Retrieved \(events.count) pending events")
            return ["events": events, "count": events.count, "cleared": shouldClear]
        } catch { throw toolError(error) }
    }
}
