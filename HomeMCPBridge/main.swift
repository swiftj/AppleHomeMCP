import Foundation
import HomeKit
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

/// HomeMCPBridge - Native macOS Menu Bar App for HomeKit MCP Server
///
/// Features:
/// - Menu bar icon with status (on Mac Catalyst)
/// - Status window showing activity log
/// - Native HomeKit access
/// - MCP protocol over stdio (for Claude Code integration)

// MARK: - Activity Log (Thread-safe)

class ActivityLog {
    static let shared = ActivityLog()

    private var entries: [String] = []
    private let lock = NSLock()
    private var updateCallback: (([String]) -> Void)?

    func log(_ message: String) {
        lock.lock()
        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let entry = "[\(timestamp)] \(message)"
        entries.append(entry)

        // Keep last 100 entries
        if entries.count > 100 {
            entries.removeFirst()
        }

        let currentEntries = entries
        lock.unlock()

        // Log to stderr for debugging
        FileHandle.standardError.write("\(entry)\n".data(using: .utf8)!)

        // Update UI on main thread
        DispatchQueue.main.async {
            self.updateCallback?(currentEntries)
            NotificationCenter.default.post(name: .logUpdated, object: nil)
        }
    }

    func getEntries() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func onUpdate(_ callback: @escaping ([String]) -> Void) {
        updateCallback = callback
    }
}

func log(_ message: String) {
    ActivityLog.shared.log(message)
}

extension Notification.Name {
    static let homeKitUpdated = Notification.Name("homeKitUpdated")
    static let logUpdated = Notification.Name("logUpdated")
    static let mcpPostEventReceived = Notification.Name("mcpPostEventReceived")
    static let mcpPostSettingsUpdated = Notification.Name("mcpPostSettingsUpdated")
}

// MARK: - HomeKit Manager

class HomeKitManager: NSObject, HMHomeManagerDelegate {
    static let shared = HomeKitManager()

    private var _homeManager: HMHomeManager!

    // Expose homeManager for CameraManager and MotionSensorManager
    var homeManager: HMHomeManager { return _homeManager }
    private var isReady = false
    private var readyCallbacks: [() -> Void] = []

    var deviceCount: Int {
        _homeManager?.homes.reduce(0) { $0 + $1.accessories.count } ?? 0
    }

    var homeCount: Int {
        _homeManager?.homes.count ?? 0
    }

    override init() {
        super.init()
        _homeManager = HMHomeManager()
        _homeManager.delegate = self
    }

    func waitUntilReady(completion: @escaping () -> Void) {
        if isReady {
            completion()
        } else {
            readyCallbacks.append(completion)
        }
    }

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        isReady = true
        log("HomeKit ready - Found \(manager.homes.count) home(s), \(deviceCount) device(s)")

        for callback in readyCallbacks {
            callback()
        }
        readyCallbacks.removeAll()

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .homeKitUpdated, object: nil)
        }
    }

    // MARK: - Tool Implementations

    func listHomes() -> [[String: Any]] {
        return homeManager.homes.map { home in
            [
                "id": home.uniqueIdentifier.uuidString,
                "name": home.name,
                "isPrimary": home.isPrimary,
                "roomCount": home.rooms.count,
                "accessoryCount": home.accessories.count
            ]
        }
    }

    func listRooms() -> [[String: Any]] {
        var rooms: [[String: Any]] = []
        for home in homeManager.homes {
            for room in home.rooms {
                rooms.append([
                    "id": room.uniqueIdentifier.uuidString,
                    "name": room.name,
                    "homeName": home.name,
                    "accessoryCount": room.accessories.count
                ])
            }
        }
        return rooms
    }

    func listDevices() -> [[String: Any]] {
        var devices: [[String: Any]] = []
        for home in homeManager.homes {
            for accessory in home.accessories {
                devices.append(accessoryToDict(accessory, homeName: home.name))
            }
        }
        return devices
    }

    func getDeviceState(name: String, completion: @escaping ([String: Any]) -> Void) {
        guard let (accessory, _) = findAccessory(name: name) else {
            completion(["error": "Device not found: \(name)", "success": false])
            return
        }

        var state: [String: Any] = [
            "name": accessory.name,
            "reachable": accessory.isReachable,
            "room": accessory.room?.name ?? "Unknown"
        ]

        let controllableService = accessory.services.first { service in
            [HMServiceTypeLightbulb, HMServiceTypeSwitch, HMServiceTypeOutlet,
             HMServiceTypeFan, HMServiceTypeGarageDoorOpener, HMServiceTypeLockMechanism]
                .contains(service.serviceType)
        }

        guard let service = controllableService else {
            state["error"] = "No controllable service"
            completion(state)
            return
        }

        state["type"] = serviceTypeName(service.serviceType)

        let group = DispatchGroup()
        var chars: [String: Any] = [:]

        for char in service.characteristics where char.properties.contains(HMCharacteristicPropertyReadable) {
            group.enter()
            char.readValue { _ in
                if let value = char.value {
                    chars[self.characteristicName(char.characteristicType)] = value
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            if let on = chars["PowerState"] as? Bool {
                state["isOn"] = on
            }
            if let brightness = chars["Brightness"] as? Int {
                state["brightness"] = brightness
            }
            if let hue = chars["Hue"] as? Double {
                state["hue"] = hue
            }
            if let sat = chars["Saturation"] as? Double {
                state["saturation"] = sat
            }
            if let lockState = chars["LockCurrentState"] as? Int {
                state["isLocked"] = lockState == 1
            }
            if let doorState = chars["CurrentDoorState"] as? Int {
                state["doorState"] = ["open", "closed", "opening", "closing", "stopped"][doorState]
            }

            state["success"] = true
            completion(state)
        }
    }

    func controlDevice(name: String, action: String, value: Any?, completion: @escaping ([String: Any]) -> Void) {
        log("Control: \(name) -> \(action)")

        guard let (accessory, _) = findAccessory(name: name) else {
            completion(["error": "Device not found: \(name)", "success": false])
            return
        }

        guard accessory.isReachable else {
            completion(["error": "Device not reachable", "success": false])
            return
        }

        let controllableService = accessory.services.first { service in
            [HMServiceTypeLightbulb, HMServiceTypeSwitch, HMServiceTypeOutlet,
             HMServiceTypeFan, HMServiceTypeGarageDoorOpener, HMServiceTypeLockMechanism]
                .contains(service.serviceType)
        }

        guard let service = controllableService else {
            completion(["error": "No controllable service", "success": false])
            return
        }

        switch action.lowercased() {
        case "on", "turn_on":
            setPower(service, value: true, completion: completion)
        case "off", "turn_off":
            setPower(service, value: false, completion: completion)
        case "toggle":
            togglePower(service, completion: completion)
        case "brightness", "set_brightness":
            if let b = value as? Int ?? Int(value as? String ?? "") {
                setBrightness(service, value: b, completion: completion)
            } else {
                completion(["error": "Invalid brightness", "success": false])
            }
        case "color", "set_color":
            if let dict = value as? [String: Any],
               let hue = dict["hue"] as? Double,
               let sat = dict["saturation"] as? Double {
                setColor(service, hue: hue, saturation: sat, completion: completion)
            } else {
                completion(["error": "Invalid color (need hue, saturation)", "success": false])
            }
        case "lock":
            setLock(service, locked: true, completion: completion)
        case "unlock":
            setLock(service, locked: false, completion: completion)
        case "open":
            setDoor(service, open: true, completion: completion)
        case "close":
            setDoor(service, open: false, completion: completion)
        default:
            completion(["error": "Unknown action: \(action)", "success": false])
        }
    }

    // MARK: - Private Helpers

    private func findAccessory(name: String) -> (HMAccessory, HMHome)? {
        let searchName = name.lowercased()
        for home in homeManager.homes {
            if let acc = home.accessories.first(where: { $0.name.lowercased() == searchName }) {
                return (acc, home)
            }
        }
        return nil
    }

    private func accessoryToDict(_ accessory: HMAccessory, homeName: String) -> [String: Any] {
        var type = "unknown"
        for service in accessory.services {
            switch service.serviceType {
            case HMServiceTypeLightbulb: type = "light"
            case HMServiceTypeSwitch: type = "switch"
            case HMServiceTypeOutlet: type = "outlet"
            case HMServiceTypeFan: type = "fan"
            case HMServiceTypeGarageDoorOpener: type = "garage_door"
            case HMServiceTypeLockMechanism: type = "lock"
            case HMServiceTypeThermostat: type = "thermostat"
            case HMServiceTypeTemperatureSensor: type = "sensor"
            default: break
            }
            if type != "unknown" { break }
        }

        return [
            "id": accessory.uniqueIdentifier.uuidString,
            "name": accessory.name,
            "room": accessory.room?.name ?? "Default Room",
            "home": homeName,
            "type": type,
            "reachable": accessory.isReachable,
            "manufacturer": accessory.manufacturer ?? "Unknown",
            "model": accessory.model ?? "Unknown"
        ]
    }

    private func serviceTypeName(_ type: String) -> String {
        switch type {
        case HMServiceTypeLightbulb: return "light"
        case HMServiceTypeSwitch: return "switch"
        case HMServiceTypeOutlet: return "outlet"
        case HMServiceTypeFan: return "fan"
        case HMServiceTypeGarageDoorOpener: return "garage_door"
        case HMServiceTypeLockMechanism: return "lock"
        default: return "unknown"
        }
    }

    private func characteristicName(_ type: String) -> String {
        switch type {
        case HMCharacteristicTypePowerState: return "PowerState"
        case HMCharacteristicTypeBrightness: return "Brightness"
        case HMCharacteristicTypeHue: return "Hue"
        case HMCharacteristicTypeSaturation: return "Saturation"
        case HMCharacteristicTypeColorTemperature: return "ColorTemperature"
        case HMCharacteristicTypeCurrentDoorState: return "CurrentDoorState"
        case HMCharacteristicTypeTargetDoorState: return "TargetDoorState"
        case "00000019-0000-1000-8000-0026BB765291": return "LockCurrentState"
        case "00000020-0000-1000-8000-0026BB765291": return "LockTargetState"
        default: return type
        }
    }

    private func setPower(_ service: HMService, value: Bool, completion: @escaping ([String: Any]) -> Void) {
        guard let char = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypePowerState }) else {
            completion(["error": "No power characteristic", "success": false])
            return
        }
        char.writeValue(value) { error in
            if let error = error {
                completion(["error": error.localizedDescription, "success": false])
            } else {
                completion(["success": true, "action": value ? "on" : "off"])
            }
        }
    }

    private func togglePower(_ service: HMService, completion: @escaping ([String: Any]) -> Void) {
        guard let char = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypePowerState }) else {
            completion(["error": "No power characteristic", "success": false])
            return
        }
        char.readValue { _ in
            let current = char.value as? Bool ?? false
            char.writeValue(!current) { error in
                if let error = error {
                    completion(["error": error.localizedDescription, "success": false])
                } else {
                    completion(["success": true, "action": "toggle", "newState": !current])
                }
            }
        }
    }

    private func setBrightness(_ service: HMService, value: Int, completion: @escaping ([String: Any]) -> Void) {
        guard let char = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeBrightness }) else {
            completion(["error": "No brightness characteristic", "success": false])
            return
        }
        let clamped = min(100, max(0, value))
        char.writeValue(clamped) { error in
            if let error = error {
                completion(["error": error.localizedDescription, "success": false])
            } else {
                completion(["success": true, "brightness": clamped])
            }
        }
    }

    private func setColor(_ service: HMService, hue: Double, saturation: Double, completion: @escaping ([String: Any]) -> Void) {
        let group = DispatchGroup()
        var errors: [String] = []

        if let hueChar = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeHue }) {
            group.enter()
            hueChar.writeValue(hue) { error in
                if let error = error { errors.append(error.localizedDescription) }
                group.leave()
            }
        }

        if let satChar = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeSaturation }) {
            group.enter()
            satChar.writeValue(saturation) { error in
                if let error = error { errors.append(error.localizedDescription) }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            if errors.isEmpty {
                completion(["success": true, "hue": hue, "saturation": saturation])
            } else {
                completion(["error": errors.joined(separator: ", "), "success": false])
            }
        }
    }

    private func setLock(_ service: HMService, locked: Bool, completion: @escaping ([String: Any]) -> Void) {
        guard let char = service.characteristics.first(where: { $0.characteristicType == "00000020-0000-1000-8000-0026BB765291" }) else {
            completion(["error": "No lock characteristic", "success": false])
            return
        }
        char.writeValue(locked ? 1 : 0) { error in
            if let error = error {
                completion(["error": error.localizedDescription, "success": false])
            } else {
                completion(["success": true, "action": locked ? "locked" : "unlocked"])
            }
        }
    }

    private func setDoor(_ service: HMService, open: Bool, completion: @escaping ([String: Any]) -> Void) {
        guard let char = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeTargetDoorState }) else {
            completion(["error": "No door characteristic", "success": false])
            return
        }
        char.writeValue(open ? 0 : 1) { error in
            if let error = error {
                completion(["error": error.localizedDescription, "success": false])
            } else {
                completion(["success": true, "action": open ? "opened" : "closed"])
            }
        }
    }
}

