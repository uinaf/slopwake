import Foundation
import SlopwakeCore
import XCTest

final class WakePreferencesTests: XCTestCase {
    func testFreshPreferencesUseSafeDefaults() {
        withDefaults { defaults in
            let preferences = WakePreferences.load(from: defaults)

            XCTAssertEqual(preferences.enabledSurfaces, Set(AgentSurface.allCases))
            XCTAssertFalse(preferences.preventsDisplaySleep)
            XCTAssertTrue(preferences.detectionModes.runningSurfaces.isEmpty)
            XCTAssertEqual(preferences.batteryCutoffPercentage, 15)
            XCTAssertFalse(preferences.startsAtLogin)
        }
    }

    func testLegacyAutomaticToggleMigratesToIndependentValues() {
        withDefaults { defaults in
            defaults.set(false, forKey: "automatic-detection-enabled")

            let migrated = WakePreferences.load(from: defaults)
            XCTAssertTrue(migrated.enabledSurfaces.isEmpty)
            XCTAssertNil(defaults.object(forKey: "automatic-detection-enabled"))

            var updated = migrated
            updated.detectionModes[.codexCLI] = .active
            updated.save(to: defaults)
            let reloaded = WakePreferences.load(from: defaults)
            XCTAssertEqual(reloaded.enabledSurfaces, Set([.codexCLI]))
        }
    }

    func testNewSurfacesDefaultToEnabledForExistingSchemaVersion() {
        withDefaults { defaults in
            defaults.set(1, forKey: "preferences.schema-version")
            defaults.set(false, forKey: "detector.codexCLI.enabled")

            let loaded = WakePreferences.load(from: defaults)

            XCTAssertFalse(loaded.enabledSurfaces.contains(.codexCLI))
            XCTAssertTrue(loaded.enabledSurfaces.contains(.opencodeDesktop))
            XCTAssertTrue(loaded.enabledSurfaces.contains(.opencodeCLI))
        }
    }

    func testLegacyOpenCodeHoldMigratesOnlyWhenDesktopWasEnabled() {
        withDefaults { defaults in
            defaults.set(true, forKey: "keep-opencode-desktop-awake")
            var preferences = WakePreferences.load(from: defaults)
            XCTAssertEqual(preferences.detectionModes.runningSurfaces, [.opencodeDesktop])
            defaults.set(false, forKey: "detector.opencodeDesktop.enabled")
            XCTAssertEqual(WakePreferences.load(from: defaults).detectionModes[.opencodeDesktop], .off)
            preferences.detectionModes[.opencodeDesktop] = .active
            preferences.save(to: defaults)
            XCTAssertNil(defaults.object(forKey: "keep-opencode-desktop-awake"))
            XCTAssertEqual(WakePreferences.load(from: defaults), preferences)
        }
    }

    func testGrokBuildKeepsIndependentCursorSettings() {
        withDefaults { defaults in
            defaults.set(false, forKey: "detector.cursorDesktop.enabled")
            defaults.set(true, forKey: "detector.cursorCLI.enabled")
            let modes = WakePreferences.load(from: defaults).detectionModes
            XCTAssertEqual(modes[.grokBuildDesktop], .off)
            XCTAssertEqual(modes[.grokBuildCLI], .active)
        }
    }

    func testPreferencesRoundTripWithoutSessionState() {
        withDefaults { defaults in
            var preferences = WakePreferences(
                enabledSurfaces: Set([.opencodeCLI, .claudeDesktop, .grokBuildCLI]),
                preventsDisplaySleep: true,
                batteryCutoffPercentage: nil,
                startsAtLogin: true
            )
            preferences.detectionModes[.opencodeCLI] = .running
            preferences.detectionModes[.claudeDesktop] = .running
            preferences.save(to: defaults)

            XCTAssertEqual(WakePreferences.load(from: defaults), preferences)
            let expectedKeys = Set([
                    "preferences.schema-version",
                    "detector.while-running",
                    "detector.opencodeDesktop.enabled",
                    "detector.opencodeCLI.enabled",
                    "detector.codexDesktop.enabled",
                    "detector.codexCLI.enabled",
                    "detector.claudeDesktop.enabled",
                    "detector.claudeCLI.enabled",
                    "detector.cursorDesktop.enabled",
                    "detector.cursorCLI.enabled",
                    "prevents-display-sleep",
                    "battery-cutoff-percentage",
                    "starts-at-login",
                ])
            let storedKeys = Set(defaults.dictionaryRepresentation().keys.filter { key in
                key.hasPrefix("detector.") || expectedKeys.contains(key)
            })
            XCTAssertEqual(storedKeys, expectedKeys)
        }
    }

    func testOutOfRangeBatteryCutoffIsNormalized() {
        XCTAssertEqual(WakePreferences(batteryCutoffPercentage: 1).batteryCutoffPercentage, 5)
        XCTAssertEqual(WakePreferences(batteryCutoffPercentage: 99).batteryCutoffPercentage, 30)
        XCTAssertNil(WakePreferences(batteryCutoffPercentage: 0).batteryCutoffPercentage)
    }

    func testLoadingCurrentPreferencesDoesNotRewriteFutureSchemaVersion() {
        withDefaults { defaults in
            defaults.set(2, forKey: "preferences.schema-version")
            defaults.set(false, forKey: "detector.codexCLI.enabled")

            let loaded = WakePreferences.load(from: defaults)

            XCTAssertFalse(loaded.enabledSurfaces.contains(.codexCLI))
            XCTAssertEqual(defaults.integer(forKey: "preferences.schema-version"), 2)
            loaded.save(to: defaults)
            XCTAssertEqual(defaults.integer(forKey: "preferences.schema-version"), 2)
        }
    }

    private func withDefaults(_ operation: (UserDefaults) -> Void) {
        let suiteName = "dev.uinaf.slopwake.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("could not create isolated UserDefaults")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        operation(defaults)
    }
}
