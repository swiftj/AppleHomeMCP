import Foundation

// MARK: - Device Summary (for the Devices tab)

struct DeviceSummary {
    let id: String
    let name: String
    let room: String?
    let type: String
    let isReachable: Bool
}

extension HomeKitManager {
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