// MARK: - Device Summary (for the Devices tab)

struct DeviceSummary {
    let id: String
    let name: String
    let room: String?
    let type: String
    let isReachable: Bool
}

extension HomeKitManager {
    /// True when an accessory with this name (case-insensitive) exists in any home.
    func hasDevice(name: String) -> Bool {
        let searchName = name.lowercased()
        return homeManager.homes.contains { home in
            home.accessories.contains { $0.name.lowercased() == searchName }
        }
    }

    func deviceSummaries() -> [DeviceSummary] {
        listDevices().map { dict in
            DeviceSummary(
                id: dict["id"] as? String ?? "",
                name: dict["name"] as? String ?? "",
                room: dict["room"] as? String,
                type: dict["type"] as? String ?? "unknown",
                isReachable: dict["reachable"] as? Bool ?? false
            )
        }
    }
}

// MARK: - Camera Manager

class CameraManager: NSObject, HMCameraSnapshotControlDelegate, @unchecked Sendable {
    static let shared = CameraManager()

    private var pendingSnapshots: [UUID: CheckedContinuation<Data, Error>] = [:]
    private var snapshotAccessories: [ObjectIdentifier: HMAccessory] = [:]
    private let lock = NSLock()

    func listCameras() -> [[String: Any]] {
        var cameras: [[String: Any]] = []
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                for profile in accessory.profiles {
                    if let cameraProfile = profile as? HMCameraProfile {
                        cameras.append([
                            "id": accessory.uniqueIdentifier.uuidString,
                            "name": accessory.name,
                            "room": accessory.room?.name ?? "Unknown",
                            "home": home.name,
                            "reachable": accessory.isReachable,
                            "hasSnapshot": cameraProfile.snapshotControl != nil
                        ])
                        break
                    }
                }
            }
        }
        return cameras
    }

    func captureSnapshot(cameraName: String) async throws -> Data {
        guard let accessory = findCamera(name: cameraName) else {
            throw CameraError.cameraNotFound(cameraName)
        }
        guard accessory.isReachable else {
            throw CameraError.cameraNotReachable
        }
        guard let cameraProfile = accessory.profiles.compactMap({ $0 as? HMCameraProfile }).first,
              let snapshotControl = cameraProfile.snapshotControl else {
            throw CameraError.snapshotNotSupported
        }

        snapshotControl.delegate = self
        let requestId = accessory.uniqueIdentifier

        // Store association between control and accessory
        lock.lock()
        snapshotAccessories[ObjectIdentifier(snapshotControl)] = accessory
        lock.unlock()

        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            pendingSnapshots[requestId] = continuation
            lock.unlock()

            snapshotControl.takeSnapshot()

            // Timeout after 30 seconds
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                if let cont = self.pendingSnapshots.removeValue(forKey: requestId) {
                    self.lock.unlock()
                    cont.resume(throwing: CameraError.timeout)
                } else {
                    self.lock.unlock()
                }
            }
        }
    }

    func cameraSnapshotControl(_ control: HMCameraSnapshotControl,
                               didTake snapshot: HMCameraSnapshot?,
                               error: Error?) {
        lock.lock()
        guard let accessory = snapshotAccessories.removeValue(forKey: ObjectIdentifier(control)) else {
            lock.unlock()
            return
        }
        let requestId = accessory.uniqueIdentifier
        guard let continuation = pendingSnapshots.removeValue(forKey: requestId) else {
            lock.unlock()
            return
        }
        lock.unlock()

        if let error = error {
            continuation.resume(throwing: error)
        } else if let snapshot = snapshot {
            // HMCameraSnapshot provides image via aspectRatio, we need to get actual data
            // The snapshot is actually stored as a file URL we need to read
            if let source = snapshot.value(forKey: "source") as? HMCameraSource,
               let streamURL = source.value(forKey: "streamURL") as? URL,
               let imageData = try? Data(contentsOf: streamURL) {
                continuation.resume(returning: imageData)
            } else {
                // Fallback: snapshot doesn't provide direct data access in HomeKit
                // We return an error since HomeKit camera snapshots require the Home app
                continuation.resume(throwing: CameraError.snapshotNotSupported)
            }
        } else {
            continuation.resume(throwing: CameraError.noImageData)
        }
    }

    private func findCamera(name: String) -> HMAccessory? {
        let searchName = name.lowercased()
        for home in HomeKitManager.shared.homeManager.homes {
            for accessory in home.accessories {
                if accessory.name.lowercased() == searchName,
                   accessory.profiles.contains(where: { $0 is HMCameraProfile }) {
                    return accessory
                }
            }
        }
        return nil
    }
}

enum CameraError: Error, LocalizedError {
    case cameraNotFound(String)
    case cameraNotReachable
    case snapshotNotSupported
    case noImageData
    case timeout

    var errorDescription: String? {
        switch self {
        case .cameraNotFound(let name): return "Camera not found: \(name)"
        case .cameraNotReachable: return "Camera is not reachable"
        case .snapshotNotSupported: return "Camera does not support snapshots"
        case .noImageData: return "No image data received"
        case .timeout: return "Snapshot request timed out"
        }
    }
}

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

