import Synchronization
import XCTest
@testable import slopwake

@MainActor
final class AppUpdaterTests: XCTestCase {
    private final class Update: PendingUpdate {
        let version = "2.0.0"
        let installs = Mutex(0)
        func install() { installs.withLock { $0 += 1 } }
    }

    func testOptInStagesUntilQuitAndInstallsOnlyOnce() async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let update = Update()
        let updater = AppUpdater(defaults: defaults) { update }
        XCTAssertFalse(updater.automatic)
        XCTAssertFalse(updater.checking)
        updater.setAutomatic(true)
        try await waitUntil { updater.ready }
        XCTAssertEqual(update.installs.withLock { $0 }, 0)
        XCTAssertTrue(defaults.bool(forKey: "automaticUpdates"))
        updater.installOnQuit()
        updater.installOnQuit()
        XCTAssertFalse(updater.ready)
        XCTAssertEqual(update.installs.withLock { $0 }, 1)
        updater.setAutomatic(false)
    }

    func testOptingOutDiscardsStagedUpdate() async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "automaticUpdates")
        let update = Update()
        let updater = AppUpdater(defaults: defaults) { update }
        try await waitUntil { updater.ready }
        updater.setAutomatic(false)
        XCTAssertFalse(updater.ready)
        updater.installOnQuit()
        XCTAssertEqual(update.installs.withLock { $0 }, 0)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}
