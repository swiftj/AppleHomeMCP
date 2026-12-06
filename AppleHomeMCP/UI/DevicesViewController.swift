import Foundation
import UIKit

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
