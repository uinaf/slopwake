import Synchronization
import SlopwakeCore
import XCTest
@testable import slopwake

@MainActor
final class AppUpdaterTests: XCTestCase {
    private final class Update: PendingUpdate {
        let version: String
        init(_ version: String = "2.0.0") { self.version = version }
        let installs = Mutex(0)
        func install() { installs.withLock { $0 += 1 } }
    }

    func testOptInStagesUntilQuitAndInstallsOnlyOnce() async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let update = Update()
        let updater = AppUpdater(defaults: defaults) { _ in update }
        XCTAssertFalse(updater.automatic)
        XCTAssertFalse(updater.checking)
        updater.setAutomatic(true)
        try await waitUntil { updater.ready }
        XCTAssertEqual(update.installs.withLock { $0 }, 0)
        XCTAssertEqual(UpdatePreference.load(from: defaults), .automatic)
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
        UpdatePreference.automatic.save(to: defaults)
        let update = Update()
        let updater = AppUpdater(defaults: defaults) { _ in update }
        try await waitUntil { updater.ready }
        updater.setAutomatic(false)
        XCTAssertFalse(updater.ready)
        updater.installOnQuit()
        XCTAssertEqual(update.installs.withLock { $0 }, 0)
    }

    func testRefreshReplacesOnlyWithNewerDownloadAndKeepsItWhenCurrent() async throws {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let first = Update(), latest = Update("2.1.0")
        let updater = AppUpdater(defaults: defaults) { pending in
            if pending == nil { return first }
            return pending == first.version ? latest : nil
        }
        updater.setAutomatic(true)
        try await waitUntil { updater.ready }
        for _ in 0..<2 {
            updater.check()
            try await waitUntil { !updater.checking }
        }
        updater.installOnQuit()
        XCTAssertEqual(first.installs.withLock { $0 }, 0)
        XCTAssertEqual(latest.installs.withLock { $0 }, 1)
    }

    func testInstallFailureStopsAutomaticDownloadsUntilOptIn() async throws {
        struct Failure: PendingUpdate {
            let version = "2.0.0"
            func install() throws { throw CocoaError(.fileWriteNoPermission) }
        }
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let updater = AppUpdater(defaults: defaults) { _ in Failure() }
        updater.setAutomatic(true)
        try await waitUntil { updater.ready }
        updater.installOnQuit()
        let relaunched = AppUpdater(defaults: defaults) { _ in nil }
        XCTAssertFalse(relaunched.automatic)
        XCTAssertTrue(relaunched.previousInstallFailed)
        let retry = AppUpdater(defaults: defaults) { _ in Update() }
        retry.check()
        try await waitUntil { retry.ready }
        XCTAssertTrue(retry.previousInstallFailed)
        XCTAssertEqual(UpdatePreference.load(from: defaults), .installFailed)
        retry.installOnQuit()
        XCTAssertEqual(UpdatePreference.load(from: defaults), .off)

        UpdatePreference.installFailed.save(to: defaults)
        relaunched.check()
        try await waitUntil { !relaunched.checking }
        XCTAssertEqual(UpdatePreference.load(from: defaults), .off)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition())
    }
}