// MARK: - Settings Manager

class SettingsManager {
    static let shared = SettingsManager()

    private let defaults = UserDefaults.standard

    var showMenuBarIcon: Bool {
        get { defaults.bool(forKey: "showMenuBarIcon") }
        set {
            defaults.set(newValue, forKey: "showMenuBarIcon")
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    var showDockIcon: Bool {
        get { defaults.object(forKey: "showDockIcon") == nil ? true : defaults.bool(forKey: "showDockIcon") }
        set {
            defaults.set(newValue, forKey: "showDockIcon")
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    var launchAtLogin: Bool {
        get { defaults.bool(forKey: "launchAtLogin") }
        set { defaults.set(newValue, forKey: "launchAtLogin") }
    }

    init() {
        // Set defaults on first run
        if defaults.object(forKey: "showMenuBarIcon") == nil {
            defaults.set(true, forKey: "showMenuBarIcon")
        }
        if defaults.object(forKey: "showDockIcon") == nil {
            defaults.set(true, forKey: "showDockIcon")
        }
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("settingsChanged")
}

// MARK: - Status View Controller

class StatusViewController: UIViewController {
    private var sourcesStackView: UIStackView!
    private var totalDevicesLabel: UILabel!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupUI()

        NotificationCenter.default.addObserver(self, selector: #selector(updateStatus), name: .homeKitUpdated, object: nil)

        updateStatus()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateStatus()
    }

    private func setupUI() {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        // Header
        let headerLabel = UILabel()
        headerLabel.text = "HomeMCPBridge"
        headerLabel.font = .boldSystemFont(ofSize: 24)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(headerLabel)

        // Subtitle
        let subtitleLabel = UILabel()
        subtitleLabel.text = "Native HomeKit MCP Server for Claude Code"
        subtitleLabel.font = .systemFont(ofSize: 14)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(subtitleLabel)

        // Total Devices Card
        let totalCard = createTotalDevicesCard()
        contentView.addSubview(totalCard)

        // Device Sources Header
        let sourcesHeader = UILabel()
        sourcesHeader.text = "Device Sources"
        sourcesHeader.font = .boldSystemFont(ofSize: 16)
        sourcesHeader.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sourcesHeader)

        // Sources stack view
        sourcesStackView = UIStackView()
        sourcesStackView.axis = .vertical
        sourcesStackView.spacing = 8
        sourcesStackView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sourcesStackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            headerLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            headerLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            subtitleLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            totalCard.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 20),
            totalCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            totalCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            sourcesHeader.topAnchor.constraint(equalTo: totalCard.bottomAnchor, constant: 24),
            sourcesHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            sourcesStackView.topAnchor.constraint(equalTo: sourcesHeader.bottomAnchor, constant: 12),
            sourcesStackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            sourcesStackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            sourcesStackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20)
        ])
    }

    private func createTotalDevicesCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .systemBlue
        card.layer.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: "square.grid.2x2.fill"))
        iconView.tintColor = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconView)

        let titleLabel = UILabel()
        titleLabel.text = "Total Devices"
        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .white.withAlphaComponent(0.9)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(titleLabel)

        totalDevicesLabel = UILabel()
        totalDevicesLabel.text = "0"
        totalDevicesLabel.font = .systemFont(ofSize: 36, weight: .bold)
        totalDevicesLabel.textColor = .white
        totalDevicesLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(totalDevicesLabel)

        let subtitleLabel = UILabel()
        subtitleLabel.text = "across all sources"
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .white.withAlphaComponent(0.8)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 100),

            iconView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            iconView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),

            totalDevicesLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            totalDevicesLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),

            subtitleLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            subtitleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16)
        ])

        return card
    }

    private func createSourceCard(name: String, icon: String, deviceCount: Int, status: String, statusColor: UIColor, isHomeKit: Bool = false) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 10
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = isHomeKit ? .systemOrange : .systemBlue
        iconView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconView)

        let nameLabel = UILabel()
        nameLabel.text = name
        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(nameLabel)

        let countLabel = UILabel()
        countLabel.text = "\(deviceCount) devices"
        countLabel.font = .systemFont(ofSize: 13)
        countLabel.textColor = .secondaryLabel
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(countLabel)

        let statusLabel = UILabel()
        statusLabel.text = status
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = statusColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 60),

            iconView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            iconView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            nameLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),

            countLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            countLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),

            statusLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])

        return card
    }

    @objc private func updateStatus() {
        // Clear existing source cards
        sourcesStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var totalDevices = 0

        // HomeKit source
        let homeKit = HomeKitManager.shared
        let homeKitCount = homeKit.deviceCount
        totalDevices += homeKitCount

        let homeKitCard = createSourceCard(
            name: "Apple HomeKit",
            icon: "homekit",
            deviceCount: homeKitCount,
            status: "Active",
            statusColor: .systemGreen,
            isHomeKit: true
        )
        sourcesStackView.addArrangedSubview(homeKitCard)

        totalDevicesLabel.text = "\(totalDevices)"
    }
}

// MARK: - Setup View Controller

