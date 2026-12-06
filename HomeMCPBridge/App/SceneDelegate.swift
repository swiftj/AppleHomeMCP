import Foundation
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - Scene Delegate (for Mac Catalyst)

#if targetEnvironment(macCatalyst)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }

        // Configure window with tab-based navigation
        window = UIWindow(windowScene: windowScene)
        window?.rootViewController = MainTabController()
        window?.makeKeyAndVisible()

        // Set window size constraints for sidebar layout
        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 700, height: 550)
        windowScene.sizeRestrictions?.maximumSize = CGSize(width: 1200, height: 900)

        // Set window title
        windowScene.title = "HomeMCPBridge"

        // Set up menu bar and status item
        MenuBarManager.shared.setup(windowScene: windowScene)

        // Build menu bar
        UIMenuSystem.main.setNeedsRebuild()

        // Activate the app so it becomes frontmost and shows menu bar
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            AppKitBridge.shared.activateApp()
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        // Window was closed - update menu bar to show "Open" instead of "Show Window"
        MenuBarManager.shared.windowClosed()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        MenuBarManager.shared.windowOpened()
        // Ensure app is activated when window becomes active
        AppKitBridge.shared.activateApp()
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)

        guard builder.system == .main else { return }

        // Remove unwanted menus
        builder.remove(menu: .format)

        // === App Menu (HomeMCPBridge) ===
        // Add Preferences to app menu
        let preferencesAction = UIKeyCommand(
            title: "Settings…",
            image: UIImage(systemName: "gear"),
            action: #selector(openPreferences),
            input: ",",
            modifierFlags: .command
        )

        let aboutAction = UIAction(title: "About HomeMCPBridge", image: UIImage(systemName: "info.circle")) { _ in
            self.showAbout()
        }

        let appMenuItems = UIMenu(title: "", options: .displayInline, children: [aboutAction, preferencesAction])
        builder.insertSibling(appMenuItems, afterMenu: .about)

        // === File Menu ===
        let copyConfigAction = UIAction(
            title: "Copy MCP Configuration",
            image: UIImage(systemName: "doc.on.doc"),
            identifier: nil
        ) { _ in
            MenuBarManager.shared.doCopyConfig()
        }

        let exportLogAction = UIAction(
            title: "Export Log…",
            image: UIImage(systemName: "square.and.arrow.up"),
            identifier: nil
        ) { _ in
            self.exportLog()
        }

        let fileMenuItems = UIMenu(title: "", options: .displayInline, children: [copyConfigAction, exportLogAction])
        builder.insertChild(fileMenuItems, atStartOfMenu: .file)

        // === Edit Menu ===
        let openLoginItemsAction = UIAction(
            title: "Add to Login Items…",
            image: UIImage(systemName: "person.badge.plus"),
            identifier: nil
        ) { _ in
            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                UIApplication.shared.open(url)
            }
        }

        let editMenuItems = UIMenu(title: "", options: .displayInline, children: [openLoginItemsAction])
        builder.insertChild(editMenuItems, atEndOfMenu: .edit)

        // === View Menu ===
        let toggleStatusBarAction = UIAction(
            title: SettingsManager.shared.showMenuBarIcon ? "Hide Status Bar Icon" : "Show Status Bar Icon",
            image: UIImage(systemName: "menubar.rectangle"),
            identifier: nil
        ) { _ in
            SettingsManager.shared.showMenuBarIcon.toggle()
            MenuBarManager.shared.updateVisibility()
            UIMenuSystem.main.setNeedsRebuild()
        }

        let toggleDockIconAction = UIAction(
            title: SettingsManager.shared.showDockIcon ? "Hide Dock Icon" : "Show Dock Icon",
            image: UIImage(systemName: "dock.rectangle"),
            identifier: nil
        ) { _ in
            SettingsManager.shared.showDockIcon.toggle()
            MenuBarManager.shared.updateDockVisibility()
            UIMenuSystem.main.setNeedsRebuild()
        }

        let viewMenuItems = UIMenu(title: "", options: .displayInline, children: [toggleStatusBarAction, toggleDockIconAction])
        builder.insertChild(viewMenuItems, atEndOfMenu: .view)

        // === Help Menu ===
        let helpAction = UIAction(title: "HomeMCPBridge Help", image: UIImage(systemName: "questionmark.circle")) { _ in
            if let url = URL(string: "https://github.com/coalsi/HomeMCPBridge") {
                UIApplication.shared.open(url)
            }
        }

        let helpMenuItems = UIMenu(title: "", options: .displayInline, children: [helpAction])
        builder.replaceChildren(ofMenu: .help) { _ in [helpMenuItems] }
    }

    @objc func openPreferences() {
        // Switch to Status tab (which has settings)
        if let tabController = window?.rootViewController as? MainTabController {
            tabController.selectedIndex = 0  // Status tab
        }
        window?.makeKeyAndVisible()
        AppKitBridge.shared.activateApp()
    }

    func showAbout() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

        let alert = UIAlertController(
            title: "HomeMCPBridge",
            message: "Version \(version) (\(build))\n\nNative macOS HomeKit integration for AI assistants via the Model Context Protocol.\n\n© 2024 HomeMCPBridge",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        window?.rootViewController?.present(alert, animated: true)
    }

    func exportLog() {
        let logEntries = ActivityLog.shared.getEntries()
        let logContent = logEntries.joined(separator: "\n")
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("HomeMCPBridge.log")
        try? logContent.write(to: tempURL, atomically: true, encoding: String.Encoding.utf8)

        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = window?.rootViewController?.view
            popover.sourceRect = CGRect(x: 100, y: 100, width: 1, height: 1)
        }
        window?.rootViewController?.present(activityVC, animated: true)
    }
}
#endif
