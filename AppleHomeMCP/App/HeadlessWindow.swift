import Foundation
import UIKit

/// Keeps the app in the foreground state with nothing on screen.
///
/// HomeKit answers `readValue`/`writeValue` with "Missing entitlement for API" unless the
/// app is foreground-active, which on Catalyst means it has a connected, ordered-in window
/// scene. Ordering the window out or destroying the scene session moves the app to the
/// background state and device access stops. So the window stays, but fully transparent,
/// click-through, off the window cycle and Mission Control, and the app runs as an
/// accessory (no Dock icon, no menu bar).
///
/// AppKit is reached by name because Catalyst does not expose it to Swift.
enum HeadlessWindow {
    private static var observers: [NSObjectProtocol] = []

    static func install() {
        setAccessoryActivationPolicy()

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIScene.willConnectNotification,
            UIScene.didActivateNotification,
            Notification.Name("NSWindowDidBecomeKeyNotification"),
            Notification.Name("NSWindowDidBecomeMainNotification"),
            Notification.Name("NSWindowDidUpdateNotification")
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in hideWindows() })
        }
        for delay in [0.0, 0.1, 0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { hideWindows() }
        }
    }

    private static var application: NSObject? {
        guard let appClass = NSClassFromString("NSApplication") else { return nil }
        return appClass.value(forKey: "sharedApplication") as? NSObject
    }

    private static func hideWindows() {
        guard let windows = application?.value(forKey: "windows") as? [NSObject] else { return }
        for window in windows where (window.value(forKey: "alphaValue") as? Double ?? 0) != 0 {
            window.setValue(0.0, forKey: "alphaValue")
            window.setValue(true, forKey: "ignoresMouseEvents")
            window.setValue(false, forKey: "hasShadow")
            // NSWindowCollectionBehavior: transient | stationary | ignoresCycle
            window.setValue((1 << 3) | (1 << 4) | (1 << 6), forKey: "collectionBehavior")
        }
    }

    /// NSApplicationActivationPolicyAccessory: no Dock icon, no menu bar.
    private static func setAccessoryActivationPolicy() {
        let selector = NSSelectorFromString("setActivationPolicy:")
        guard let app = application, app.responds(to: selector),
              let method = class_getInstanceMethod(type(of: app), selector) else { return }
        typealias SetPolicy = @convention(c) (NSObject, Selector, Int) -> Bool
        let setPolicy = unsafeBitCast(method_getImplementation(method), to: SetPolicy.self)
        _ = setPolicy(app, selector, 1)
    }
}
