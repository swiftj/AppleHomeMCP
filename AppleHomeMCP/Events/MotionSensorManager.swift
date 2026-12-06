import Foundation
import HomeKit

// MARK: - Motion Sensor Manager

class MotionSensorManager: NSObject, HMAccessoryDelegate {
    static let shared = MotionSensorManager()

    private var eventBuffer: [MotionEvent] = []
    private let maxEvents = 100
    private let lock = NSLock()

    struct MotionEvent {
        let id: String
        let sensorName: String
        let sensorId: String
        let room: String
        let home: String
        let eventType: String  // "motion", "occupancy", "doorbell"
        let detected: Bool
        let timestamp: Date
    }

    func listMotionSensors() -> [[String: Any]] {
        var sensors: [[String: Any]] = []
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                for service in accessory.services {
                    let type: String?
                    switch service.serviceType {
                    case HMServiceTypeMotionSensor: type = "motion"
                    case HMServiceTypeOccupancySensor: type = "occupancy"
                    case HMServiceTypeDoorbell: type = "doorbell"
                    default: type = nil
                    }
                    if let type = type {
                        sensors.append([
                            "id": accessory.uniqueIdentifier.uuidString,
                            "name": accessory.name,
                            "room": accessory.room?.name ?? "Unknown",
                            "home": home.name,
                            "type": type,
                            "reachable": accessory.isReachable
                        ])
                    }
                }
            }
        }
        return sensors
    }

    func getMotionState(sensorName: String) async throws -> [String: Any] {
        guard let (accessory, home) = findMotionSensor(name: sensorName) else {
            throw MotionError.sensorNotFound(sensorName)
        }

        var state: [String: Any] = [
            "name": accessory.name,
            "reachable": accessory.isReachable,
            "room": accessory.room?.name ?? "Unknown",
            "home": home.name
        ]

        let motionService = accessory.services.first {
            $0.serviceType == HMServiceTypeMotionSensor ||
            $0.serviceType == HMServiceTypeOccupancySensor
        }

        guard let service = motionService else {
            state["error"] = "No motion service found"
            return state
        }

        return try await withCheckedThrowingContinuation { continuation in
            let group = DispatchGroup()
            var detectedValue: Bool?

            for char in service.characteristics {
                if char.characteristicType == HMCharacteristicTypeMotionDetected ||
                   char.characteristicType == HMCharacteristicTypeOccupancyDetected {
                    guard char.properties.contains(HMCharacteristicPropertyReadable) else { continue }
                    group.enter()
                    char.readValue { _ in
                        if let value = char.value as? Bool {
                            detectedValue = value
                        } else if let value = char.value as? Int {
                            detectedValue = value > 0
                        }
                        group.leave()
                    }
                }
            }

            group.notify(queue: .main) {
                state["motionDetected"] = detectedValue ?? false
                state["success"] = true
                continuation.resume(returning: state)
            }
        }
    }

    func subscribeToEvents() {
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                accessory.delegate = self
                for service in accessory.services {
                    if service.serviceType == HMServiceTypeMotionSensor ||
                       service.serviceType == HMServiceTypeOccupancySensor ||
                       service.serviceType == HMServiceTypeDoorbell {
                        for char in service.characteristics {
                            if char.characteristicType == HMCharacteristicTypeMotionDetected ||
                               char.characteristicType == HMCharacteristicTypeOccupancyDetected {
                                if char.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
                                    char.enableNotification(true) { error in
                                        if error == nil {
                                            log("Subscribed to \(accessory.name) events")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func getPendingEvents(since: Date? = nil, limit: Int = 50) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }

        var events = eventBuffer
        if let since = since {
            events = events.filter { $0.timestamp > since }
        }

        return Array(events.suffix(limit)).map { event in
            [
                "id": event.id,
                "sensorName": event.sensorName,
                "sensorId": event.sensorId,
                "room": event.room,
                "home": event.home,
                "eventType": event.eventType,
                "detected": event.detected,
                "timestamp": ISO8601DateFormatter().string(from: event.timestamp)
            ]
        }
    }

    func clearEvents() {
        lock.lock()
        eventBuffer.removeAll()
        lock.unlock()
    }

    // HMAccessoryDelegate
    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        guard characteristic.characteristicType == HMCharacteristicTypeMotionDetected ||
              characteristic.characteristicType == HMCharacteristicTypeOccupancyDetected else { return }

        let detected: Bool
        if let value = characteristic.value as? Bool { detected = value }
        else if let value = characteristic.value as? Int { detected = value > 0 }
        else { return }

        let eventType: String
        switch service.serviceType {
        case HMServiceTypeMotionSensor: eventType = "motion"
        case HMServiceTypeOccupancySensor: eventType = "occupancy"
        case HMServiceTypeDoorbell: eventType = "doorbell"
        default: eventType = "unknown"
        }

        let home = HomeKitManager.shared.homeManager.homes.first { $0.accessories.contains(accessory) }

        let event = MotionEvent(
            id: UUID().uuidString,
            sensorName: accessory.name,
            sensorId: accessory.uniqueIdentifier.uuidString,
            room: accessory.room?.name ?? "Unknown",
            home: home?.name ?? "Unknown",
            eventType: eventType,
            detected: detected,
            timestamp: Date()
        )

        lock.lock()
        eventBuffer.append(event)
        if eventBuffer.count > maxEvents { eventBuffer.removeFirst() }
        lock.unlock()

        log("Motion: \(accessory.name) -> \(detected ? "DETECTED" : "cleared")")

        // Post to MCPPost endpoint
        MCPPostManager.shared.postMotionEvent(
            sensorName: accessory.name,
            sensorId: accessory.uniqueIdentifier.uuidString,
            room: accessory.room?.name ?? "Unknown",
            home: home?.name ?? "Unknown",
            eventType: eventType,
            detected: detected
        )
    }

    private func findMotionSensor(name: String) -> (HMAccessory, HMHome)? {
        let searchName = name.lowercased()
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories where accessory.name.lowercased() == searchName {
                if accessory.services.contains(where: {
                    $0.serviceType == HMServiceTypeMotionSensor ||
                    $0.serviceType == HMServiceTypeOccupancySensor
                }) {
                    return (accessory, home)
                }
            }
        }
        return nil
    }
}

enum MotionError: Error, LocalizedError {
    case sensorNotFound(String)
    var errorDescription: String? {
        switch self { case .sensorNotFound(let name): return "Sensor not found: \(name)" }
    }
}
