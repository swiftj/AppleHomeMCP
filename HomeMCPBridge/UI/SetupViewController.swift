import Foundation
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - Setup View Controller

class SetupViewController: UIViewController {
    private var menuBarSwitch: UISwitch?
    private var dockSwitch: UISwitch?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        view.backgroundColor = .systemBackground
        setupUI()
    }

    private func setupUI() {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        var lastView: UIView = contentView
        var lastAnchor = contentView.topAnchor
        let padding: CGFloat = 20

        // MCP Configuration Section
        let mcpHeader = createSectionHeader("MCP Configuration")
        contentView.addSubview(mcpHeader)
        NSLayoutConstraint.activate([
            mcpHeader.topAnchor.constraint(equalTo: lastAnchor, constant: padding),
            mcpHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpHeader.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpHeader

        let mcpDesc = createDescription("Add this to your project's .mcp.json or Claude Desktop config:")
        contentView.addSubview(mcpDesc)
        NSLayoutConstraint.activate([
            mcpDesc.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 4),
            mcpDesc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpDesc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpDesc

        let execPath = Bundle.main.executablePath ?? "/Applications/HomeMCPBridge.app/Contents/MacOS/HomeMCPBridge"
        let configCode = """
{
  "mcpServers": {
    "homekit": {
      "command": "\(execPath)",
      "args": []
    }
  }
}
"""
        let configTextView = createCodeView(configCode)
        contentView.addSubview(configTextView)
        NSLayoutConstraint.activate([
            configTextView.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            configTextView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            configTextView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            configTextView.heightAnchor.constraint(equalToConstant: 120)
        ])
        lastView = configTextView

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("Copy Configuration", for: .normal)
        copyButton.addTarget(self, action: #selector(copyConfig), for: .touchUpInside)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(copyButton)
        NSLayoutConstraint.activate([
            copyButton.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            copyButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = copyButton

        // Separator
        let sep1 = createSeparator()
        contentView.addSubview(sep1)
        NSLayoutConstraint.activate([
            sep1.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            sep1.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            sep1.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            sep1.heightAnchor.constraint(equalToConstant: 1)
        ])
        lastView = sep1

        // MCPPost Setup
        let mcpPostHeader = createSectionHeader("MCPPost (Event Broadcasting)")
        contentView.addSubview(mcpPostHeader)
        NSLayoutConstraint.activate([
            mcpPostHeader.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            mcpPostHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = mcpPostHeader

        let mcpPostSteps = """
MCPPost broadcasts real-time sensor events to your AI system (like Jarvis).

1. Set up an HTTP endpoint on your AI server that accepts POST requests
2. Go to the MCPPost tab
3. Enter your endpoint URL
4. Enable broadcasting with the toggle
5. Test the endpoint to verify connectivity

Events are sent as JSON with this format:
{
  "event_type": "motion|contact|doorbell",
  "sensor": { "name": "...", "room": "..." },
  "data": { "detected": true }
}
"""
        let mcpPostDesc = createDescription(mcpPostSteps)
        contentView.addSubview(mcpPostDesc)
        NSLayoutConstraint.activate([
            mcpPostDesc.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            mcpPostDesc.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            mcpPostDesc.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding)
        ])
        lastView = mcpPostDesc

        // Separator
        let sep4 = createSeparator()
        contentView.addSubview(sep4)
        NSLayoutConstraint.activate([
            sep4.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            sep4.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            sep4.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            sep4.heightAnchor.constraint(equalToConstant: 1)
        ])
        lastView = sep4

        // App Settings Section
        let appSettingsHeader = createSectionHeader("App Settings")
        contentView.addSubview(appSettingsHeader)
        NSLayoutConstraint.activate([
            appSettingsHeader.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 16),
            appSettingsHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = appSettingsHeader

        // Menu bar toggle
        let menuBarRow = createSettingRow(title: "Show Menu Bar Icon", isOn: SettingsManager.shared.showMenuBarIcon, action: #selector(menuBarSwitchChanged(_:)))
        contentView.addSubview(menuBarRow)
        NSLayoutConstraint.activate([
            menuBarRow.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 12),
            menuBarRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            menuBarRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            menuBarRow.heightAnchor.constraint(equalToConstant: 44)
        ])
        lastView = menuBarRow
        menuBarSwitch = menuBarRow.subviews.compactMap { $0 as? UISwitch }.first

        // Dock toggle
        let dockRow = createSettingRow(title: "Show Dock Icon", isOn: SettingsManager.shared.showDockIcon, action: #selector(dockSwitchChanged(_:)))
        contentView.addSubview(dockRow)
        NSLayoutConstraint.activate([
            dockRow.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            dockRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            dockRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -padding),
            dockRow.heightAnchor.constraint(equalToConstant: 44)
        ])
        lastView = dockRow
        dockSwitch = dockRow.subviews.compactMap { $0 as? UISwitch }.first

        // Settings note
        let settingsNote = UILabel()
        settingsNote.text = "Note: At least one must be enabled."
        settingsNote.font = .systemFont(ofSize: 12)
        settingsNote.textColor = .secondaryLabel
        settingsNote.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(settingsNote)
        NSLayoutConstraint.activate([
            settingsNote.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 8),
            settingsNote.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding)
        ])
        lastView = settingsNote

        // Login items button
        let loginButton = UIButton(type: .system)
        loginButton.setTitle("Open Login Items Settings...", for: .normal)
        loginButton.addTarget(self, action: #selector(openLoginItems), for: .touchUpInside)
        loginButton.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(loginButton)
        NSLayoutConstraint.activate([
            loginButton.topAnchor.constraint(equalTo: lastView.bottomAnchor, constant: 12),
            loginButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: padding),
            loginButton.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -padding)
        ])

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
    }

    private func createSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .boldSystemFont(ofSize: 18)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func createDescription(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 14)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func createCodeView(_ code: String) -> UITextView {
        let textView = UITextView()
        textView.text = code
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.backgroundColor = UIColor(white: 0.15, alpha: 1.0)
        textView.textColor = UIColor(red: 0.6, green: 0.9, blue: 0.6, alpha: 1.0)
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.layer.cornerRadius = 8
        textView.translatesAutoresizingMaskIntoConstraints = false
        return textView
    }

    private func createSeparator() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    @objc private func copyConfig() {
        let execPath = Bundle.main.executablePath ?? "/Applications/HomeMCPBridge.app/Contents/MacOS/HomeMCPBridge"
        let config = """
{
  "mcpServers": {
    "homekit": {
      "command": "\(execPath)",
      "args": []
    }
  }
}
"""
        UIPasteboard.general.string = config
        log("MCP configuration copied to clipboard")

        let alert = UIAlertController(title: "Copied", message: "MCP configuration copied to clipboard", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    private func createSettingRow(title: String, isOn: Bool, action: Selector) -> UIView {
        let row = UIView()
        row.backgroundColor = .secondarySystemGroupedBackground
        row.layer.cornerRadius = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15)
        label.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)

        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.addTarget(self, action: action, for: .valueChanged)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(toggle)

        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),

            toggle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16)
        ])

        return row
    }

    @objc private func menuBarSwitchChanged(_ sender: UISwitch) {
        if !sender.isOn && !(dockSwitch?.isOn ?? true) {
            sender.isOn = true
            return
        }
        SettingsManager.shared.showMenuBarIcon = sender.isOn
        #if targetEnvironment(macCatalyst)
        MenuBarManager.shared.updateVisibility()
        #endif
    }

    @objc private func dockSwitchChanged(_ sender: UISwitch) {
        if !sender.isOn && !(menuBarSwitch?.isOn ?? true) {
            sender.isOn = true
            return
        }
        SettingsManager.shared.showDockIcon = sender.isOn
        #if targetEnvironment(macCatalyst)
        MenuBarManager.shared.updateDockVisibility()
        #endif
    }

    @objc private func openLoginItems() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            UIApplication.shared.open(url)
        }
    }
}
