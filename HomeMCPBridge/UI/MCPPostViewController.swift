import Foundation
import UIKit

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