class SetupViewController: UIViewController {
    private var menuBarSwitch: UISwitch?
    private var dockSwitch: UISwitch?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        view.backgroundColor = .systemBackground
        setupUI()
    }

    private func setupUI() {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        var lastView: UIView = contentView
        var lastAnchor = contentView.topAnchor
        let padding: CGFloat = 20

        // MCP Configuration Section
        let mcpHeader = createSectionHeader("MCP Configuration")
        contentView.addSubview(mcpHeader)
        NSLayoutConstraint.activate([
            mcpHeader.topAnchor.constraint(equalTo: lastAnchor, constant: padding),
            mcpHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpHeader.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpHeader

        let mcpDesc = createDescription("Add this to your project's .mcp.json or Claude Desktop config:")
        contentView.addSubview(mcpDesc)
        NSLayoutConstraint.activate([
            mcpDesc.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 4),
            mcpDesc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpDesc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpDesc

        let execPath = Bundle.main.executablePath ?? "/Applications/HomeMCPBridge.app/Contents/MacOS/HomeMCPBridge"
        let configCode = """
{
  "mcpServers": {
    "homekit": {
      "command": "\(execPath)",
      "args": []
    }
  }
}
"""
        let configTextView = createCodeView(configCode)
        contentView.addSubview(configTextView)
        NSLayoutConstraint.activate([
            configTextView.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            configTextView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            configTextView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            configTextView.heightAnchor.constraint(equalToConstant: 120)
        ])
        lastView = configTextView

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("Copy Configuration", for: .normal)
        copyButton.addTarget(self, action: #selector(copyConfig), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(copyButton)
        NSLayoutConstraint.activate([
            copyButton.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            copyButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = copyButton

        // Separator
        let sep1 = createSeparator()
        contentView.addSubview(sep1)
        NSLayoutConstraint.activate([
            sep1.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            sep1.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            sep1.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            sep1.heightAnchor.constraint(equalToConstant: 1)
        ])
        lastView = sep1

        // MCPPost Setup
        let mcpPostHeader = createSectionHeader("MCPPost (Event Broadcasting)")
        contentView.addSubview(mcpPostHeader)
        NSLayoutConstraint.activate([
            mcpPostHeader.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            mcpPostHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = mcpPostHeader

        let mcpPostSteps = """
MCPPost broadcasts real-time sensor events to your AI system (like Jarvis).

1. Set up an HTTP endpoint on your AI server that accepts POST requests
2. Go to the MCPPost tab
3. Enter your endpoint URL
4. Enable broadcasting with the toggle
5. Test the endpoint to verify connectivity

Events are sent as JSON with this format:
{
  "event_type": "motion|contact|doorbell",
  "sensor": { "name": "...", "room": "..." },
  "data": { "detected": true }
}
"""
        let mcpPostDesc = createDescription(mcpPostSteps)
        contentView.addSubview(mcpPostDesc)
        NSLayoutConstraint.activate([
            mcpPostDesc.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            mcpPostDesc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpPostDesc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpPostDesc

        // Separator
        let sep4 = createSeparator()
        contentView.addSubview(sep4)
        NSLayoutConstraint.activate([
            sep4.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            sep4.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            sep4.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            sep4.heightAnchor.constraint(equalToConstant: 1)
        ])
        lastView = sep4

        // App Settings Section
        let appSettingsHeader = createSectionHeader("App Settings")
        contentView.addSubview(appSettingsHeader)
        NSLayoutConstraint.activate([
            appSettingsHeader.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            appSettingsHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = appSettingsHeader

        // Menu bar toggle
        let menuBarRow = createSettingRow(title: "Show Menu Bar Icon", isOn: SettingsManager.shared.showMenuBarIcon, action: #selector(menuBarSwitchChanged(_:)))
        contentView.addSubview(menuBarRow)
        NSLayoutConstraint.activate([
            menuBarRow.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 12),
            menuBarRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            menuBarRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            menuBarRow.heightAnchor.constraint(equalToConstant: 44)
        ])
        lastView = menuBarRow
        menuBarSwitch = menuBarRow.subviews.compactMap { $0 as? UISwitch }.first

        // Dock toggle
        let dockRow = createSettingRow(title: "Show Dock Icon", isOn: SettingsManager.shared.showDockIcon, action: #selector(dockSwitchChanged(_:)))
        contentView.addSubview(dockRow)
        NSLayoutConstraint.activate([
            dockRow.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            dockRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            dockRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            dockRow.heightAnchor.constraint(equalToConstant: 44)
        ])
        lastView = dockRow
        dockSwitch = dockRow.subviews.compactMap { $0 as? UISwitch }.first

        // Settings note
        let settingsNote = UILabel()
        settingsNote.text = "Note: At least one must be enabled."
        settingsNote.font = .systemFont(ofSize: 12)
        settingsNote.textColor = .secondaryLabel
        settingsNote.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(settingsNote)
        NSLayoutConstraint.activate([
            settingsNote.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            settingsNote.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = settingsNote

        // Login items button
        let loginButton = UIButton(type: .system)
        loginButton.setTitle("Open Login Items Settings...", for: .normal)
        loginButton.addTarget(self, action: #selector(openLoginItems), for: .touchUpInside)
        loginButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(loginButton)
        NSLayoutConstraint.activate([
            loginButton.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 12),
            loginButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            loginButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -padding)
        ])

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])
    }

    private func createSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .boldSystemFont(ofSize: 18)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func createDescription(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 14)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func createCodeView(_ code: String) -> UITextView {
        let textView = UITextView()
        textView.text = code
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.backgroundColor = UIColor(white: 0.15, alpha: 1.0)
        textView.textColor = UIColor(red: 0.6, green: 0.9, blue: 0.6, alpha: 1.0)
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.layer.cornerRadius = 8
        textView.translatesAutoresizingMaskIntoConstraints = false
        return textView
    }

    private func createSeparator() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    @objc private func copyConfig() {
        let execPath = Bundle.main.executablePath ?? "/Applications/HomeMCPBridge.app/Contents/MacOS/HomeMCPBridge"
        let config = """
{
  "mcpServers": {
    "homekit": {
      "command": "\(execPath)",
      "args": []
    }
  }
}
"""
        UIPasteboard.general.string = config
        log("MCP configuration copied to clipboard")

        let alert = UIAlertController(title: "Copied", message: "MCP configuration copied to clipboard", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func createSettingRow(title: String, isOn: Bool, action: Selector) -> UIView {
        let row = UIView()
        row.backgroundColor = .secondarySystemGroupedBackground
        row.layer.cornerRadius = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.addTarget(self, action: action, for: .valueChanged)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),

            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16)
        ])

        return row
    }

    @objc private func menuBarSwitchChanged(_ sender: UISwitch) {
        if !sender.isOn && !(dockSwitch?.isOn ?? true) {
            sender.isOn = true
            return
        }
        SettingsManager.shared.showMenuBarIcon = sender.isOn
        #if targetEnvironment(macCatalyst)
        MenuBarManager.shared.updateVisibility()
        #endif
    }

    @objc private func dockSwitchChanged(_ sender: UISwitch) {
        if !sender.isOn && !(menuBarSwitch?.isOn ?? true) {
            sender.isOn = true
            return
        }
        SettingsManager.shared.showDockIcon = sender.isOn
        #if targetEnvironment(macCatalyst)
        MenuBarManager.shared.updateDockVisibility()
        #endif
    }

    @objc private func openLoginItems() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Log View Controller

class LogViewController: UIViewController {
    private var textView: UITextView!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Log"
        view.backgroundColor = .systemBackground
        setupUI()

        NotificationCenter.default.addObserver(self, selector: #selector(updateLog), name: .logUpdated, object: nil)
        updateLog()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateLog()
    }

    private func setupUI() {
        textView = UITextView()
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.backgroundColor = UIColor(white: 0.1, alpha: 1.0)
        textView.textColor = .white
        textView.isEditable = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)

        let clearButton = UIButton(type: .system)
        clearButton.setTitle("Clear Log", for: .normal)
        clearButton.addTarget(self, action: #selector(clearLog), for: .touchUpInside)
        clearButton.translatesAutoresizingMaskIntoConstraints = false

        let toolbar = UIToolbar()
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbar)

        let flexSpace = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let clearItem = UIBarButtonItem(title: "Clear", style: .plain, target: self, action: #selector(clearLog))
        let scrollItem = UIBarButtonItem(title: "Scroll to Bottom", style: .plain, target: self, action: #selector(scrollToBottom))
        toolbar.items = [flexSpace, clearItem, flexSpace, scrollItem, flexSpace]

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),

            textView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    @objc private func updateLog() {
        let entries = ActivityLog.shared.getEntries()
        textView.text = entries.joined(separator: "\n")
    }

    @objc private func clearLog() {
        textView.text = ""
    }

    @objc private func scrollToBottom() {
        if !textView.text.isEmpty {
            let range = NSRange(location: textView.text.count - 1, length: 1)
            textView.scrollRangeToVisible(range)
        }
    }
}

// MARK: - Main Split Controller (Finder-style sidebar)

class MainSplitController: UISplitViewController {

    enum SidebarItem: String, CaseIterable {
        case status = "Status"
        case devices = "Devices"
        case mcpPost = "MCPPost"
        case settings = "Settings"
        case log = "Log"

        var icon: UIImage? {
            switch self {
            case .status: return UIImage(systemName: "house.fill")
            case .devices: return UIImage(systemName: "lightbulb.fill")
            case .mcpPost: return UIImage(systemName: "arrow.up.circle.fill")
            case .settings: return UIImage(systemName: "gearshape.fill")
            case .log: return UIImage(systemName: "doc.text.fill")
            }
        }
    }

    private var sidebarVC: SidebarCollectionViewController!
    var selectedIndex: Int = 0

    init() {
        super.init(style: .doubleColumn)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Configure for Mac Catalyst native sidebar
        primaryBackgroundStyle = .sidebar
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile

        // Column widths
        preferredPrimaryColumnWidthFraction = 0.25
        minimumPrimaryColumnWidth = 200
        maximumPrimaryColumnWidth = 280

        // Create sidebar with collection view (native sidebar style)
        sidebarVC = SidebarCollectionViewController { [weak self] item in
            self?.showDetailViewController(for: item)
        }
        setViewController(sidebarVC, for: .primary)

        // Show initial detail
        showDetailViewController(for: .status)
    }

    private func showDetailViewController(for item: SidebarItem) {
        selectedIndex = SidebarItem.allCases.firstIndex(of: item) ?? 0

        // Create the content view controller
        let contentVC: UIViewController
        switch item {
        case .status:
            contentVC = StatusViewController()
        case .devices:
            contentVC = DevicesViewController()
        case .mcpPost:
            contentVC = MCPPostViewController()
        case .settings:
            contentVC = SetupViewController()
        case .log:
            contentVC = LogViewController()
        }

        // Wrap all view controllers in UINavigationController for proper layout
        // This ensures content doesn't display behind the sidebar
        let navController = UINavigationController(rootViewController: contentVC)
        navController.navigationBar.isHidden = true
        setViewController(navController, for: .secondary)
    }

    func selectItem(_ item: SidebarItem) {
        sidebarVC.selectItem(item)
        showDetailViewController(for: item)
    }
}

// Native sidebar using UICollectionView with .sidebar appearance
class SidebarCollectionViewController: UIViewController {
    typealias SelectionHandler = (MainSplitController.SidebarItem) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, MainSplitController.SidebarItem>!
    private let selectionHandler: SelectionHandler

    init(selectionHandler: @escaping SelectionHandler) {
        self.selectionHandler = selectionHandler
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureCollectionView()
        configureDataSource()
        applyInitialSnapshot()

        // Select first item by default
        DispatchQueue.main.async {
            let indexPath = IndexPath(item: 0, section: 0)
            self.collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { _, layoutEnvironment in
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            config.showsSeparators = false
            config.headerMode = .none
            return NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.backgroundColor = .clear
        view.addSubview(collectionView)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, MainSplitController.SidebarItem> { cell, indexPath, item in
            var config = cell.defaultContentConfiguration()
            config.text = item.rawValue
            config.image = item.icon
            cell.contentConfiguration = config
        }

        dataSource = UICollectionViewDiffableDataSource<Int, MainSplitController.SidebarItem>(collectionView: collectionView) { collectionView, indexPath, item in
            return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }
    }

    private func applyInitialSnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, MainSplitController.SidebarItem>()
        snapshot.appendSections([0])
        snapshot.appendItems(MainSplitController.SidebarItem.allCases, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func selectItem(_ item: MainSplitController.SidebarItem) {
        guard let index = MainSplitController.SidebarItem.allCases.firstIndex(of: item) else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectItem(at: indexPath, animated: true, scrollPosition: [])
    }
}

extension SidebarCollectionViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        selectionHandler(item)
    }
}

// Legacy alias for compatibility
typealias MainTabController = MainSplitController

// MARK: - Devices View Controller

class DevicesViewController: UITableViewController {
    private var devicesByRoom: [String: [DeviceSummary]] = [:]
    private var rooms: [String] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Devices"

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(refresh)
        )

        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DeviceCell")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        loadDevices()
    }

    @objc private func refresh() {
        loadDevices()
    }

    private func loadDevices() {
        let devices = HomeKitManager.shared.deviceSummaries()

        // Normalize room names for grouping (case-insensitive, trimmed)
        devicesByRoom = [:]
        var roomNameMapping: [String: String] = [:] // lowercased -> original

        for device in devices {
            let roomName = device.room ?? "Unknown Room"
            let normalizedRoom = roomName.trimmingCharacters(in: .whitespaces).lowercased()

            // Use the first encountered room name casing
            if roomNameMapping[normalizedRoom] == nil {
                roomNameMapping[normalizedRoom] = roomName
            }

            let displayRoom = roomNameMapping[normalizedRoom]!
            devicesByRoom[displayRoom, default: []].append(device)
        }

        // Sort devices within each room by name
        for room in devicesByRoom.keys {
            devicesByRoom[room]?.sort { $0.name < $1.name }
        }

        // Sort rooms alphabetically, but put "Unknown Room" at the end
        rooms = devicesByRoom.keys.sorted { r1, r2 in
            if r1 == "Unknown Room" { return false }
            if r2 == "Unknown Room" { return true }
            return r1.lowercased() < r2.lowercased()
        }

        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        rooms.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let room = rooms[section]
        return "\(room) (\(devicesByRoom[room]?.count ?? 0))"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        devicesByRoom[rooms[section]]?.count ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "DeviceCell", for: indexPath)
        let room = rooms[indexPath.section]
        let device = devicesByRoom[room]![indexPath.row]

        var config = cell.defaultContentConfiguration()
        config.text = device.name
        config.secondaryText = device.type
        config.textProperties.color = device.isReachable ? .label : .tertiaryLabel
        config.secondaryTextProperties.color = device.isReachable ? .secondaryLabel : .tertiaryLabel

        // Dim the icon if not reachable
        config.image = UIImage(systemName: deviceIcon(for: device.type))
        config.imageProperties.tintColor = device.isReachable ? .systemBlue : UIColor.systemBlue.withAlphaComponent(0.3)

        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
    }

    private func deviceIcon(for type: String) -> String {
        switch type {
        case "light": return "lightbulb.fill"
        case "switch": return "switch.2"
        case "outlet": return "poweroutlet.type.b.fill"
        case "fan": return "fan.fill"
        case "lock": return "lock.fill"
        case "garage_door": return "door.garage.closed"
        case "sensor": return "sensor.fill"
        case "thermostat": return "thermometer"
        case "hub": return "server.rack"
        case "curtain": return "blinds.vertical.closed"
        case "motion": return "figure.walk"
        case "contact": return "door.left.hand.open"
        case "camera": return "video.fill"
        default: return "questionmark.circle"
        }
    }
}

// MARK: - MCPPost View Controller

class MCPPostViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let contentView = UIView()

    private let enabledSwitch = UISwitch()
    private let endpointTextField = UITextField()
    private let statusLabel = UILabel()
    private let deviceCountLabel = UILabel()
    private let eventTableView = UITableView(frame: .zero, style: .plain)

    private var recentEvents: [MCPPostManager.PostedEvent] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "MCPPost"
        view.backgroundColor = .systemBackground

        setupUI()
        loadSettings()
        loadEvents()

        NotificationCenter.default.addObserver(
            self, selector: #selector(eventsUpdated),
            name: .mcpPostEventReceived, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsUpdated),
            name: .mcpPostSettingsUpdated, object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        loadEvents()
        updateStatus()
    }

    private func setupUI() {
        // Scroll view
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])

        var yOffset: CGFloat = 20
        let padding: CGFloat = 20

        // Section: Enable switch
        let enableLabel = UILabel()
        enableLabel.text = "Enable Event Broadcasting"
        enableLabel.font = .systemFont(ofSize: 16, weight: .medium)
        enableLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(enableLabel)

        enabledSwitch.translatesAutoresizingMaskIntoConstraints = false
        enabledSwitch.addTarget(self, action: #selector(enabledChanged), for: .valueChanged)
        contentView.addSubview(enabledSwitch)

        NSLayoutConstraint.activate([
            enableLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: yOffset),
            enableLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            enabledSwitch.centerYAnchor.constraint(equalTo: enableLabel.centerYAnchor),
            enabledSwitch.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        yOffset += 50

        // Section: Endpoint URL
        let urlLabel = UILabel()
        urlLabel.text = "Endpoint URL"
        urlLabel.font = .systemFont(ofSize: 14, weight: .medium)
        urlLabel.textColor = .secondaryLabel
        urlLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(urlLabel)

        endpointTextField.placeholder = "https://your-server.com/api/events"
        endpointTextField.borderStyle = .roundedRect
        endpointTextField.autocapitalizationType = .none
        endpointTextField.autocorrectionType = .no
        endpointTextField.keyboardType = .URL
        endpointTextField.clearButtonMode = .whileEditing
        endpointTextField.returnKeyType = .done
        endpointTextField.delegate = self
        endpointTextField.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(endpointTextField)

        NSLayoutConstraint.activate([
            urlLabel.topAnchor.constraint(equalTo: enableLabel.bottomAnchor, constant: 20),
            urlLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            endpointTextField.topAnchor.constraint(equalTo: urlLabel.bottomAnchor, constant: 8),
            endpointTextField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            endpointTextField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            endpointTextField.heightAnchor.constraint(equalToConstant: 44)
        ])
        yOffset += 90

        // Status label
        statusLabel.font = .systemFont(ofSize: 13)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            statusLabel.topAnchor.constraint(equalTo: endpointTextField.bottomAnchor, constant: 8),
            statusLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])

        // Device count label
        deviceCountLabel.font = .systemFont(ofSize: 14, weight: .medium)
        deviceCountLabel.textColor = .label
        deviceCountLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(deviceCountLabel)

        NSLayoutConstraint.activate([
            deviceCountLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 20),
            deviceCountLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])

        // Test button
        let testButton = UIButton(type: .system)
        testButton.setTitle("Test Endpoint", for: .normal)
        testButton.addTarget(self, action: #selector(testEndpoint), for: .touchUpInside)
        testButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(testButton)

        NSLayoutConstraint.activate([
            testButton.centerYAnchor.constraint(equalTo: deviceCountLabel.centerYAnchor),
            testButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])

        // Recent events section
        let eventsLabel = UILabel()
        eventsLabel.text = "Recent Events"
        eventsLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        eventsLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(eventsLabel)

        let clearButton = UIButton(type: .system)
        clearButton.setTitle("Clear", for: .normal)
        clearButton.addTarget(self, action: #selector(clearEvents), for: .touchUpInside)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(clearButton)

        NSLayoutConstraint.activate([
            eventsLabel.topAnchor.constraint(equalTo: deviceCountLabel.bottomAnchor, constant: 30),
            eventsLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            clearButton.centerYAnchor.constraint(equalTo: eventsLabel.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])

        // Event table view
        eventTableView.translatesAutoresizingMaskIntoConstraints = false
        eventTableView.register(UITableViewCell.self, forCellReuseIdentifier: "EventCell")
        eventTableView.dataSource = self
        eventTableView.delegate = self
        eventTableView.isScrollEnabled = false
        eventTableView.layer.cornerRadius = 10
        eventTableView.layer.borderWidth = 1
        eventTableView.layer.borderColor = UIColor.separator.cgColor
        contentView.addSubview(eventTableView)

        NSLayoutConstraint.activate([
            eventTableView.topAnchor.constraint(equalTo: eventsLabel.bottomAnchor, constant: 10),
            eventTableView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            eventTableView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            eventTableView.heightAnchor.constraint(equalToConstant: 250)
        ])

        // Integration Guide Section
        let guideLabel = UILabel()
        guideLabel.text = "Integration Guide"
        guideLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        guideLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(guideLabel)

        let guideText = """
Your server should accept POST requests with JSON payloads:

POST /your-endpoint
Content-Type: application/json

{
  "event_id": "uuid",
  "event_type": "motion|contact|doorbell|occupancy",
  "source": "HomeKit",
  "timestamp": "2024-01-18T21:00:00Z",
  "sensor": {
    "name": "Front Door Motion",
    "id": "uuid",
    "room": "Hallway",
    "home": "Home"
  },
  "data": {
    "detected": true,
    "state": "open"
  }
}

Example Python Flask endpoint:

from flask import Flask, request
app = Flask(__name__)

@app.route('/events', methods=['POST'])
def receive_event():
    event = request.json
    print(f"Event: {event['event_type']} from {event['sensor']['name']}")
    # Process event (turn on lights, send notification, etc.)
    return {'status': 'ok'}, 200
"""
        let guideTextView = UITextView()
        guideTextView.text = guideText
        guideTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        guideTextView.backgroundColor = UIColor(white: 0.15, alpha: 1.0)
        guideTextView.textColor = UIColor(red: 0.6, green: 0.9, blue: 0.6, alpha: 1.0)
        guideTextView.isEditable = false
        guideTextView.isScrollEnabled = true
        guideTextView.layer.cornerRadius = 8
        guideTextView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(guideTextView)

        NSLayoutConstraint.activate([
            guideLabel.topAnchor.constraint(equalTo: eventTableView.bottomAnchor, constant: 24),
            guideLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            guideTextView.topAnchor.constraint(equalTo: guideLabel.bottomAnchor, constant: 10),
            guideTextView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            guideTextView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            guideTextView.heightAnchor.constraint(equalToConstant: 400),
            guideTextView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20)
        ])

        // Add tap gesture to dismiss keyboard
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapGesture.cancelsTouchesInView = false
        view.addGestureRecognizer(tapGesture)
    }

    private func loadSettings() {
        enabledSwitch.isOn = MCPPostManager.shared.isEnabled
        endpointTextField.text = MCPPostManager.shared.endpointURL
        updateStatus()
    }

    private func loadEvents() {
        recentEvents = MCPPostManager.shared.getRecentEvents()
        eventTableView.reloadData()
    }

    private func updateStatus() {
        let devices = MCPPostManager.shared.listEventProducingDevices()
        deviceCountLabel.text = "Monitoring \(devices.count) event sources"

        if MCPPostManager.shared.isEnabled {
            if MCPPostManager.shared.isConfigured {
                statusLabel.text = "Events will be POSTed to the configured endpoint"
                statusLabel.textColor = .systemGreen
            } else {
                statusLabel.text = "Please enter a valid endpoint URL"
                statusLabel.textColor = .systemOrange
            }
        } else {
            statusLabel.text = "Event broadcasting is disabled"
            statusLabel.textColor = .secondaryLabel
        }
    }

    @objc private func enabledChanged() {
        MCPPostManager.shared.isEnabled = enabledSwitch.isOn
        updateStatus()
    }

    @objc private func eventsUpdated() {
        loadEvents()
    }

    @objc private func settingsUpdated() {
        loadSettings()
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
        saveEndpoint()
    }

    @objc private func clearEvents() {
        MCPPostManager.shared.clearRecentEvents()
    }

    @objc private func testEndpoint() {
        guard let urlString = endpointTextField.text, !urlString.isEmpty,
              let url = URL(string: urlString) else {
            let alert = UIAlertController(title: "Invalid URL", message: "Please enter a valid endpoint URL", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }

        // Send test event
        let testPayload: [String: Any] = [
            "event_id": UUID().uuidString,
            "event_type": "test",
            "source": "HomeMCPBridge",
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "sensor": [
                "name": "Test",
                "id": "test-id",
                "room": "Test Room",
                "home": "Test Home"
            ],
            "data": [
                "message": "This is a test event from HomeMCPBridge"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: testPayload)

        let task = URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            DispatchQueue.main.async {
                if let error = error {
                    let alert = UIAlertController(title: "Test Failed", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self?.present(alert, animated: true)
                } else if let httpResponse = response as? HTTPURLResponse {
                    let success = httpResponse.statusCode >= 200 && httpResponse.statusCode < 300
                    let alert = UIAlertController(
                        title: success ? "Test Successful" : "Test Failed",
                        message: success ? "Endpoint responded with HTTP \(httpResponse.statusCode)" : "Endpoint responded with HTTP \(httpResponse.statusCode)",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self?.present(alert, animated: true)
                }
            }
        }
        task.resume()
    }

    private func saveEndpoint() {
        MCPPostManager.shared.endpointURL = endpointTextField.text
        updateStatus()
    }
}

extension MCPPostViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        saveEndpoint()
        return true
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        saveEndpoint()
    }
}

extension MCPPostViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(recentEvents.count, 1)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "EventCell", for: indexPath)

        if recentEvents.isEmpty {
            var config = cell.defaultContentConfiguration()
            let devices = MCPPostManager.shared.listEventProducingDevices()
            if devices.count > 0 {
                config.text = "Waiting for events..."
                config.secondaryText = "Motion, contact, or doorbell events from your \(devices.count) sensors will appear here"
                config.image = UIImage(systemName: "antenna.radiowaves.left.and.right")
                config.imageProperties.tintColor = .systemBlue
            } else {
                config.text = "No event sensors found"
                config.secondaryText = "Add motion, contact, or doorbell sensors to HomeKit"
                config.image = UIImage(systemName: "sensor.fill")
                config.imageProperties.tintColor = .tertiaryLabel
            }
            config.textProperties.color = .secondaryLabel
            cell.contentConfiguration = config
            cell.selectionStyle = .none
        } else {
            let event = recentEvents[indexPath.row]
            var config = cell.defaultContentConfiguration()

            let timeFormatter = DateFormatter()
            timeFormatter.dateFormat = "HH:mm:ss"
            let timeStr = timeFormatter.string(from: event.timestamp)

            let icon: String
            switch event.eventType {
            case "motion": icon = "figure.walk"
            case "occupancy": icon = "person.fill"
            case "doorbell": icon = "bell.fill"
            case "contact": icon = "door.left.hand.open"
            default: icon = "sensor.fill"
            }

            let statusIcon = event.postSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
            let statusColor: UIColor = event.postSuccess ? .systemGreen : .systemRed

            config.text = "\(event.sensorName) - \(event.eventType)"
            config.secondaryText = "\(timeStr) | \(event.room)"
            config.image = UIImage(systemName: icon)

            let statusImage = UIImageView(image: UIImage(systemName: statusIcon))
            statusImage.tintColor = statusColor
            cell.accessoryView = statusImage

            cell.contentConfiguration = config
            cell.selectionStyle = .none
        }

        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        56
    }
}

// MARK: - AppKit Bridge (Mac Catalyst)

#if targetEnvironment(macCatalyst)
class AppKitBridge: NSObject {
    static let shared = AppKitBridge()
    private var observer: AnyObject?

    func setup() {
        // Use method swizzling to intercept applicationShouldTerminateAfterLastWindowClosed
        swizzleTerminationMethod()

        // Also observe window close to prevent termination
        observeWindowClose()

        // Note: Don't set activation policy here - AppDelegate.makeRegularApp() already did it
        // Setting it again could interfere with the app's state
    }

    private func swizzleTerminationMethod() {
        // Get the NSApplication's delegate class
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject,
              let delegate = app.value(forKey: "delegate") else { return }

        let delegateClass: AnyClass = type(of: delegate as AnyObject)

        // Add our implementation of applicationShouldTerminateAfterLastWindowClosed
        let selector = NSSelectorFromString("applicationShouldTerminateAfterLastWindowClosed:")

        // Check if method already exists
        if class_getInstanceMethod(delegateClass, selector) == nil {
            // Add the method
            let imp = imp_implementationWithBlock({ (_: AnyObject, _: AnyObject) -> Bool in
                return false
            } as @convention(block) (AnyObject, AnyObject) -> Bool)

            let types = "c@:@" // returns BOOL, takes id self, SEL _cmd, id sender
            class_addMethod(delegateClass, selector, imp, types)
        } else {
            // Replace existing method
            let imp = imp_implementationWithBlock({ (_: AnyObject, _: AnyObject) -> Bool in
                return false
            } as @convention(block) (AnyObject, AnyObject) -> Bool)

            if let method = class_getInstanceMethod(delegateClass, selector) {
                method_setImplementation(method, imp)
            }
        }
    }

    private func observeWindowClose() {
        // Listen for NSWindow close notifications
        let notificationName = NSNotification.Name("NSWindowWillCloseNotification")
        observer = NotificationCenter.default.addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { notification in
            // Prevent default close behavior by keeping app alive
            log("Window closing, app will continue running")
        }
    }

    private func setActivationPolicy(regular: Bool) {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // 0 = NSApplicationActivationPolicyRegular (normal app with menu bar)
        // 1 = NSApplicationActivationPolicyAccessory (no dock icon, no menu bar)
        // 2 = NSApplicationActivationPolicyProhibited (background only)
        let policy = regular ? 0 : 1

        let selector = NSSelectorFromString("setActivationPolicy:")
        guard let method = class_getInstanceMethod(type(of: app), selector) else { return }

        typealias SetPolicyFunc = @convention(c) (AnyObject, Selector, Int) -> Void
        let imp = method_getImplementation(method)
        let setPolicy = unsafeBitCast(imp, to: SetPolicyFunc.self)
        setPolicy(app, selector, policy)
    }

    func setDockIconVisible(_ visible: Bool) {
        // Note: We always keep the app as a "regular" app so it appears in App Switcher
        // The dock icon visibility is controlled separately via NSApp.setActivationPolicy
        // However, macOS ties dock icon to activation policy, so we have limited options:
        // - Regular (0): Dock icon + menu bar + app switcher
        // - Accessory (1): No dock icon, menu bar only when frontmost, still in app switcher
        //
        // For now, we respect the user's choice but warn that hiding dock affects behavior
        if visible {
            setActivationPolicy(regular: true)
        } else {
            // Accessory mode: no dock icon but still appears in App Switcher (Cmd+Tab)
            // Menu bar only shows when app window is frontmost
            setActivationPolicy(regular: false)
        }
    }

    func activateApp() {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // Activate the app and bring to front
        let activateSelector = NSSelectorFromString("activateIgnoringOtherApps:")
        if app.responds(to: activateSelector) {
            app.perform(activateSelector, with: true)
        }
    }

    func unhideApp() {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // Unhide the application
        let unhideSelector = NSSelectorFromString("unhide:")
        if app.responds(to: unhideSelector) {
            app.perform(unhideSelector, with: nil)
        }
    }
}
#endif

// MARK: - Menu Bar Manager (Mac Catalyst)

#if targetEnvironment(macCatalyst)

class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    private var statusItem: AnyObject?
    private weak var windowScene: UIWindowScene?
    private var isWindowOpen = true
    private var menu: NSObject?

    func setup(windowScene: UIWindowScene) {
        self.windowScene = windowScene
        self.isWindowOpen = true

        // Prevent app from quitting when last window is closed
        preventTerminationOnWindowClose()

        // Create status bar icon if enabled
        if SettingsManager.shared.showMenuBarIcon {
            createStatusItem()
        }

        // Note: Don't call updateDockVisibility() here - AppDelegate already set the
        // activation policy. Only apply dock visibility changes when user toggles the setting.
    }

    private func preventTerminationOnWindowClose() {
        // Set up AppKit bridge to prevent termination when window closes
        AppKitBridge.shared.setup()

        // Register for window close notification
        NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.windowScene = nil
            self?.isWindowOpen = false
        }
    }

    func updateVisibility() {
        if SettingsManager.shared.showMenuBarIcon {
            if statusItem == nil {
                createStatusItem()
            }
        } else {
            removeStatusItem()
        }
    }

    func updateDockVisibility() {
        AppKitBridge.shared.setDockIconVisible(SettingsManager.shared.showDockIcon)
    }

    func windowClosed() {
        isWindowOpen = false
    }

    func windowOpened() {
        isWindowOpen = true
    }

    private func createStatusItem() {
        guard let statusBarClass = NSClassFromString("NSStatusBar"),
              let statusBar = statusBarClass.value(forKey: "systemStatusBar") as? NSObject else { return }

        let length = CGFloat(-1) // NSVariableStatusItemLength
        let statusItemSel = NSSelectorFromString("statusItemWithLength:")
        guard let item = statusBar.perform(statusItemSel, with: length)?.takeUnretainedValue() else { return }

        statusItem = item

        // Set button image (SF Symbol house)
        if let button = item.value(forKey: "button") as? NSObject {
            // Create NSImage from SF Symbol
            if let imageClass = NSClassFromString("NSImage") as? NSObject.Type {
                let symbolSelector = NSSelectorFromString("imageWithSystemSymbolName:accessibilityDescription:")
                if let image = (imageClass as AnyObject).perform(symbolSelector, with: "house.fill", with: "Home")?.takeUnretainedValue() as? NSObject {
                    // Set as template so it adapts to menu bar appearance
                    image.setValue(true, forKey: "template")
                    button.setValue(image, forKey: "image")
                }
            }
        }

        // Create menu using initWithTitle:action:keyEquivalent: which properly sets action
        guard let menuClass = NSClassFromString("NSMenu") as? NSObject.Type,
              let menuItemClass = NSClassFromString("NSMenuItem") else { return }

        let newMenu = menuClass.init()
        menu = newMenu
        newMenu.setValue(false, forKey: "autoenablesItems")
        newMenu.setValue(self, forKey: "delegate")

        // Create menu items using the proper initializer
        let addItemSel = NSSelectorFromString("addItem:")

        // Header item (disabled)
        if let headerItem = createMenuItem(title: "HomeMCPBridge", action: nil, keyEquivalent: "") {
            headerItem.setValue(false, forKey: "enabled")
            newMenu.perform(addItemSel, with: headerItem)
        }

        // Separator
        if let sep = (menuItemClass as AnyObject).perform(NSSelectorFromString("separatorItem"))?.takeUnretainedValue() {
            newMenu.perform(addItemSel, with: sep)
        }

        // Open item - tag 1
        if let openItem = createMenuItem(title: "Open", action: nil, keyEquivalent: "") {
            openItem.setValue(1, forKey: "tag")
            newMenu.perform(addItemSel, with: openItem)
        }

        // Copy Config item - tag 2
        if let copyItem = createMenuItem(title: "Copy MCP Config", action: nil, keyEquivalent: "") {
            copyItem.setValue(2, forKey: "tag")
            newMenu.perform(addItemSel, with: copyItem)
        }

        // Separator
        if let sep = (menuItemClass as AnyObject).perform(NSSelectorFromString("separatorItem"))?.takeUnretainedValue() {
            newMenu.perform(addItemSel, with: sep)
        }

        // Quit item - tag 3
        if let quitItem = createMenuItem(title: "Quit", action: nil, keyEquivalent: "q") {
            quitItem.setValue(3, forKey: "tag")
            newMenu.perform(addItemSel, with: quitItem)
        }

        item.setValue(newMenu, forKey: "menu")

        // Set up the menu actions with our runtime-created target
        setupMenuActions()
    }

    private func createMenuItem(title: String, action: Selector?, keyEquivalent: String) -> NSObject? {
        guard let itemClass = NSClassFromString("NSMenuItem") else { return nil }

        // Use alloc + init and then set properties
        guard let allocated = (itemClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject else { return nil }

        _ = allocated.perform(NSSelectorFromString("init"))
        allocated.setValue(title, forKey: "title")
        allocated.setValue(keyEquivalent, forKey: "keyEquivalent")
        allocated.setValue(true, forKey: "enabled")

        return allocated
    }

    private func removeStatusItem() {
        guard let item = statusItem,
              let statusBarClass = NSClassFromString("NSStatusBar"),
              let statusBar = statusBarClass.value(forKey: "systemStatusBar") as? NSObject else { return }

        statusBar.perform(NSSelectorFromString("removeStatusItem:"), with: item)
        statusItem = nil
        menu = nil
    }

    // NSMenuDelegate method - called when user clicks a menu item
    // We handle actions here instead of via target/action
    @objc func menuWillOpen(_ menu: NSObject) {
        log("Menu will open")
    }

    // This is called via delegate when menu needs to highlight
    @objc func menu(_ menu: NSObject, willHighlightItem item: NSObject?) {
        // Optional: handle highlighting
    }

    // Handle menu item selection via notification or by implementing menuDidClose
    @objc func menuDidClose(_ menu: NSObject) {
        // Check which item was selected by looking at highlightedItem
        // This doesn't work well, so we'll use a different approach
    }

    // Public methods
    func doShowWindow() {
        log("Opening window...")

        // First check if we have an active window scene
        if let scene = windowScene {
            UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)
            return
        }

        // Look for an existing session we can reactivate
        for session in UIApplication.shared.openSessions {
            if session.configuration.name == "Default" {
                UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil) { error in
                    log("Failed to reactivate session: \(error.localizedDescription)")
                }
                return
            }
        }

        // Create a new scene session
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
            log("Failed to open window: \(error.localizedDescription)")
        }
    }

    func doCopyConfig() {
        let execPath = Bundle.main.executablePath ?? "/Applications/HomeMCPBridge.app/Contents/MacOS/HomeMCPBridge"
        let config = """
        {
          "mcpServers": {
            "homekit": {
              "command": "\(execPath)",
              "args": []
            }
          }
        }
        """
        UIPasteboard.general.string = config
        log("MCP configuration copied to clipboard")
    }

    func doQuit() {
        log("Quitting...")
        exit(0)
    }
}

