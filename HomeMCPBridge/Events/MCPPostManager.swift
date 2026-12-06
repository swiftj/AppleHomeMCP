import Foundation
import HomeKit

// MARK: - MCP Post Manager (Event Broadcasting)

class MCPPostManager {
    static let shared = MCPPostManager()

    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    private var recentEvents: [PostedEvent] = []
    private let maxRecentEvents = 50

    // Settings keys
    private let endpointURLKey = "mcpPost.endpointURL"
    private let isEnabledKey = "mcpPost.isEnabled"

    struct PostedEvent {
        let id: String
        let eventType: String  // "motion", "occupancy", "doorbell", "contact"
        let sensorName: String
        let sensorId: String
        let room: String
        let home: String
        let detected: Bool
        let value: String?  // For contact sensors: "open" or "closed"
        let timestamp: Date
        let postSuccess: Bool
        let errorMessage: String?
    }

    var endpointURL: String? {
        get { defaults.string(forKey: endpointURLKey) }
        set {
            defaults.set(newValue, forKey: endpointURLKey)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mcpPostSettingsUpdated, object: nil)
            }
        }
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: isEnabledKey) }
        set {
            defaults.set(newValue, forKey: isEnabledKey)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mcpPostSettingsUpdated, object: nil)
            }
        }
    }

    var isConfigured: Bool {
        guard let url = endpointURL, !url.isEmpty else { return false }
        return URL(string: url) != nil
    }

    func getRecentEvents() -> [PostedEvent] {
        lock.lock()
        defer { lock.unlock() }
        return recentEvents
    }

    func clearRecentEvents() {
        lock.lock()
        recentEvents.removeAll()
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mcpPostEventReceived, object: nil)
        }
    }

    /// Post a motion/occupancy/doorbell event
    func postMotionEvent(
        sensorName: String,
        sensorId: String,
        room: String,
        home: String,
        eventType: String,
        detected: Bool
    ) {
        let payload: [String: Any] = [
            "event_id": UUID().uuidString,
            "event_type": eventType,
            "source": "HomeKit",
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "sensor": [
                "name": sensorName,
                "id": sensorId,
                "room": room,
                "home": home
            ],
            "data": [
                "detected": detected
            ]
        ]

        postEvent(
            eventType: eventType,
            sensorName: sensorName,
            sensorId: sensorId,
            room: room,
            home: home,
            detected: detected,
            value: nil,
            payload: payload
        )
    }

    /// Post a contact sensor event (door/window open/close)
    func postContactEvent(
        sensorName: String,
        sensorId: String,
        room: String,
        home: String,
        isOpen: Bool
    ) {
        let payload: [String: Any] = [
            "event_id": UUID().uuidString,
            "event_type": "contact",
            "source": "HomeKit",
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "sensor": [
                "name": sensorName,
                "id": sensorId,
                "room": room,
                "home": home
            ],
            "data": [
                "state": isOpen ? "open" : "closed",
                "isOpen": isOpen
            ]
        ]

        postEvent(
            eventType: "contact",
            sensorName: sensorName,
            sensorId: sensorId,
            room: room,
            home: home,
            detected: isOpen,
            value: isOpen ? "open" : "closed",
            payload: payload
        )
    }

    private func postEvent(
        eventType: String,
        sensorName: String,
        sensorId: String,
        room: String,
        home: String,
        detected: Bool,
        value: String?,
        payload: [String: Any]
    ) {
        guard isEnabled, isConfigured, let urlString = endpointURL, let url = URL(string: urlString) else {
            return
        }

        let eventId = UUID().uuidString

        Task {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("HomeMCPBridge/1.0", forHTTPHeaderField: "User-Agent")

            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            } catch {
                self.recordEvent(
                    id: eventId,
                    eventType: eventType,
                    sensorName: sensorName,
                    sensorId: sensorId,
                    room: room,
                    home: home,
                    detected: detected,
                    value: value,
                    success: false,
                    error: "Failed to encode payload: \(error.localizedDescription)"
                )
                return
            }

            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let httpResponse = response as? HTTPURLResponse
                let success = httpResponse?.statusCode ?? 0 >= 200 && httpResponse?.statusCode ?? 0 < 300

                self.recordEvent(
                    id: eventId,
                    eventType: eventType,
                    sensorName: sensorName,
                    sensorId: sensorId,
                    room: room,
                    home: home,
                    detected: detected,
                    value: value,
                    success: success,
                    error: success ? nil : "HTTP \(httpResponse?.statusCode ?? 0)"
                )

                if success {
                    log("MCPPost: Sent \(eventType) event for \(sensorName)")
                } else {
                    log("MCPPost: Failed to send event - HTTP \(httpResponse?.statusCode ?? 0)")
                }
            } catch {
                self.recordEvent(
                    id: eventId,
                    eventType: eventType,
                    sensorName: sensorName,
                    sensorId: sensorId,
                    room: room,
                    home: home,
                    detected: detected,
                    value: value,
                    success: false,
                    error: error.localizedDescription
                )
                log("MCPPost: Failed to send event - \(error.localizedDescription)")
            }
        }
    }

    private func recordEvent(
        id: String,
        eventType: String,
        sensorName: String,
        sensorId: String,
        room: String,
        home: String,
        detected: Bool,
        value: String?,
        success: Bool,
        error: String?
    ) {
        let event = PostedEvent(
            id: id,
            eventType: eventType,
            sensorName: sensorName,
            sensorId: sensorId,
            room: room,
            home: home,
            detected: detected,
            value: value,
            timestamp: Date(),
            postSuccess: success,
            errorMessage: error
        )

        lock.lock()
        recentEvents.insert(event, at: 0)
        if recentEvents.count > maxRecentEvents {
            recentEvents.removeLast()
        }
        lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .mcpPostEventReceived, object: nil)
        }
    }

    /// List all event-producing devices (sensors only, not bulbs/switches)
    func listEventProducingDevices() -> [[String: Any]] {
        var devices: [[String: Any]] = []

        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                for service in accessory.services {
                    var deviceType: String?
                    var eventDescription: String?

                    switch service.serviceType {
                    case HMServiceTypeMotionSensor:
                        deviceType = "motion"
                        eventDescription = "Detects motion"
                    case HMServiceTypeOccupancySensor:
                        deviceType = "occupancy"
                        eventDescription = "Detects occupancy"
                    case HMServiceTypeDoorbell:
                        deviceType = "doorbell"
                        eventDescription = "Doorbell ring"
                    case HMServiceTypeContactSensor:
                        deviceType = "contact"
                        eventDescription = "Door/window open/close"
                    default:
                        break
                    }

                    if let type = deviceType {
                        devices.append([
                            "id": accessory.uniqueIdentifier.uuidString,
                            "name": accessory.name,
                            "room": accessory.room?.name ?? "Unknown",
                            "home": home.name,
                            "type": type,
                            "eventDescription": eventDescription ?? "",
                            "reachable": accessory.isReachable
                        ])
                    }
                }
            }
        }

        return devices
    }
}
