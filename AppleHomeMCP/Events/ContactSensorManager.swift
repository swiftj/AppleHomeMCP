import Foundation
import HomeKit

// MARK: - Contact Sensor Manager (Door/Window sensors)

class ContactSensorManager: NSObject, HMAccessoryDelegate {
    static let shared = ContactSensorManager()

    func subscribeToEvents() {
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                for service in accessory.services {
                    if service.serviceType == HMServiceTypeContactSensor {
                        accessory.delegate = self
                        for char in service.characteristics {
                            if char.characteristicType == HMCharacteristicTypeContactState {
                                if char.properties.contains(HMCharacteristicPropertySupportsEventNotification) {
                                    char.enableNotification(true) { error in
                                        if error == nil {
                                            log("Subscribed to \(accessory.name) contact events")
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

    func listContactSensors() -> [[String: Any]] {
        var sensors: [[String: Any]] = []
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                for service in accessory.services where service.serviceType == HMServiceTypeContactSensor {
                    sensors.append([
                        "id": accessory.uniqueIdentifier.uuidString,
                        "name": accessory.name,
                        "room": accessory.room?.name ?? "Unknown",
                        "home": home.name,
                        "type": "contact",
                        "reachable": accessory.isReachable
                    ])
                }
            }
        }
        return sensors
    }

    func getContactState(sensorName: String) async throws -> [String: Any] {
        guard let (accessory, home) = findContactSensor(name: sensorName) else {
            throw MotionError.sensorNotFound(sensorName)
        }

        var state: [String: Any] = [
            "name": accessory.name,
            "reachable": accessory.isReachable,
            "room": accessory.room?.name ?? "Unknown",
            "home": home.name
        ]

        let contactService = accessory.services.first { $0.serviceType == HMServiceTypeContactSensor }

        guard let service = contactService else {
            state["error"] = "No contact service found"
            return state
        }

        return try await withCheckedThrowingContinuation { continuation in
            let group = DispatchGroup()
            var contactState: Int?

            for char in service.characteristics {
                if char.characteristicType == HMCharacteristicTypeContactState {
                    guard char.properties.contains(HMCharacteristicPropertyReadable) else { continue }
                    group.enter()
                    char.readValue { _ in
                        if let value = char.value as? Int {
                            contactState = value
                        }
                        group.leave()
                    }
                }
            }

            group.notify(queue: .main) {
                // ContactState: 0 = detected (closed), 1 = not detected (open)
                let isOpen = contactState == 1
                state["isOpen"] = isOpen
                state["state"] = isOpen ? "open" : "closed"
                state["success"] = true
                continuation.resume(returning: state)
            }
        }
    }

    // HMAccessoryDelegate
    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        guard characteristic.characteristicType == HMCharacteristicTypeContactState,
              service.serviceType == HMServiceTypeContactSensor else { return }

        guard let contactValue = characteristic.value as? Int else { return }

        // ContactState: 0 = detected (closed), 1 = not detected (open)
        let isOpen = contactValue == 1
        let home = HomeKitManager.shared.homeManager.homes.first { $0.accessories.contains(accessory) }

        log("Contact: \(accessory.name) -> \(isOpen ? "OPEN" : "closed")")

        // Post to MCPPost endpoint
        MCPPostManager.shared.postContactEvent(
            sensorName: accessory.name,
            sensorId: accessory.uniqueIdentifier.uuidString,
            room: accessory.room?.name ?? "Unknown",
            home: home?.name ?? "Unknown",
            isOpen: isOpen
        )
    }

    private func findContactSensor(name: String) -> (HMAccessory, HMHome)? {
        let searchName = name.lowercased()
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories where accessory.name.lowercased() == searchName {
                if accessory.services.contains(where: { $0.serviceType == HMServiceTypeContactSensor }) {
                    return (accessory, home)
                }
            }
        }
        return nil
    }
}
