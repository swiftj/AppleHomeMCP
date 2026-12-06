import Foundation
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - Menu Bar Manager (Mac Catalyst)

#if targetEnvironment(macCatalyst)

class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    private var statusItem: AnyObject?
    private weak var windowScene: UIWindowScene?
    private var isWindowOpen = true
    private var menu: NSObject?

    func setup(windowScene: UIWindowScene) {
        self.windowScene = windowScene
        self.isWindowOpen = true

        // Prevent app from quitting when last window is closed
        preventTerminationOnWindowClose()

        // Create status bar icon if enabled
        if SettingsManager.shared.showMenuBarIcon {
            createStatusItem()
        }

        // Note: Don't call updateDockVisibility() here - AppDelegate already set the
        // activation policy. Only apply dock visibility changes when user toggles the setting.
    }

    private func preventTerminationOnWindowClose() {
        // Set up AppKit bridge to prevent termination when window closes
        AppKitBridge.shared.setup()

        // Register for window close notification
        NotificationCenter.default.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.windowScene = nil
            self?.isWindowOpen = false
        }
    }

    func updateVisibility() {
        if SettingsManager.shared.showMenuBarIcon {
            if statusItem == nil {
                createStatusItem()
            }
        } else {
            removeStatusItem()
        }
    }

    func updateDockVisibility() {
        AppKitBridge.shared.setDockIconVisible(SettingsManager.shared.showDockIcon)
    }

    func windowClosed() {
        isWindowOpen = false
    }

    func windowOpened() {
        isWindowOpen = true
    }

    private func createStatusItem() {
        guard let statusBarClass = NSClassFromString("NSStatusBar"),
              let statusBar = statusBarClass.value(forKey: "systemStatusBar") as? NSObject else { return }

        let length = CGFloat(-1) // NSVariableStatusItemLength
        let statusItemSel = NSSelectorFromString("statusItemWithLength:")
        guard let item = statusBar.perform(statusItemSel, with: length)?.takeUnretainedValue() else { return }

        statusItem = item

        // Set button image (SF Symbol house)
        if let button = item.value(forKey: "button") as? NSObject {
            // Create NSImage from SF Symbol
            if let imageClass = NSClassFromString("NSImage") as? NSObject.Type {
                let symbolSelector = NSSelectorFromString("imageWithSystemSymbolName:accessibilityDescription:")
                if let image = (imageClass as AnyObject).perform(symbolSelector, with: "house.fill", with: "Home")?.takeUnretainedValue() as? NSObject {
                    // Set as template so it adapts to menu bar appearance
                    image.setValue(true, forKey: "template")
                    button.setValue(image, forKey: "image")
                }
            }
        }

        // Create menu using initWithTitle:action:keyEquivalent: which properly sets action
        guard let menuClass = NSClassFromString("NSMenu") as? NSObject.Type,
              let menuItemClass = NSClassFromString("NSMenuItem") else { return }

        let newMenu = menuClass.init()
        menu = newMenu
        newMenu.setValue(false, forKey: "autoenablesItems")
        newMenu.setValue(self, forKey: "delegate")

        // Create menu items using the proper initializer
        let addItemSel = NSSelectorFromString("addItem:")

        // Header item (disabled)
        if let headerItem = createMenuItem(title: "HomeMCPBridge", action: nil, keyEquivalent: "") {
            headerItem.setValue(false, forKey: "enabled")
            newMenu.perform(addItemSel, with: headerItem)
        }

        // Separator
        if let sep = (menuItemClass as AnyObject).perform(NSSelectorFromString("separatorItem"))?.takeUnretainedValue() {
            newMenu.perform(addItemSel, with: sep)
        }

        // Open item - tag 1
        if let openItem = createMenuItem(title: "Open", action: nil, keyEquivalent: "") {
            openItem.setValue(1, forKey: "tag")
            newMenu.perform(addItemSel, with: openItem)
        }

        // Copy Config item - tag 2
        if let copyItem = createMenuItem(title: "Copy MCP Config", action: nil, keyEquivalent: "") {
            copyItem.setValue(2, forKey: "tag")
            newMenu.perform(addItemSel, with: copyItem)
        }

        // Separator
        if let sep = (menuItemClass as AnyObject).perform(NSSelectorFromString("separatorItem"))?.takeUnretainedValue() {
            newMenu.perform(addItemSel, with: sep)
        }

        // Quit item - tag 3
        if let quitItem = createMenuItem(title: "Quit", action: nil, keyEquivalent: "q") {
            quitItem.setValue(3, forKey: "tag")
            newMenu.perform(addItemSel, with: quitItem)
        }

        item.setValue(newMenu, forKey: "menu")

        // Set up the menu actions with our runtime-created target
        setupMenuActions()
    }

    private func createMenuItem(title: String, action: Selector?, keyEquivalent: String) -> NSObject? {
        guard let itemClass = NSClassFromString("NSMenuItem") else { return nil }

        // Use alloc + init and then set properties
        guard let allocated = (itemClass as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject else { return nil }

        _ = allocated.perform(NSSelectorFromString("init"))
        allocated.setValue(title, forKey: "title")
        allocated.setValue(keyEquivalent, forKey: "keyEquivalent")
        allocated.setValue(true, forKey: "enabled")

        return allocated
    }

    private func removeStatusItem() {
        guard let item = statusItem,
              let statusBarClass = NSClassFromString("NSStatusBar"),
              let statusBar = statusBarClass.value(forKey: "systemStatusBar") as? NSObject else { return }

        statusBar.perform(NSSelectorFromString("removeStatusItem:"), with: item)
        statusItem = nil
        menu = nil
    }

    // NSMenuDelegate method - called when user clicks a menu item
    // We handle actions here instead of via target/action
    @objc func menuWillOpen(_ menu: NSObject) {
        log("Menu will open")
    }

    // This is called via delegate when menu needs to highlight
    @objc func menu(_ menu: NSObject, willHighlightItem item: NSObject?) {
        // Optional: handle highlighting
    }

    // Handle menu item selection via notification or by implementing menuDidClose
    @objc func menuDidClose(_ menu: NSObject) {
        // Check which item was selected by looking at highlightedItem
        // This doesn't work well, so we'll use a different approach
    }

    // Public methods
    func doShowWindow() {
        log("Opening window...")

        // First check if we have an active window scene
        if let scene = windowScene {
            UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)
            return
        }

        // Look for an existing session we can reactivate
        for session in UIApplication.shared.openSessions {
            if session.configuration.name == "Default" {
                UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil) { error in
                    log("Failed to reactivate session: \(error.localizedDescription)")
                }
                return
            }
        }

        // Create a new scene session
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
            log("Failed to open window: \(error.localizedDescription)")
        }
    }

    func doCopyConfig() {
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
    }

    func doQuit() {
        log("Quitting...")
        exit(0)
    }
}

