import Foundation
import HomeKit

/// What the tool files share: device resolution, error translation, and the change log
/// every write is recorded in.
enum ToolSupport {
    /// Resolves the device a call addresses. `service` is left to the caller, which may
    /// match it against every service rather than only the controllable ones.
    @MainActor
    static func resolve(_ arguments: [String: Any]) throws -> ResolvedDevice {
        var addressing = arguments
        addressing.removeValue(forKey: "service")
        return try HomeKitManager.shared.deviceResolver().resolve(DeviceSelector(arguments: addressing))
    }

    /// Runs `body` on the main actor and turns core errors into tool errors.
    static func perform<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw toolError(error)
        }
    }

    static func toolError(_ error: Error) -> MCPToolError {
        switch error {
        case let error as MCPToolError: return error
        case let error as AddressingError: return MCPToolError(error.message, extra: error.fields)
        case let error as CharacteristicError: return MCPToolError(error.message, extra: error.fields)
        case let error as DeviceError: return MCPToolError(error.message, extra: error.fields)
        case let error as SceneError: return MCPToolError(error.message, extra: error.fields)
        case let error as TVError: return MCPToolError(error.message, extra: error.fields)
        case let error as BatchError: return MCPToolError(error.message, extra: error.fields)
        case let error as ClimateError: return MCPToolError(error.message, extra: error.fields)
        case let error as AutomationError: return MCPToolError(error.message, extra: error.fields)
        case let error as HousekeepingError: return MCPToolError(error.message, extra: error.fields)
        default: return MCPToolError(error.localizedDescription)
        }
    }

    // MARK: - Write audit

    /// Every write the server makes or refuses, as JSON Lines in Application Support.
    static let changeLog: ChangeLog = {
        let folder = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("AppleHomeMCP", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ChangeLog(url: folder.appendingPathComponent("changes.jsonl"))
    }()

    /// Runs one write and records the outcome in the change log. It restricts nothing.
    /// `body` returns the result of `CharacteristicAccess.write` (or the same keys).
    static func audited(tool: String, arguments: [String: Any], characteristic: String?,
                        _ body: @MainActor () async throws -> [String: Any]) async throws -> [String: Any] {
        do {
            let result = try await body()
            record(ChangeLogEntry(
                time: Date(), tool: tool,
                deviceID: result["id"] as? String, deviceName: result["device"] as? String,
                service: result["service"] as? String,
                characteristic: result["characteristic"] as? String ?? characteristic,
                oldValue: JSONScalar(any: result["previous"]) ?? .null,
                newValue: JSONScalar(any: result["requested"]) ?? .null,
                result: .success))
            return result
        } catch {
            let translated = toolError(error)
            // A HomeKit error means the write was attempted; anything else was stopped before the device.
            let attempted = !(error is MCPToolError || error is AddressingError || error is CharacteristicError
                || error is SceneError || error is TVError)
            record(ChangeLogEntry(
                time: Date(), tool: tool,
                deviceID: arguments["id"] as? String, deviceName: arguments["name"] as? String,
                characteristic: characteristic,
                newValue: JSONScalar(any: arguments["value"]) ?? .null,
                result: attempted ? .failed : .refused, error: translated.message))
            throw translated
        }
    }

    /// Runs a change that is not one characteristic write (a scene run or edit) and
    /// records it in the change log under the name of what it changed.
    static func logged(tool: String, subject: String?, detail: String? = nil,
                       _ body: @MainActor () async throws -> [String: Any]) async throws -> [String: Any] {
        do {
            let result = try await body()
            record(ChangeLogEntry(time: Date(), tool: tool, deviceID: result["sceneId"] as? String ?? result["id"] as? String,
                                  deviceName: result["scene"] as? String ?? result["name"] as? String ?? subject,
                                  characteristic: detail, result: .success))
            return result
        } catch {
            let translated = toolError(error)
            let attempted = !(error is MCPToolError || error is AddressingError || error is CharacteristicError || error is SceneError
                              || error is AutomationError || error is HousekeepingError)
            record(ChangeLogEntry(time: Date(), tool: tool, deviceName: subject, characteristic: detail,
                                  result: attempted ? .failed : .refused, error: translated.message))
            throw translated
        }
    }

    /// Records a batch: one entry per characteristic write that was sent, and one per
    /// device that failed, was unreachable or was skipped.
    static func recordBatch(tool: String, devices: [[String: Any]]) {
        for device in devices {
            let id = device["id"] as? String, name = device["name"] as? String, service = device["service"] as? String
            let writes = device["writes"] as? [[String: Any]] ?? []
            if device["status"] as? String == "succeeded", !writes.isEmpty {
                for write in writes {
                    record(ChangeLogEntry(time: Date(), tool: tool, deviceID: id, deviceName: name, service: service,
                                          characteristic: write["characteristic"] as? String,
                                          oldValue: JSONScalar(any: write["previous"]) ?? .null,
                                          newValue: JSONScalar(any: write["requested"]) ?? .null, result: .success))
                }
            } else {
                // Only a device that reached the executor carries `action`: a timeout or a
                // HomeKit error there means it was asked. The rest were stopped while planning.
                let attempted = device["status"] as? String == "failed" && device["action"] != nil
                record(ChangeLogEntry(time: Date(), tool: tool, deviceID: id, deviceName: name, service: service,
                                      characteristic: device["action"] as? String,
                                      result: attempted ? .failed : .refused,
                                      error: device["error"] as? String ?? device["message"] as? String))
            }
        }
    }

    /// Records a result made of several field writes on one device (`set_climate`):
    /// one entry per field, successful or failed.
    static func recordFields(tool: String, result: [String: Any]) {
        for field in result["fields"] as? [[String: Any]] ?? [] {
            let succeeded = field["success"] as? Bool == true
            record(ChangeLogEntry(time: Date(), tool: tool, deviceID: result["id"] as? String,
                                  deviceName: result["name"] as? String, service: result["service"] as? String,
                                  characteristic: field["characteristic"] as? String,
                                  oldValue: JSONScalar(any: field["previous"]) ?? .null,
                                  newValue: JSONScalar(any: field["written"] ?? field["value"]) ?? .null,
                                  result: succeeded ? .success : .failed, error: field["error"] as? String))
        }
    }

    /// Records a call that failed: stopped before anything reached a device, or (`attempted`) refused by it.
    static func recordRefusal(tool: String, arguments: [String: Any], error: String,
                              detail: String? = nil, attempted: Bool = false) {
        record(ChangeLogEntry(time: Date(), tool: tool, deviceID: arguments["id"] as? String,
                              deviceName: arguments["name"] as? String, characteristic: detail,
                              result: attempted ? .failed : .refused, error: error))
    }

    private static func record(_ entry: ChangeLogEntry) {
        do {
            try changeLog.append(entry)
        } catch {
            log("Change log write failed: \(error.localizedDescription)")
        }
    }
}
