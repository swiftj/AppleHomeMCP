import Foundation
import HomeKit

/// Records every state change HomeKit reports into the event database (`EventStore`):
/// characteristic changes, reachability, accessories added and removed, and scene and
/// automation runs. It is the delegate of every home and accessory.
///
/// Only one process records at a time. A second copy of the app (two MCP clients) finds
/// the lock taken and only reads.
final class HomeRecorder: NSObject, HMAccessoryDelegate, HMHomeDelegate {
    static let shared = HomeRecorder()

    private(set) var store: EventStore?
    /// True when this process holds the recording lock and is writing events.
    private(set) var isRecording = false
    /// Why the store could not be opened or started, if it could not.
    private(set) var openError: String?

    let tracker = SelfWriteTracker()
    private let throttle = EventThrottle()
    private var lockDescriptor: Int32 = -1
    private var heartbeat: Timer?
    /// The last value seen of each characteristic, by its id, to give each event its old value.
    private var lastValues: [UUID: RecordedValue] = [:]
    private var sceneRuns: [UUID: Date] = [:]
    private var automationRuns: [UUID: Date] = [:]

    private var homes: [HMHome] { HomeKitManager.shared.homeManager.homes }

    static var folder: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("AppleHomeMCP", isDirectory: true)
    }

    // MARK: - Starting and stopping

    /// Opens the database and, when no other copy of the app is recording, starts
    /// recording. Call on the main thread once HomeKit has delivered its homes.
    func start() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        do {
            store = try EventStore(path: Self.folder.appendingPathComponent("events.sqlite").path)
        } catch {
            openError = error.localizedDescription
            log("Event recorder: could not open the database: \(error.localizedDescription)")
            return
        }

        lockDescriptor = open(Self.folder.appendingPathComponent("recorder.lock").path, O_CREAT | O_RDWR, 0o644)
        guard lockDescriptor >= 0, flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            log("Event recorder: another copy of the app is recording; this one only reads")
            return
        }

        do {
            try store?.startSession()
            let pruned = try store?.pruneExpired() ?? 0
            if pruned > 0 { log("Event recorder: dropped \(pruned) events past retention") }
        } catch {
            openError = error.localizedDescription
            log("Event recorder: could not start: \(error.localizedDescription)")
            return
        }
        isRecording = true

        for home in homes {
            home.delegate = self
            home.accessories.forEach(watch)
            for scene in home.actionSets { sceneRuns[scene.uniqueIdentifier] = scene.lastExecutionDate }
            for trigger in home.triggers { automationRuns[trigger.uniqueIdentifier] = trigger.lastFireDate }
        }
        heartbeat = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
        log("Event recorder: recording \(lastValues.count) characteristics")
    }

    /// Marks the recording as stopped now, so the time after it counts as a gap.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        heartbeat?.invalidate()
        try? store?.stopSession()
    }

    private func watch(_ accessory: HMAccessory) {
        accessory.delegate = self
        for service in accessory.services {
            for characteristic in service.characteristics {
                if characteristic.properties.contains(HMCharacteristicPropertyReadable) {
                    lastValues[characteristic.uniqueIdentifier] = RecordedValue(characteristic.value)
                }
                if accessory.isReachable, characteristic.properties.contains(HMCharacteristicPropertySupportsEventNotification),
                   !characteristic.isNotificationEnabled {
                    characteristic.enableNotification(true) { _ in }
                }
            }
        }
    }

    private func tick() {
        try? store?.heartbeat()
        checkRuns()
    }

    /// HomeKit has no callback for a scene or automation running, only the date of the
    /// last run. Compare it with the one seen before.
    private func checkRuns() {
        for home in homes {
            for scene in home.actionSets {
                guard let date = scene.lastExecutionDate, date != sceneRuns[scene.uniqueIdentifier] else { continue }
                let known = sceneRuns.keys.contains(scene.uniqueIdentifier)
                sceneRuns[scene.uniqueIdentifier] = date
                if known { record(RecordedEvent(time: date, kind: .sceneRun, home: home.name, newValue: .string(scene.name))) }
            }
            for trigger in home.triggers {
                guard let date = trigger.lastFireDate, date != automationRuns[trigger.uniqueIdentifier] else { continue }
                let known = automationRuns.keys.contains(trigger.uniqueIdentifier)
                automationRuns[trigger.uniqueIdentifier] = date
                if known { record(RecordedEvent(time: date, kind: .automationRun, home: home.name, newValue: .string(trigger.name))) }
            }
        }
    }

    // MARK: - Recording

    private func record(_ event: RecordedEvent) {
        guard isRecording else { return }
        do {
            try store?.record(event)
        } catch {
            log("Event recorder: write failed: \(error.localizedDescription)")
        }
    }

    private func home(of accessory: HMAccessory) -> HMHome? {
        homes.first { $0.accessories.contains(accessory) }
    }

    private func event(for characteristic: HMCharacteristic, service: HMService, accessory: HMAccessory,
                       old: RecordedValue, new: RecordedValue, source: EventSource) -> RecordedEvent {
        RecordedEvent(time: Date(), kind: .characteristic, home: home(of: accessory)?.name, room: accessory.room?.name,
                      accessoryID: accessory.uniqueIdentifier.uuidString, accessoryName: accessory.name,
                      service: HAPCatalogue.serviceName(for: service.serviceType), serviceID: service.uniqueIdentifier.uuidString,
                      characteristic: characteristic.characteristicType, oldValue: old, newValue: new, source: source)
    }

    /// A write this server just made. HomeKit does not always report an app's own writes
    /// back to it, so the write is recorded here and a report of it, if one comes, is dropped.
    func recordOwnWrite(_ characteristic: HMCharacteristic, value: Any?) {
        guard isRecording, let service = characteristic.service, let accessory = service.accessory else { return }
        let new = RecordedValue(value)
        let old = lastValues[characteristic.uniqueIdentifier] ?? .null
        lastValues[characteristic.uniqueIdentifier] = new
        tracker.register(accessoryID: accessory.uniqueIdentifier.uuidString, serviceID: service.uniqueIdentifier.uuidString,
                         characteristic: characteristic.characteristicType, value: new)
        record(event(for: characteristic, service: service, accessory: accessory, old: old, new: new, source: .own))
    }

    /// A scene this server ran.
    func recordOwnSceneRun(_ scene: HMActionSet, in home: HMHome) {
        // The date HomeKit reports for this run must not be recorded again as an external one.
        sceneRuns[scene.uniqueIdentifier] = scene.lastExecutionDate
        record(RecordedEvent(time: Date(), kind: .sceneRun, home: home.name, newValue: .string(scene.name), source: .own))
    }

    // MARK: - HMAccessoryDelegate

    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        guard !(characteristic.value is Data) else { return }   // TLV blobs say nothing as history
        let new = RecordedValue(characteristic.value)
        let accessoryID = accessory.uniqueIdentifier.uuidString, serviceID = service.uniqueIdentifier.uuidString
        if tracker.source(accessoryID: accessoryID, serviceID: serviceID,
                          characteristic: characteristic.characteristicType, value: new) == .own {
            return   // already recorded by recordOwnWrite
        }
        let old = lastValues[characteristic.uniqueIdentifier] ?? .null
        lastValues[characteristic.uniqueIdentifier] = new
        guard throttle.shouldRecord(accessoryID: accessoryID, serviceID: serviceID,
                                    characteristic: characteristic.characteristicType) else { return }
        record(event(for: characteristic, service: service, accessory: accessory, old: old, new: new, source: .external))
    }

    func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        record(RecordedEvent(time: Date(), kind: .reachability, home: home(of: accessory)?.name, room: accessory.room?.name,
                             accessoryID: accessory.uniqueIdentifier.uuidString, accessoryName: accessory.name,
                             oldValue: .bool(!accessory.isReachable), newValue: .bool(accessory.isReachable)))
        if isRecording, accessory.isReachable { watch(accessory) }
    }

    func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        if isRecording { watch(accessory) }
    }

    // MARK: - HMHomeDelegate

    func home(_ home: HMHome, didAdd accessory: HMAccessory) {
        record(RecordedEvent(time: Date(), kind: .accessoryAdded, home: home.name, room: accessory.room?.name,
                             accessoryID: accessory.uniqueIdentifier.uuidString, accessoryName: accessory.name))
        if isRecording { watch(accessory) }
    }

    func home(_ home: HMHome, didRemove accessory: HMAccessory) {
        record(RecordedEvent(time: Date(), kind: .accessoryRemoved, home: home.name,
                             accessoryID: accessory.uniqueIdentifier.uuidString, accessoryName: accessory.name))
    }
}