// We need to add the action methods dynamically to a class that AppKit can call
// Create an AppKit-compatible target for menu actions
private var menuActionHandlerClass: AnyClass? = {
    let className = "MenuActionTarget"

    // Check if class already exists
    if let existingClass = NSClassFromString(className) {
        return existingClass
    }

    // Create a new Objective-C class at runtime
    guard let superclass = NSClassFromString("NSObject"),
          let newClass = objc_allocateClassPair(superclass, className, 0) else {
        return nil
    }

    // Add action methods
    let openBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doShowWindow()
    }
    let openImp = imp_implementationWithBlock(openBlock)
    class_addMethod(newClass, NSSelectorFromString("openWindow:"), openImp, "v@:@")

    let copyBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doCopyConfig()
    }
    let copyImp = imp_implementationWithBlock(copyBlock)
    class_addMethod(newClass, NSSelectorFromString("copyConfig:"), copyImp, "v@:@")

    let quitBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doQuit()
    }
    let quitImp = imp_implementationWithBlock(quitBlock)
    class_addMethod(newClass, NSSelectorFromString("quitApp:"), quitImp, "v@:@")

    objc_registerClassPair(newClass)
    return newClass
}()

private var menuActionTarget: AnyObject? = {
    guard let handlerClass = menuActionHandlerClass as? NSObject.Type else { return nil }
    return handlerClass.init()
}()

