import Foundation
import HomeKit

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
            // HomeKit's public API gives a snapshot no image data, only something an
            // HMCameraView can show. Upstream reached for private keys here; asking for
            // one that does not exist raises and takes the whole server down, so check first.
            let sourceKey = "source", urlKey = "streamURL"
            if snapshot.responds(to: NSSelectorFromString(sourceKey)),
               let source = snapshot.value(forKey: sourceKey) as? NSObject,
               source.responds(to: NSSelectorFromString(urlKey)),
               let url = source.value(forKey: urlKey) as? URL,
               let imageData = try? Data(contentsOf: url) {
                continuation.resume(returning: imageData)
            } else {
                continuation.resume(throwing: CameraError.snapshotUnreadable)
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
    case snapshotUnreadable
    case noImageData
    case timeout

    var errorDescription: String? {
        switch self {
        case .cameraNotFound(let name): return "Camera not found: \(name)"
        case .cameraNotReachable: return "Camera is not reachable"
        case .snapshotNotSupported: return "Camera does not support snapshots"
        case .snapshotUnreadable: return "The snapshot was taken, but HomeKit gives this app no way to read its image data"
        case .noImageData: return "No image data received"
        case .timeout: return "Snapshot request timed out"
        }
    }
}
