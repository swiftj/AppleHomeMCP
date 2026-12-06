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
