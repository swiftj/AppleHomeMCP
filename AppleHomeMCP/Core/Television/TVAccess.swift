import Foundation

/// A television: an accessory with a Television service, its inputs (InputSource
/// services) and, when it has one, its speaker.
struct Television {
    let home: HomeModel
    let accessory: AccessoryModel
    let service: ServiceModel

    var device: ResolvedDevice { ResolvedDevice(home: home, accessory: accessory, service: nil) }
}

struct TVInput {
    let service: ServiceModel
    /// The value `ActiveIdentifier` takes to select this input.
    let identifier: Int?
    let name: String
    let type: String?
    let configured: Bool
    let hidden: Bool

    var dictionary: [String: Any] {
        var result: [String: Any] = ["name": name, "identifier": identifier ?? NSNull(), "configured": configured, "hidden": hidden]
        if let type { result["type"] = type }
        return result
    }
}

enum TVError: Error, LocalizedError {
    case notATelevision(String)
    case missing(what: String, device: String)
    case inputNotFound(String, available: [[String: Any]])
    case ambiguousInput(String, matches: [[String: Any]])
    case unknownKey(String, valid: [String])
    case invalidArgument(String)

    var message: String {
        switch self {
        case .notATelevision(let name): return "'\(name)' is not a television"
        case .missing(let what, let device): return "'\(device)' has no \(what)"
        case .inputNotFound(let query, _): return "Input not found: \(query)"
        case .ambiguousInput(let query, let matches): return "\(matches.count) inputs match '\(query)'; use the identifier"
        case .unknownKey(let key, let valid): return "Unknown key '\(key)'. Valid keys: \(valid.joined(separator: ", "))"
        case .invalidArgument(let reason): return reason
        }
    }

    var fields: [String: Any] {
        switch self {
        case .inputNotFound(_, let available): return ["inputs": available]
        case .ambiguousInput(_, let matches): return ["inputs": matches]
        case .unknownKey(_, let valid): return ["validKeys": valid]
        case .notATelevision, .missing, .invalidArgument: return [:]
        }
    }

    var errorDescription: String? { message }
}

/// The logic behind the TV tools (roadmap item 2). Every write goes through
/// `CharacteristicAccess.write`, so each is validated and read back.
@MainActor
enum TVAccess {
    // MARK: - Finding

    private static func uuid(service name: String) -> String? {
        HAPCatalogue.service(named: name).map { HAPUUID.normalize($0.uuid) }
    }

    private static func services(_ name: String, of accessory: AccessoryModel) -> [ServiceModel] {
        guard let wanted = uuid(service: name) else { return [] }
        return accessory.services.filter { HAPUUID.normalize($0.typeUUID) == wanted }
    }

    private static func characteristic(_ name: String, in service: ServiceModel) -> CharacteristicModel? {
        guard let wanted = HAPCatalogue.characteristic(named: name).map({ HAPUUID.normalize($0.uuid) }) else { return nil }
        return service.characteristics.first { HAPUUID.normalize($0.typeUUID) == wanted }
    }

    private static func int(_ name: String, in service: ServiceModel) -> Int? {
        (characteristic(name, in: service)?.value as? NSNumber)?.intValue
    }

    private static func label(_ name: String, in service: ServiceModel) -> String? {
        guard let value = int(name, in: service) else { return nil }
        return HAPCatalogue.characteristic(named: name)?.label(for: value) ?? String(value)
    }

    /// Every television in the given homes.
    static func televisions(in homes: [HomeModel]) -> [Television] {
        homes.flatMap { home in
            home.accessories.compactMap { accessory in
                services("Television", of: accessory).first.map { Television(home: home, accessory: accessory, service: $0) }
            }
        }
    }

    /// The television a resolved device is, or an error saying it is not one.
    static func television(_ device: ResolvedDevice) throws -> Television {
        guard let service = services("Television", of: device.accessory).first else {
            throw TVError.notATelevision(device.accessory.name)
        }
        return Television(home: device.home, accessory: device.accessory, service: service)
    }

