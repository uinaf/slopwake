import AppKit
import SlopwakeCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        WakeServices.shared?.automaticMonitor.stop()
        WakeServices.shared?.batteryMonitor.stop()
        WakeServices.shared?.controller.stop()
        WakeServices.shared?.updater.installOnQuit()
    }
}

@MainActor
final class WakeServices {
    static let shared: WakeServices? = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return nil
        }
        return WakeServices()
    }()

    let controller = CaffeinateController()
    let automaticMonitor = AutomaticWakeMonitor()
    let batteryMonitor = BatteryMonitor()
    let preferences = WakePreferencesStore()
    let loginItemController = LoginItemController()
    let updater = AppUpdater()

    private init() {}
}