// Extension to set up menu items with the runtime-created target
extension MenuBarManager {
    func setupMenuActions() {
        guard let menu = self.menu,
              let target = menuActionTarget else { return }

        // Get menu items array using itemArray property
        guard let items = menu.value(forKey: "itemArray") as? [NSObject] else { return }

        for item in items {
            let tag = (item.value(forKey: "tag") as? Int) ?? 0

            switch tag {
            case 1: // Open
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("openWindow:"))
            case 2: // Copy Config
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("copyConfig:"))
            case 3: // Quit
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("quitApp:"))
            default:
                break
            }
        }
    }

    private func setAction(on item: NSObject, selector: Selector) {
        // Use objc_msgSend to set the action properly
        typealias SetActionFunc = @convention(c) (AnyObject, Selector, Selector) -> Void

        let setActionSel = NSSelectorFromString("setAction:")
        guard let method = class_getInstanceMethod(type(of: item), setActionSel) else { return }

        let imp = method_getImplementation(method)
        let setAction = unsafeBitCast(imp, to: SetActionFunc.self)
        setAction(item, setActionSel, selector)
    }
}
#endif

// MARK: - Scene Delegate (for Mac Catalyst)

#if targetEnvironment(macCatalyst)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        // Configure window with tab-based navigation
        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = MainTabController()
        window?.makeKeyAndVisible()

        // Set window size constraints for sidebar layout
        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 700, height: 550)
        windowScene.sizeRestrictions?.maximumSize = CGSize(width: 1200, height: 900)

        // Set window title
        windowScene.title = "HomeMCPBridge"

        // Set up menu bar and status item
        MenuBarManager.shared.setup(windowScene: windowScene)

        // Build menu bar
        UIMenuSystem.main.setNeedsRebuild()

        // Activate the app so it becomes frontmost and shows menu bar
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            AppKitBridge.shared.activateApp()
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Window was closed - update menu bar to show "Open" instead of "Show Window"
        MenuBarManager.shared.windowClosed()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        MenuBarManager.shared.windowOpened()
        // Ensure app is activated when window becomes active
        AppKitBridge.shared.activateApp()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)

        guard builder.system == .main else { return }

        // Remove unwanted menus
        builder.remove(menu: .format)

        // === App Menu (HomeMCPBridge) ===
        // Add Preferences to app menu
        let preferencesAction = UIKeyCommand(
            title: "Settings…",
            image: UIImage(systemName: "gear"),
            action: #selector(openPreferences),
            input: ",",
            modifierFlags: .command
        )

        let aboutAction = UIAction(title: "About HomeMCPBridge", image: UIImage(systemName: "info.circle")) { _ in
            self.showAbout()
        }

        let appMenuItems = UIMenu(title: "", options: .displayInline, children: [aboutAction, preferencesAction])
        builder.insertSibling(appMenuItems, afterMenu: .about)

        // === File Menu ===
        let copyConfigAction = UIAction(
            title: "Copy MCP Configuration",
            image: UIImage(systemName: "doc.on.doc"),
            identifier: nil
        ) { _ in
            MenuBarManager.shared.doCopyConfig()
        }

        let exportLogAction = UIAction(
            title: "Export Log…",
            image: UIImage(systemName: "square.and.arrow.up"),
            identifier: nil
        ) { _ in
            self.exportLog()
        }

        let fileMenuItems = UIMenu(title: "", options: .displayInline, children: [copyConfigAction, exportLogAction])
        builder.insertChild(fileMenuItems, atStartOfMenu: .file)

        // === Edit Menu ===
        let openLoginItemsAction = UIAction(
            title: "Add to Login Items…",
            image: UIImage(systemName: "person.badge.plus"),
            identifier: nil
        ) { _ in
            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                UIApplication.shared.open(url)
            }
        }

        let editMenuItems = UIMenu(title: "", options: .displayInline, children: [openLoginItemsAction])
        builder.insertChild(editMenuItems, atEndOfMenu: .edit)

        // === View Menu ===
        let toggleStatusBarAction = UIAction(
            title: SettingsManager.shared.showMenuBarIcon ? "Hide Status Bar Icon" : "Show Status Bar Icon",
            image: UIImage(systemName: "menubar.rectangle"),
            identifier: nil
        ) { _ in
            SettingsManager.shared.showMenuBarIcon.toggle()
            MenuBarManager.shared.updateVisibility()
            UIMenuSystem.main.setNeedsRebuild()
        }

        let toggleDockIconAction = UIAction(
            title: SettingsManager.shared.showDockIcon ? "Hide Dock Icon" : "Show Dock Icon",
            image: UIImage(systemName: "dock.rectangle"),
            identifier: nil
        ) { _ in
            SettingsManager.shared.showDockIcon.toggle()
            MenuBarManager.shared.updateDockVisibility()
            UIMenuSystem.main.setNeedsRebuild()
        }

        let viewMenuItems = UIMenu(title: "", options: .displayInline, children: [toggleStatusBarAction, toggleDockIconAction])
        builder.insertChild(viewMenuItems, atEndOfMenu: .view)

        // === Help Menu ===
        let helpAction = UIAction(title: "HomeMCPBridge Help", image: UIImage(systemName: "questionmark.circle")) { _ in
            if let url = URL(string: "https://github.com/coalsi/HomeMCPBridge") {
                UIApplication.shared.open(url)
            }
        }

        let helpMenuItems = UIMenu(title: "", options: .displayInline, children: [helpAction])
        builder.replaceChildren(ofMenu: .help) { _ in [helpMenuItems] }
    }

    @objc func openPreferences() {
        // Switch to Status tab (which has settings)
        if let tabController = window?.rootViewController as? MainTabController {
            tabController.selectedIndex = 0  // Status tab
        }
        window?.makeKeyAndVisible()
        AppKitBridge.shared.activateApp()
    }

    func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

        let alert = UIAlertController(
            title: "HomeMCPBridge",
            message: "Version \(version) (\(build))\n\nNative macOS HomeKit integration for AI assistants via the Model Context Protocol.\n\n© 2024 HomeMCPBridge",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        window?.rootViewController?.present(alert, animated: true)
    }

    func exportLog() {
        let logEntries = ActivityLog.shared.getEntries()
        let logContent = logEntries.joined(separator: "\n")
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("HomeMCPBridge.log")
        try? logContent.write(to: tempURL, atomically: true, encoding: String.Encoding.utf8)

        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = window?.rootViewController?.view
            popover.sourceRect = CGRect(x: 100, y: 100, width: 1, height: 1)
        }
        window?.rootViewController?.present(activityVC, animated: true)
    }
}
#endif

