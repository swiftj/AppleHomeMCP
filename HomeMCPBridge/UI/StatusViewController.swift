import Foundation
import UIKit

// MARK: - Status View Controller

class StatusViewController: UIViewController {
    private var sourcesStackView: UIStackView!
    private var totalDevicesLabel: UILabel!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupUI()

        NotificationCenter.default.addObserver(self, selector: #selector(updateStatus), name: .homeKitUpdated, object: nil)

        updateStatus()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateStatus()
    }

    private func setupUI() {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentView)

        // Header
        let headerLabel = UILabel()
        headerLabel.text = "HomeMCPBridge"
        headerLabel.font = .boldSystemFont(ofSize: 24)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(headerLabel)

        // Subtitle
        let subtitleLabel = UILabel()
        subtitleLabel.text = "Native HomeKit MCP Server for Claude Code"
        subtitleLabel.font = .systemFont(ofSize: 14)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(subtitleLabel)

        // Total Devices Card
        let totalCard = createTotalDevicesCard()
        contentView.addSubview(totalCard)

        // Device Sources Header
        let sourcesHeader = UILabel()
        sourcesHeader.text = "Device Sources"
        sourcesHeader.font = .boldSystemFont(ofSize: 16)
        sourcesHeader.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sourcesHeader)

        // Sources stack view
        sourcesStackView = UIStackView()
        sourcesStackView.axis = .vertical
        sourcesStackView.spacing = 8
        sourcesStackView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sourcesStackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            headerLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            headerLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            subtitleLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            totalCard.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 20),
            totalCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            totalCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            sourcesHeader.topAnchor.constraint(equalTo: totalCard.bottomAnchor, constant: 24),
            sourcesHeader.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            sourcesStackView.topAnchor.constraint(equalTo: sourcesHeader.bottomAnchor, constant: 12),
            sourcesStackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            sourcesStackView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            sourcesStackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20)
        ])
    }

    private func createTotalDevicesCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .systemBlue
        card.layer.cornerRadius = 12
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: "square.grid.2x2.fill"))
        iconView.tintColor = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconView)

        let titleLabel = UILabel()
        titleLabel.text = "Total Devices"
        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .white.withAlphaComponent(0.9)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(titleLabel)

        totalDevicesLabel = UILabel()
        totalDevicesLabel.text = "0"
        totalDevicesLabel.font = .systemFont(ofSize: 36, weight: .bold)
        totalDevicesLabel.textColor = .white
        totalDevicesLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(totalDevicesLabel)

        let subtitleLabel = UILabel()
        subtitleLabel.text = "across all sources"
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .white.withAlphaComponent(0.8)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(subtitleLabel)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 100),

            iconView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            iconView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),

            totalDevicesLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            totalDevicesLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),

            subtitleLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            subtitleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16)
        ])

        return card
    }

    private func createSourceCard(name: String, icon: String, deviceCount: Int, status: String, statusColor: UIColor, isHomeKit: Bool = false) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 10
        card.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = isHomeKit ? .systemOrange : .systemBlue
        iconView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconView)

        let nameLabel = UILabel()
        nameLabel.text = name
        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(nameLabel)

        let countLabel = UILabel()
        countLabel.text = "\(deviceCount) devices"
        countLabel.font = .systemFont(ofSize: 13)
        countLabel.textColor = .secondaryLabel
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(countLabel)

        let statusLabel = UILabel()
        statusLabel.text = status
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = statusColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            card.heightAnchor.constraint(equalToConstant: 60),

            iconView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            iconView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            nameLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),

            countLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            countLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),

            statusLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])

        return card
    }

    @objc private func updateStatus() {
        // Clear existing source cards
        sourcesStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var totalDevices = 0

        // HomeKit source
        let homeKit = HomeKitManager.shared
        let homeKitCount = homeKit.deviceCount
        totalDevices += homeKitCount

        let homeKitCard = createSourceCard(
            name: "Apple HomeKit",
            icon: "homekit",
            deviceCount: homeKitCount,
            status: "Active",
            statusColor: .systemGreen,
            isHomeKit: true
        )
        sourcesStackView.addArrangedSubview(homeKitCard)

        totalDevicesLabel.text = "\(totalDevices)"
    }
}
