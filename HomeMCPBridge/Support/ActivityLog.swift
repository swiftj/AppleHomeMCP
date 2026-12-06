import Foundation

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
