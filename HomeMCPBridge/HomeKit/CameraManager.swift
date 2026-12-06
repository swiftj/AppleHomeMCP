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