// We need to add the action methods dynamically to a class that AppKit can call
// Create an AppKit-compatible target for menu actions
private var menuActionHandlerClass: AnyClass? = {
    let className = "MenuActionTarget"

    // Check if class already exists
    if let existingClass = NSClassFromString(className) {
        return existingClass
    }

    // Create a new Objective-C class at runtime
    guard let superclass = NSClassFromString("NSObject"),
          let newClass = objc_allocateClassPair(superclass, className, 0) else {
        return nil
    }

    // Add action methods
    let openBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doShowWindow()
    }
    let openImp = imp_implementationWithBlock(openBlock)
    class_addMethod(newClass, NSSelectorFromString("openWindow:"), openImp, "v@:@")

    let copyBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doCopyConfig()
    }
    let copyImp = imp_implementationWithBlock(copyBlock)
    class_addMethod(newClass, NSSelectorFromString("copyConfig:"), copyImp, "v@:@")

    let quitBlock: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in
        MenuBarManager.shared.doQuit()
    }
    let quitImp = imp_implementationWithBlock(quitBlock)
    class_addMethod(newClass, NSSelectorFromString("quitApp:"), quitImp, "v@:@")

    objc_registerClassPair(newClass)
    return newClass
}()

private var menuActionTarget: AnyObject? = {
    guard let handlerClass = menuActionHandlerClass as? NSObject.Type else { return nil }
    return handlerClass.init()
}()

// Extension to set up menu items with the runtime-created target
extension MenuBarManager {
    func setupMenuActions() {
        guard let menu = self.menu,
              let target = menuActionTarget else { return }

        // Get menu items array using itemArray property
        guard let items = menu.value(forKey: "itemArray") as? [NSObject] else { return }

        for item in items {
            let tag = (item.value(forKey: "tag") as? Int) ?? 0

            switch tag {
            case 1: // Open
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("openWindow:"))
            case 2: // Copy Config
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("copyConfig:"))
            case 3: // Quit
                item.setValue(target, forKey: "target")
                setAction(on: item, selector: NSSelectorFromString("quitApp:"))
            default:
                break
            }
        }
    }

    private func setAction(on item: NSObject, selector: Selector) {
        // Use objc_msgSend to set the action properly
        typealias SetActionFunc = @convention(c) (AnyObject, Selector, Selector) -> Void

        let setActionSel = NSSelectorFromString("setAction:")
        guard let method = class_getInstanceMethod(type(of: item), setActionSel) else { return }

        let imp = method_getImplementation(method)
        let setAction = unsafeBitCast(imp, to: SetActionFunc.self)
        setAction(item, setActionSel, selector)
    }
}
#endif