    static func inputs(of tv: Television) -> [TVInput] {
        services("InputSource", of: tv.accessory).map { service in
            let configuredName = (characteristic("ConfiguredName", in: service)?.value as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return TVInput(
                service: service,
                identifier: int("Identifier", in: service),
                name: (configuredName?.isEmpty == false ? configuredName : nil) ?? service.name,
                type: label("InputSourceType", in: service),
                configured: int("IsConfigured", in: service).map { $0 == 1 } ?? true,
                hidden: int("CurrentVisibilityState", in: service) == 1)
        }.sorted { ($0.identifier ?? .max, $0.name) < ($1.identifier ?? .max, $1.name) }
    }

    static func speaker(of tv: Television) -> ServiceModel? {
        services("Speaker", of: tv.accessory).first
    }

    // MARK: - Reading

    /// One row for `list_tvs`, from the values HomeKit has cached.
    static func summary(_ tv: Television) -> [String: Any] {
        var result: [String: Any] = [
            "id": tv.accessory.id,
            "name": tv.accessory.name,
            "home": tv.home.name,
            "room": tv.accessory.room?.name ?? NSNull(),
            "reachable": tv.accessory.isReachable,
            "power": power(of: tv),
            "input": activeInput(of: tv)?.dictionary ?? NSNull()
        ]
        if let manufacturer = tv.accessory.manufacturer { result["manufacturer"] = manufacturer }
        return result
    }

    private static func power(of tv: Television) -> Any {
        int("Active", in: tv.service).map { $0 == 1 ? "on" : "off" } ?? NSNull()
    }

    private static func activeInput(of tv: Television) -> TVInput? {
        guard let active = int("ActiveIdentifier", in: tv.service) else { return nil }
        return inputs(of: tv).first { $0.identifier == active }
    }

    /// The full state for `get_tv_state`, after reading every readable characteristic
    /// fresh. Values that could not be read are the cached ones and `values` says so.
    static func state(of tv: Television) async -> [String: Any] {
        let described = await CharacteristicAccess.describeFresh(tv.device)
        let stale = (described["services"] as? [[String: Any]] ?? [])
            .flatMap { $0["characteristics"] as? [[String: Any]] ?? [] }
            .filter { $0["cached"] as? Bool == true }.count

        var result = summary(tv)
        result["values"] = described["values"] as? String == "fresh" && stale == 0 ? "fresh" : "cached"
        if stale > 0 { result["unreadCharacteristics"] = stale }
        result["activeIdentifier"] = int("ActiveIdentifier", in: tv.service) ?? NSNull()
        result["inputs"] = inputs(of: tv).map(\.dictionary)
        if let media = label("CurrentMediaState", in: tv.service) { result["mediaState"] = media }
        if characteristic("RemoteKey", in: tv.service) != nil { result["remoteKeys"] = keyNames(of: tv) }

        if let speaker = speaker(of: tv) {
            var audio: [String: Any] = [:]
            if let mute = characteristic("Mute", in: speaker)?.value as? NSNumber { audio["mute"] = mute.boolValue }
            if let volume = int("Volume", in: speaker) { audio["volume"] = volume }
            if let control = label("VolumeControlType", in: speaker) { audio["volumeControl"] = control }
            audio["canStep"] = characteristic("VolumeSelector", in: speaker)?.properties.writable ?? false
            audio["canSetVolume"] = characteristic("Volume", in: speaker)?.properties.writable ?? false
            audio["canMute"] = characteristic("Mute", in: speaker)?.properties.writable ?? false
            result["speaker"] = audio
        } else {
            result["speaker"] = NSNull()
        }
        return result
    }

    // MARK: - Writing

    static func setPower(_ on: Bool, on tv: Television) async throws -> [String: Any] {
        guard characteristic("Active", in: tv.service) != nil else {
            throw TVError.missing(what: "power control", device: tv.accessory.name)
        }
        var result = try await CharacteristicAccess.write("Active", value: on ? 1 : 0, on: tv.device, service: tv.service.id)
        result["power"] = on ? "on" : "off"
        return result
    }

    /// Switches input by name (case-insensitive) or by identifier.
    static func setInput(_ query: Any?, on tv: Television) async throws -> [String: Any] {
        let all = inputs(of: tv)
        guard !all.isEmpty, characteristic("ActiveIdentifier", in: tv.service) != nil else {
            throw TVError.missing(what: "selectable inputs", device: tv.accessory.name)
        }
        let input = try match(query, among: all)
        guard let identifier = input.identifier else {
            throw TVError.missing(what: "identifier for input '\(input.name)'", device: tv.accessory.name)
        }
        var result = try await CharacteristicAccess.write("ActiveIdentifier", value: identifier, on: tv.device, service: tv.service.id)
        result["input"] = input.dictionary
        return result
    }

    private static func match(_ query: Any?, among inputs: [TVInput]) throws -> TVInput {
        let text: String
        switch query {
        case let number as NSNumber where !(query is Bool) && !MCPJSON.isBoolean(number):
            if let found = inputs.first(where: { $0.identifier == number.intValue }) { return found }
            text = number.stringValue
        case let string as String:
            text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            throw TVError.invalidArgument("'input' must be an input name or identifier")
        }
        if let identifier = Int(text), let found = inputs.first(where: { $0.identifier == identifier }) { return found }
        let named = inputs.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        switch named.count {
        case 1: return named[0]
        case 0: throw TVError.inputNotFound(text, available: inputs.map(\.dictionary))
        default: throw TVError.ambiguousInput(text, matches: named.map(\.dictionary))
        }
    }

    /// Other spellings a caller might use for a remote key.
    private static let keyAliases: [String: String] = [
        "up": "arrow_up", "down": "arrow_down", "left": "arrow_left", "right": "arrow_right",
        "ok": "select", "enter": "select", "info": "information", "menu": "information",
        "play": "play_pause", "pause": "play_pause", "playpause": "play_pause",
        "ff": "fast_forward", "forward": "fast_forward", "rew": "rewind",
        "next": "next_track", "previous": "previous_track", "prev": "previous_track", "home": "exit"
    ]

    /// The remote keys this TV accepts, by name.
    static func keyNames(of tv: Television) -> [String] {
        guard let entry = HAPCatalogue.characteristic(named: "RemoteKey") else { return [] }
        let allowed = characteristic("RemoteKey", in: tv.service)?.metadata?.validValues
        return entry.enumLabels.keys.sorted()
            .filter { allowed == nil || allowed!.isEmpty || allowed!.contains($0) }
            .compactMap { entry.enumLabels[$0] }
    }

    /// Presses one remote key, `count` times.
    static func sendKey(_ key: String, count: Int = 1, to tv: Television) async throws -> [String: Any] {
        guard characteristic("RemoteKey", in: tv.service) != nil else {
            throw TVError.missing(what: "remote control", device: tv.accessory.name)
        }
        guard (1...20).contains(count) else { throw TVError.invalidArgument("'count' must be between 1 and 20") }
        let normalised = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        let name = keyAliases[normalised] ?? normalised
        let valid = keyNames(of: tv)
        guard valid.contains(name), let value = HAPCatalogue.characteristic(named: "RemoteKey")?.rawValue(forLabel: name) else {
            throw TVError.unknownKey(key, valid: valid)
        }
        for _ in 0..<count {
            _ = try await CharacteristicAccess.write("RemoteKey", value: value, on: tv.device, service: tv.service.id)
        }
        // A key press is write-only: there is nothing to read back.
        return ["success": true, "id": tv.accessory.id, "device": tv.accessory.name, "key": name, "count": count,
                "characteristic": "RemoteKey", "requested": value]
    }

    /// Volume: `up`/`down` in steps, `set` to an absolute level where the TV allows it,
    /// `mute`/`unmute`.
    static func setVolume(_ action: String, level: Int? = nil, steps: Int = 1, on tv: Television) async throws -> [String: Any] {
        guard let speaker = speaker(of: tv) else { throw TVError.missing(what: "speaker", device: tv.accessory.name) }
        func require(_ name: String, _ what: String) throws {
            guard characteristic(name, in: speaker)?.properties.writable == true else {
                throw TVError.missing(what: what, device: tv.accessory.name)
            }
        }
        var result: [String: Any]
        switch action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "up", "down":
            try require("VolumeSelector", "volume step control")
            guard (1...20).contains(steps) else { throw TVError.invalidArgument("'steps' must be between 1 and 20") }
            let value = action.lowercased().contains("up") ? 0 : 1
            for _ in 0..<steps {
                _ = try await CharacteristicAccess.write("VolumeSelector", value: value, on: tv.device, service: speaker.id)
            }
            result = ["success": true, "id": tv.accessory.id, "device": tv.accessory.name, "characteristic": "VolumeSelector",
                      "requested": value, "steps": steps]
        case "set":
            try require("Volume", "absolute volume control (use up or down)")
            guard let level else { throw TVError.invalidArgument("'set' needs 'level' (0-100)") }
            result = try await CharacteristicAccess.write("Volume", value: level, on: tv.device, service: speaker.id)
        case "mute", "unmute":
            try require("Mute", "mute control")
            result = try await CharacteristicAccess.write("Mute", value: action.lowercased() == "mute", on: tv.device, service: speaker.id)
        default:
            throw TVError.invalidArgument("Unknown volume action '\(action)'. Use up, down, set, mute or unmute")
        }
        result["action"] = action.lowercased()
        return result
    }
}