// MARK: - App Delegate

class AppDelegate: UIResponder, UIApplicationDelegate {
    let homeKit = HomeKitManager.shared
    let server = MCPServer()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        log("HomeMCPBridge v2.0.0 starting...")

        #if targetEnvironment(macCatalyst)
        // CRITICAL: Set activation policy to Regular immediately so app appears in app switcher
        // This must happen before any UI is shown
        makeRegularApp()
        #endif

        // Start serving once HomeKit has delivered its homes
        homeKit.waitUntilReady {
            log("HomeKit initialized with \(self.homeKit.deviceCount) devices")

            // Subscribe to motion and contact events after HomeKit is ready
            MotionSensorManager.shared.subscribeToEvents()
            ContactSensorManager.shared.subscribeToEvents()
            log("Motion and contact event subscriptions initialized")

            // Start MCP server on background thread
            DispatchQueue.global(qos: .userInitiated).async {
                self.server.run()
            }
        }

        return true
    }

    #if targetEnvironment(macCatalyst)
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Window was closed - don't quit, just update state
        MenuBarManager.shared.windowClosed()
    }

    /// Makes the app a regular macOS app that appears in the Dock and App Switcher
    private func makeRegularApp() {
        guard let nsAppClass = NSClassFromString("NSApplication"),
              let sharedApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject else {
            return
        }

        // NSApplicationActivationPolicyRegular = 0 (normal app with dock icon and menu bar)
        // NSApplicationActivationPolicyAccessory = 1 (no dock icon, menu bar only when active)
        // NSApplicationActivationPolicyProhibited = 2 (background only, no UI)
        let regularPolicy = 0

        let selector = NSSelectorFromString("setActivationPolicy:")
        if sharedApp.responds(to: selector) {
            // Use NSInvocation-style call for Int parameter
            typealias SetPolicyFunc = @convention(c) (NSObject, Selector, Int) -> Bool
            let method = class_getInstanceMethod(type(of: sharedApp), selector)!
            let impl = method_getImplementation(method)
            let setPolicy = unsafeBitCast(impl, to: SetPolicyFunc.self)
            _ = setPolicy(sharedApp, selector, regularPolicy)
            log("Set app to regular activation policy (appears in Dock/App Switcher)")
        }

        // Also activate the app to bring it to front
        let activateSelector = NSSelectorFromString("activateIgnoringOtherApps:")
        if sharedApp.responds(to: activateSelector) {
            sharedApp.perform(activateSelector, with: true)
        }
    }
    #endif

    // This is called by the NSApplicationDelegate bridge to prevent quitting when window closes
    @objc func applicationShouldTerminateAfterLastWindowClosed(_ sender: Any) -> Bool {
        return false
    }
}

// MARK: - Main

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self)
)
