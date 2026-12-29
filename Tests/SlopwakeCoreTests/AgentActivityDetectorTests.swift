import SlopwakeCore
import XCTest

final class AgentActivityDetectorTests: XCTestCase {
    func testRunningCLIIgnoresDesktopSidecarAndStopsWhenLastIndependentProcessExits() {
        var detector = AgentActivityDetector()
        var modes = DetectionModes()
        modes[.opencodeDesktop] = .off
        modes[.opencodeCLI] = .running
        let desktop = [
            sample(pid: 1, name: "OpenCode", bundle: "ai.opencode.desktop", terminal: false, cpu: 0),
            sample(pid: 2, parent: 1, name: "opencode-cli", terminal: false, cpu: 0)
        ]
        let daemon = sample(pid: 3, name: "opencode", terminal: false, cpu: 0)
        let terminal = sample(pid: 4, name: "opencode", terminal: true, cpu: 0)
        for (second, extra) in [[daemon, terminal], [daemon], []].enumerated() {
            let now = time(UInt64(second))
            let activity = detector.update(processes: desktop + extra, at: now, enabledSurfaces: modes.enabledSurfaces)
            let result = detector.resolve(
                activity: activity, modes: modes, runningBundles: ["ai.opencode.desktop"], at: now
            )
            XCTAssertEqual(result.shouldHold, !extra.isEmpty)
        }
    }

    func testHeadlessCLIRequiresObservedCounterActivityAndExpiresAfterQuietPeriod() {
        var detector = AgentActivityDetector()
        let baseline = sample(pid: 10, name: "codex", terminal: false, cpu: 100)

        XCTAssertFalse(detector.update(processes: [baseline], at: time(0)).shouldHold)
        XCTAssertFalse(
            detector.update(
                processes: [sample(pid: 10, name: "codex", terminal: false, cpu: 210_100)],
                at: time(5)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 10, name: "codex", terminal: false, cpu: 50_210_100)],
                at: time(10)
            ),
            state(.codexCLI, .activeProcess)
        )
        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 10, name: "codex", terminal: false, cpu: 50_210_100)],
                at: time(1_809)
            ),
            state(.codexCLI, .recentActivity)
        )
        XCTAssertFalse(
            detector.update(
                processes: [sample(pid: 10, name: "codex", terminal: false, cpu: 50_210_100)],
                at: time(1_810)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(processes: [], at: time(1_811)),
            AutomaticWakeState(shouldHold: false, sources: [])
        )
    }

    func testCodexManagedDaemonIdleAndUpdaterLoopDoNotHoldWake() {
        var detector = AgentActivityDetector()
        let updater = sample(pid: 96_999, parent: 1, name: "codex", terminal: false, cpu: 16_000_000_000)
        let daemon = sample(pid: 50_711, parent: 96_999, name: "codex", terminal: false, cpu: 27_000_000_000)

        XCTAssertFalse(detector.update(processes: [updater, daemon], at: time(0)).shouldHold)
        XCTAssertFalse(
            detector.update(
                processes: [
                    sample(pid: 96_999, parent: 1, name: "codex", terminal: false, cpu: 16_500_000_000),
                    sample(pid: 50_711, parent: 96_999, name: "codex", terminal: false, cpu: 27_000_210_000),
                ],
                at: time(5)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    sample(pid: 96_999, parent: 1, name: "codex", terminal: false, cpu: 16_500_000_000),
                    sample(pid: 50_711, parent: 96_999, name: "codex", terminal: false, cpu: 27_060_210_000),
                ],
                at: time(10)
            ),
            state(.codexCLI, .activeProcess)
        )
    }

    func testOpenCodeQuitDropsRecentDesktopActivityButKeepsIndependentCLI() {
        let cli = AutomaticWakeSource(surface: .opencodeCLI, evidence: .activeProcess)
        let activity = AutomaticWakeState(shouldHold: true, sources: [
            cli, AutomaticWakeSource(surface: .opencodeDesktop, evidence: .recentActivity)
        ])
        let detector = AgentActivityDetector()
        var modes = DetectionModes()
        modes[.opencodeDesktop] = .running
        let running = detector.resolve(
            activity: activity, modes: modes, runningBundles: ["ai.opencode.desktop"], at: time(0)
        )
        XCTAssertEqual(running.sources, [
            cli, AutomaticWakeSource(surface: .opencodeDesktop, evidence: .appRunning)
        ])
        let closed = detector.resolve(
            activity: activity, modes: modes, runningBundles: [], at: time(5)
        )
        XCTAssertEqual(closed, AutomaticWakeState(shouldHold: true, sources: [cli]))
    }

    func testOpenCodeServiceDetectsActiveTreeAndIgnoresIdleCodexDaemon() {
        var detector = AgentActivityDetector()
        let codexUpdater = sample(pid: 96_999, parent: 1, name: "codex", terminal: false, cpu: 100)
        let codexDaemon = sample(pid: 50_711, parent: 96_999, name: "codex", terminal: false, cpu: 200)
        let opencode = sample(pid: 85_329, parent: 1, name: "opencode", terminal: false, cpu: 500)
        let pty = sample(pid: 22_587, parent: 85_329, name: "opencode-pty", terminal: false, cpu: 100)

        XCTAssertFalse(
            detector.update(
                processes: [codexUpdater, codexDaemon, opencode, pty],
                at: time(0)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    codexUpdater,
                    sample(pid: 50_711, parent: 96_999, name: "codex", terminal: false, cpu: 410_200),
                    opencode,
                    pty,
                    sample(pid: 22_800, parent: 22_587, name: "swift", terminal: true, cpu: 120_000_000),
                ],
                at: time(5)
            ),
            state(.opencodeCLI, .activeProcess)
        )
    }

    func testNestedAgentWorkBelongsOnlyToTheInnerAgent() {
        let service = sample(pid: 10, name: "opencode")
        let codex = sample(pid: 11, parent: 10, name: "codex")
        let tool = sample(pid: 12, parent: 11, name: "swift", cpu: 60_000_000)
        var detector = AgentActivityDetector()
        _ = detector.update(processes: [service, codex], at: time(0))
        XCTAssertEqual(
            detector.update(processes: [service, codex, tool], at: time(5)),
            state(.codexCLI, .activeProcess)
        )
    }

    func testDesktopSidecarDoesNotClaimNestedAgentTools() {
        var detector = AgentActivityDetector()
        let tree = [
            sample(pid: 10, name: "Codex", bundle: "com.openai.codex"),
            sample(pid: 11, parent: 10, name: "codex"),
            sample(pid: 12, parent: 11, name: "claude"),
        ]
        _ = detector.update(processes: tree, at: time(0))
        let tool = sample(pid: 13, parent: 12, name: "swift", cpu: 60_000_000)
        XCTAssertEqual(
            detector.update(processes: tree + [tool], at: time(5)),
            state(.claudeCLI, .activeProcess)
        )
    }

    func testMissingParentDoesNotReplayToolCPU() {
        var detector = AgentActivityDetector()
        let root = sample(pid: 10, name: "claude", terminal: true)
        let shell = sample(pid: 11, parent: 10, name: "sh")
        let tool = sample(pid: 12, parent: 11, name: "swift", cpu: 60_000_000)
        _ = detector.update(processes: [root, shell, tool], at: time(0))
        _ = detector.update(processes: [root, tool], at: time(5), unavailableProcessIdentifiers: [11])
        XCTAssertFalse(detector.update(processes: [root, shell, tool], at: time(10)).shouldHold)
    }

    func testRuneDesktopActivityIsIndependentOfCLI() {
        var detector = AgentActivityDetector()
        let bundle = "anomaly.opencode-rune.beta"
        _ = detector.update(processes: [sample(pid: 10, name: "Rune", bundle: bundle)], at: time(0))
        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 10, name: "Rune", bundle: bundle, cpu: 60_000_000)],
                at: time(5),
                enabledSurfaces: [.opencodeDesktop]
            ),
            state(.opencodeDesktop, .activeProcess)
        )
    }

    func testOpenCodeDesktopRecognizesStableAndRuneBundlesAndSidecarCLI() {
        var detector = AgentActivityDetector()
        let stableDesktop = sample(
            pid: 100,
            name: "OpenCode",
            bundle: "ai.opencode.desktop",
            cpu: 100
        )
        let sidecar = sample(
            pid: 101,
            parent: 100,
            name: "opencode-cli",
            terminal: false,
            cpu: 200
        )
        let unrelatedHelper = sample(
            pid: 102,
            parent: 100,
            name: "OpenCode Helper",
            terminal: false,
            cpu: 300
        )
        let runeDesktop = sample(
            pid: 200,
            name: "OpenCode (Rune)",
            bundle: "anomaly.opencode-rune.beta",
            cpu: 100
        )

        XCTAssertFalse(
            detector.update(
                processes: [stableDesktop, sidecar, unrelatedHelper, runeDesktop],
                at: time(0)
            ).shouldHold
        )
        XCTAssertFalse(
            detector.update(
                processes: [
                    stableDesktop,
                    sidecar,
                    sample(pid: 102, parent: 100, name: "OpenCode Helper", terminal: false, cpu: 80_000_300),
                    runeDesktop,
                ],
                at: time(5)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    stableDesktop,
                    sample(pid: 101, parent: 100, name: "opencode-cli", terminal: false, cpu: 60_000_200),
                    sample(pid: 102, parent: 100, name: "OpenCode Helper", terminal: false, cpu: 80_000_300),
                    runeDesktop,
                ],
                at: time(10)
            ),
            state(.opencodeDesktop, .activeProcess)
        )
    }

    func testLocalCodexDesktopAggregatesNonTerminalSidecarAndIgnoresHelper() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 210,
            name: "Codex",
            bundle: "com.openai.codex",
            cpu: 100
        )
        let helper = sample(pid: 211, parent: 210, name: "Codex Helper", terminal: false, cpu: 100)
        let sidecar = sample(pid: 212, parent: 210, name: "codex", terminal: false, cpu: 200)

        XCTAssertFalse(detector.update(processes: [desktop, helper, sidecar], at: time(0)).shouldHold)
        XCTAssertFalse(
            detector.update(
                processes: [
                    desktop,
                    sample(pid: 211, parent: 210, name: "Codex Helper", terminal: false, cpu: 60_000_100),
                    sidecar,
                ],
                at: time(5)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    desktop,
                    sample(pid: 211, parent: 210, name: "Codex Helper", terminal: false, cpu: 60_000_100),
                    sample(pid: 212, parent: 210, name: "codex", terminal: false, cpu: 60_000_200),
                ],
                at: time(10)
            ),
            state(.codexDesktop, .activeProcess)
        )
    }

    func testGrokBuildBinariesAndRetiredAliasesInBothModes() {
        let supported = [
            "agent-host-2.0.31-macos-aarch64", "agent-host-2.0.123-macos-x86_64",
            "grok-macos-aarch64", "grok-macos-x86_64", "grok-build"
        ]
        let ignored = [
            "cursor", "cursor-agent", "agent", "node", "agent-host", "grok",
            "agent-host-2.0.31-linux-aarch64", "agent-host-2.0.31-macos-aarch64-helper",
            "agent-host-other-macos-x86_64", "agent-host-2.0.123-macos-aarch6"
        ]
        for name in supported + ignored {
            var detector = AgentActivityDetector()
            var modes = DetectionModes()
            modes[.grokBuildCLI] = .running
            let idle = detector.update(processes: [sample(pid: 10, name: name, cpu: 0)], at: time(0))
            let running = detector.resolve(activity: idle, modes: modes, runningBundles: [], at: time(0))
            let active = detector.update(processes: [sample(pid: 10, name: name, cpu: 60_000_000)], at: time(5))
            let expected: [AgentSurface] = supported.contains(name) ? [.grokBuildCLI] : []
            XCTAssertEqual(running.sources.map(\.surface), expected, name)
            XCTAssertEqual(active.sources.map(\.surface), expected, name)
        }
    }

    func testGrokBuildCLIAndRemoteCodexExecServerCountsAsDesktop() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 310, parent: 1, name: "sh")
        let appServer = sample(pid: 311, parent: 310, name: "codex", cpu: 100)
        let execServer = sample(pid: 312, parent: 311, name: "codex-exec-server", cpu: 200)
        let grokBuild = sample(pid: 320, name: "grok-build", terminal: true, cpu: 100)

        XCTAssertFalse(
            detector.update(
                processes: [launchShell, appServer, execServer, grokBuild],
                at: time(0)
            ).shouldHold
        )
        let active = detector.update(
            processes: [
                launchShell,
                appServer,
                sample(pid: 312, parent: 311, name: "codex-exec-server", cpu: 60_000_200),
                sample(pid: 320, name: "grok-build", terminal: true, cpu: 60_000_100),
            ],
            at: time(5)
        )
        XCTAssertTrue(active.shouldHold)
        XCTAssertEqual(
            Set(active.sources.map(\.surface)),
            Set([.codexDesktop, .grokBuildCLI])
        )
    }

    func testTransientlyUnavailableDescendantIsNotDoubleCountedOnReturn() {
        var detector = AgentActivityDetector()
        let opencode = sample(pid: 400, parent: 1, name: "opencode", terminal: false, cpu: 100)
        let child = sample(pid: 401, parent: 400, name: "opencode-pty", terminal: false, cpu: 80_000_000)

        XCTAssertFalse(detector.update(processes: [opencode, child], at: time(0)).shouldHold)
        XCTAssertFalse(
            detector.update(
                processes: [opencode],
                at: time(5),
                unavailableProcessIdentifiers: Set([401])
            ).shouldHold
        )
        XCTAssertFalse(detector.update(processes: [opencode, child], at: time(10)).shouldHold)
    }

    func testInteractiveCLIRequiresObservedCounterActivityAndExpiresAfterQuietPeriod() {
        var detector = AgentActivityDetector()
        let baseline = sample(pid: 10, name: "claude", terminal: true, cpu: 100)

        XCTAssertFalse(detector.update(processes: [baseline], at: time(0)).shouldHold)
        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 10, name: "claude", terminal: true, cpu: 50_000_100)],
                at: time(1)
            ),
            state(.claudeCLI, .activeProcess)
        )
        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 10, name: "claude", terminal: true, cpu: 50_000_100)],
                at: time(1_800)
            ),
            state(.claudeCLI, .recentActivity)
        )
        XCTAssertFalse(
            detector.update(
                processes: [sample(pid: 10, name: "claude", terminal: true, cpu: 50_000_100)],
                at: time(1_801)
            ).shouldHold
        )
    }

    func testBackgroundCPUNoiseDoesNotCountAsInteractiveActivity() {
        var detector = AgentActivityDetector()
        let baseline = sample(pid: 11, name: "codex", terminal: true, cpu: 100)

        XCTAssertFalse(detector.update(processes: [baseline], at: time(0)).shouldHold)
        XCTAssertFalse(
            detector.update(
                processes: [sample(pid: 11, name: "codex", terminal: true, cpu: 49_999_999)],
                at: time(5)
            ).shouldHold
        )
    }

    func testDesktopDetectorsUseRootCountersAndClaudeLocalAgentLifetime() {
        var detector = AgentActivityDetector()
        let codex = sample(
            pid: 20,
            name: "Codex",
            bundle: "com.openai.codex",
            cpu: 100
        )
        let claude = sample(
            pid: 30,
            name: "Claude",
            bundle: "com.anthropic.claudefordesktop",
            cpu: 200
        )
        let localAgent = sample(pid: 31, parent: 30, name: "claude", terminal: false)

        let initial = detector.update(processes: [codex, claude, localAgent], at: time(0))
        XCTAssertEqual(initial.sources, [AutomaticWakeSource(surface: .claudeDesktop, evidence: .activeProcess)])

        let active = detector.update(
            processes: [
                sample(pid: 20, name: "Codex", bundle: "com.openai.codex", cpu: 50_000_100),
                claude,
                localAgent,
            ],
            at: time(1)
        )
        XCTAssertTrue(active.shouldHold)
        XCTAssertEqual(
            Set(active.sources.map(\.surface)),
            Set([.codexDesktop, .claudeDesktop])
        )
    }

    func testRemoteCodexDesktopUsesAppServerTreeActivity() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 31, parent: 1, name: "sh")
        let appServer = sample(pid: 32, parent: 31, name: "codex", cpu: 100)
        let codeModeHost = sample(
            pid: 33,
            parent: 32,
            name: "codex-code-mode-host",
            cpu: 200
        )

        XCTAssertFalse(
            detector.update(
                processes: [launchShell, appServer, codeModeHost],
                at: time(0)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                    sample(
                        pid: 33,
                        parent: 32,
                        name: "codex-code-mode-host",
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.codexDesktop, .activeProcess)
        )
    }

    func testRemoteCodexDesktopUsesAppServerRootActivity() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 31, parent: 1, name: "sh")
        let worker = sample(
            pid: 33,
            parent: 32,
            name: "codex-code-mode-host",
            cpu: 200
        )
        _ = detector.update(
            processes: [
                launchShell,
                sample(pid: 32, parent: 31, name: "codex", cpu: 100),
                worker,
            ],
            at: time(0)
        )

        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    sample(pid: 32, parent: 31, name: "codex", cpu: 50_000_100),
                    worker,
                ],
                at: time(1)
            ),
            state(.codexDesktop, .activeProcess)
        )
    }

    func testRemoteCodexDesktopWorkerReplacementResetsTheActivityBaseline() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 31, parent: 1, name: "sh")
        let appServer = sample(pid: 32, parent: 31, name: "codex", cpu: 100)
        _ = detector.update(
            processes: [
                launchShell,
                appServer,
                sample(pid: 33, parent: 32, name: "codex-code-mode-host", cpu: 200),
            ],
            at: time(0)
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                    sample(
                        pid: 33,
                        parent: 32,
                        name: "codex-code-mode-host",
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.codexDesktop, .activeProcess)
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                ],
                at: time(2)
            ),
            state(.codexDesktop, .recentActivity)
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                    sample(
                        pid: 36,
                        parent: 32,
                        name: "codex-code-mode-host",
                        cpu: 50_000_200
                    ),
                ],
                at: time(3)
            ),
            state(.codexDesktop, .activeProcess)
        )
    }

    func testRemoteCodexDesktopIdentitySurvivesUnavailableSnapshot() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 31, parent: 1, name: "sh")
        let appServer = sample(pid: 32, parent: 31, name: "codex", cpu: 100)
        _ = detector.update(
            processes: [
                launchShell,
                appServer,
                sample(pid: 33, parent: 32, name: "codex-code-mode-host", cpu: 200),
            ],
            at: time(0)
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                    sample(
                        pid: 33,
                        parent: 32,
                        name: "codex-code-mode-host",
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.codexDesktop, .activeProcess)
        )
        XCTAssertEqual(
            detector.update(
                processes: [launchShell],
                at: time(2),
                unavailableProcessIdentifiers: Set([32])
            ),
            state(.codexDesktop, .recentActivity)
        )
        XCTAssertEqual(
            detector.update(
                processes: [launchShell, appServer],
                at: time(3)
            ),
            state(.codexDesktop, .recentActivity)
        )
    }

    func testRemoteCodexDesktopIgnoresUnrelatedAppServerDescendantCPU() {
        var detector = AgentActivityDetector()
        let launchShell = sample(pid: 31, parent: 1, name: "sh")
        let appServer = sample(pid: 32, parent: 31, name: "codex", cpu: 100)
        let worker = sample(pid: 33, parent: 32, name: "codex-code-mode-host", cpu: 200)
        _ = detector.update(
            processes: [
                launchShell,
                appServer,
                worker,
                sample(pid: 34, parent: 32, name: "unrelated-helper", cpu: 300),
            ],
            at: time(0)
        )

        XCTAssertFalse(
            detector.update(
                processes: [
                    launchShell,
                    appServer,
                    worker,
                    sample(pid: 34, parent: 32, name: "unrelated-helper", cpu: 50_000_300),
                ],
                at: time(1)
            ).shouldHold
        )
    }

    func testHeadlessCodexCodeModeTreeRemainsCLIActivity() {
        var detector = AgentActivityDetector()
        let scriptShell = sample(pid: 37, parent: 12, name: "sh")
        let codex = sample(pid: 38, parent: 37, name: "codex", terminal: false, cpu: 100)
        let codeModeHost = sample(
            pid: 39,
            parent: 38,
            name: "codex-code-mode-host",
            cpu: 200
        )

        XCTAssertFalse(
            detector.update(
                processes: [scriptShell, codex, codeModeHost],
                at: time(0)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    scriptShell,
                    codex,
                    sample(pid: 39, parent: 38, name: "codex-code-mode-host", cpu: 50_000_200),
                ],
                at: time(1)
            ),
            state(.codexCLI, .activeProcess)
        )
    }

    func testTerminalCodexTreeRemainsCLIActivity() {
        var detector = AgentActivityDetector()
        let codeModeHost = sample(
            pid: 35,
            parent: 34,
            name: "codex-code-mode-host",
            cpu: 200
        )

        XCTAssertFalse(
            detector.update(
                processes: [
                    sample(pid: 34, name: "codex", terminal: true, cpu: 100),
                    codeModeHost,
                ],
                at: time(0)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.update(
                processes: [
                    sample(pid: 34, name: "codex", terminal: true, cpu: 50_000_100),
                    sample(
                        pid: 35,
                        parent: 34,
                        name: "codex-code-mode-host",
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.codexCLI, .activeProcess)
        )
    }

    func testGrokBuildDesktopChildIsNotAlsoReportedAsCLI() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 40,
            name: "Cursor",
            bundle: "com.todesktop.230313mzl4w4u92",
            cpu: 100
        )
        let child = sample(pid: 41, parent: 40, name: "agent-host-2.0.31-macos-aarch64", terminal: false)

        let result = detector.update(processes: [desktop, child], at: time(0))
        XCTAssertFalse(result.shouldHold)
        XCTAssertTrue(result.sources.isEmpty)
        var modes = DetectionModes()
        modes[.grokBuildCLI] = .running
        XCTAssertFalse(detector.resolve(activity: result, modes: modes, runningBundles: [], at: time(0)).shouldHold)
    }

    func testDesktopHelperCPUDoesNotCountAsRootActivity() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 46,
            name: "Cursor",
            bundle: "com.todesktop.230313mzl4w4u92",
            cpu: 100
        )
        _ = detector.update(
            processes: [
                desktop,
                sample(pid: 47, parent: 46, name: "Cursor Helper", cpu: 200),
            ],
            at: time(0)
        )

        XCTAssertFalse(
            detector.update(
                processes: [
                    desktop,
                    sample(pid: 47, parent: 46, name: "Cursor Helper", cpu: 50_000_200),
                ],
                at: time(1)
            ).shouldHold
        )
    }

    func testIntegratedTerminalCLIRemainsIndependentFromDesktopParent() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 40,
            name: "Cursor",
            bundle: "com.todesktop.230313mzl4w4u92",
            cpu: 100
        )
        let baseline = sample(
            pid: 41,
            parent: 40,
            name: "agent-host-2.0.31-macos-aarch64",
            terminal: true,
            cpu: 200
        )
        _ = detector.update(processes: [desktop, baseline], at: time(0))

        XCTAssertEqual(
            detector.update(
                processes: [
                    desktop,
                    sample(
                        pid: 41,
                        parent: 40,
                        name: "agent-host-2.0.31-macos-aarch64",
                        terminal: true,
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.grokBuildCLI, .activeProcess)
        )
    }

    func testMultipleDesktopInstancesAreUnionedBySurface() {
        var detector = AgentActivityDetector()
        let first = sample(
            pid: 42,
            name: "Cursor",
            bundle: "com.todesktop.230313mzl4w4u92",
            cpu: 100
        )
        let second = sample(
            pid: 43,
            name: "Cursor",
            bundle: "com.todesktop.230313mzl4w4u92",
            cpu: 200
        )
        _ = detector.update(processes: [first, second], at: time(0))

        XCTAssertEqual(
            detector.update(
                processes: [
                    first,
                    sample(
                        pid: 43,
                        name: "Cursor",
                        bundle: "com.todesktop.230313mzl4w4u92",
                        cpu: 50_000_200
                    ),
                ],
                at: time(1)
            ),
            state(.grokBuildDesktop, .activeProcess)
        )
    }

    func testClaudeLocalAgentExitBecomesRecentThenExpires() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 44,
            name: "Claude",
            bundle: "com.anthropic.claudefordesktop",
            cpu: 100
        )
        let localAgent = sample(pid: 45, parent: 44, name: "claude", terminal: false)

        XCTAssertEqual(
            detector.update(processes: [desktop, localAgent], at: time(0)),
            state(.claudeDesktop, .activeProcess)
        )
        XCTAssertEqual(
            detector.update(processes: [desktop], at: time(1)),
            state(.claudeDesktop, .recentActivity)
        )
        XCTAssertFalse(detector.update(processes: [desktop], at: time(1_800)).shouldHold)
    }

    func testMultipleAutomaticSourcesAreUnionedAndExitIndependently() {
        var detector = AgentActivityDetector()
        let codexBaseline = sample(pid: 50, name: "codex", terminal: false, cpu: 100)
        let grokBaseline = sample(pid: 60, name: "grok-macos-aarch64", terminal: false, cpu: 100)
        _ = detector.update(processes: [codexBaseline, grokBaseline], at: time(0))

        let both = detector.update(
            processes: [
                sample(pid: 50, name: "codex", terminal: false, cpu: 50_000_100),
                sample(pid: 60, name: "grok-macos-aarch64", terminal: false, cpu: 50_000_100),
            ],
            at: time(1)
        )
        XCTAssertEqual(Set(both.sources.map(\.surface)), Set([.codexCLI, .grokBuildCLI]))
        XCTAssertTrue(both.shouldHold)

        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 60, name: "grok-macos-aarch64", terminal: false, cpu: 100_000_100)],
                at: time(2)
            ),
            state(.grokBuildCLI, .activeProcess)
        )
    }

    func testPIDReuseDoesNotInheritRecentActivity() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 70, start: 1, name: "codex", terminal: true, cpu: 100)],
            at: time(0)
        )
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 70, start: 1, name: "codex", terminal: true, cpu: 50_000_100)],
                at: time(1)
            ).shouldHold
        )

        let reused = detector.update(
            processes: [sample(pid: 70, start: 2, name: "codex", terminal: true, cpu: 500)],
            at: time(2)
        )
        XCTAssertFalse(reused.shouldHold)
    }

    func testClockRegressionDoesNotExpireRecentActivity() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 80, name: "grok-macos-x86_64", terminal: true, cpu: 100)],
            at: time(100)
        )
        _ = detector.update(
            processes: [sample(pid: 80, name: "grok-macos-x86_64", terminal: true, cpu: 50_000_100)],
            at: time(101)
        )

        XCTAssertEqual(
            detector.update(
                processes: [sample(pid: 80, name: "grok-macos-x86_64", terminal: true, cpu: 50_000_100)],
                at: time(99)
            ),
            state(.grokBuildCLI, .recentActivity)
        )
    }

    func testContinuousActivityRemainsHeldBeyondEightHours() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 90, name: "codex", terminal: false, cpu: 100)],
            at: time(0)
        )
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 90, name: "codex", terminal: false, cpu: 50_000_100)],
                at: time(5)
            ).shouldHold
        )
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 90, name: "codex", terminal: false, cpu: 100_000_100)],
                at: time(8 * 60 * 60 + 1)
            ).shouldHold
        )
    }

    func testSamplingFailureRetainsEvidenceWithoutCreatingIdleTransition() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 92, name: "codex", terminal: false, cpu: 100)],
            at: time(0)
        )
        let active = sample(pid: 92, name: "codex", terminal: false, cpu: 50_000_100)
        XCTAssertTrue(detector.update(processes: [active], at: time(1)).shouldHold)

        let retained = detector.tickWithoutSnapshot(at: time(100))
        XCTAssertTrue(retained.shouldHold)
        XCTAssertEqual(retained.sources, [
            AutomaticWakeSource(surface: .codexCLI, evidence: .recentActivity),
        ])
        XCTAssertTrue(detector.tickWithoutSnapshot(at: time(101)).shouldHold)
        XCTAssertTrue(detector.update(processes: [active], at: time(102)).shouldHold)
    }

    func testPerProcessSamplingFailureRetainsEvidence() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 93, name: "codex", terminal: false, cpu: 100)],
            at: time(0)
        )
        let active = sample(pid: 93, name: "codex", terminal: false, cpu: 50_000_100)
        XCTAssertTrue(detector.update(processes: [active], at: time(1)).shouldHold)

        let retained = detector.update(
            processes: [],
            at: time(100),
            unavailableProcessIdentifiers: Set([93])
        )
        XCTAssertTrue(retained.shouldHold)
        XCTAssertTrue(
            detector.update(
                processes: [],
                at: time(101),
                unavailableProcessIdentifiers: Set([93])
            ).shouldHold
        )
        XCTAssertTrue(detector.update(processes: [active], at: time(102)).shouldHold)
        XCTAssertFalse(detector.update(processes: [], at: time(103)).shouldHold)
    }

    func testSamplingFailureEvidenceExpiresAfterQuietPeriod() {
        var detector = AgentActivityDetector(quietPeriodSeconds: 10)
        _ = detector.update(
            processes: [sample(pid: 94, name: "codex", terminal: false, cpu: 100)],
            at: time(0)
        )
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 94, name: "codex", terminal: false, cpu: 50_000_100)],
                at: time(1)
            ).shouldHold
        )

        XCTAssertEqual(
            detector.update(
                processes: [],
                at: time(10),
                unavailableProcessIdentifiers: Set([94])
            ),
            state(.codexCLI, .recentActivity)
        )
        XCTAssertFalse(
            detector.update(
                processes: [],
                at: time(11),
                unavailableProcessIdentifiers: Set([94])
            ).shouldHold
        )
    }

    func testDisabledSurfaceDoesNotCreateSessionState() {
        var detector = AgentActivityDetector()
        let baseline = sample(pid: 100, name: "codex", terminal: false, cpu: 100)
        let active = sample(pid: 100, name: "codex", terminal: false, cpu: 50_000_100)

        XCTAssertFalse(
            detector.update(
                processes: [baseline],
                at: time(0),
                enabledSurfaces: Set([.claudeCLI])
            ).shouldHold
        )
        XCTAssertFalse(
            detector.update(
                processes: [active],
                at: time(1),
                enabledSurfaces: Set([.claudeCLI])
            ).shouldHold
        )
        XCTAssertFalse(detector.update(processes: [active], at: time(2)).shouldHold)
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 100, name: "codex", terminal: false, cpu: 100_000_100)],
                at: time(3)
            ).shouldHold
        )
    }

    func testDisabledDesktopHelperIsNotReclassifiedAsCLI() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 110,
            name: "Claude",
            bundle: "com.anthropic.claudefordesktop",
            cpu: 100
        )
        let helper = sample(pid: 111, parent: 110, name: "claude", terminal: false, cpu: 100)

        _ = detector.update(
            processes: [desktop, helper],
            at: time(0),
            enabledSurfaces: Set([.claudeCLI])
        )
        let state = detector.update(
            processes: [
                desktop,
                sample(pid: 111, parent: 110, name: "claude", terminal: false, cpu: 60_000_100),
            ],
            at: time(1),
            enabledSurfaces: Set([.claudeCLI])
        )
        XCTAssertFalse(state.shouldHold)
        XCTAssertTrue(state.sources.isEmpty)
    }

    func testUnknownDesktopBundleIsNotClassifiedAsHeadlessCLI() {
        var detector = AgentActivityDetector()
        let desktop = sample(
            pid: 120,
            name: "Cursor",
            bundle: "com.example.cursor-preview",
            cpu: 100
        )

        _ = detector.update(processes: [desktop], at: time(0))
        let state = detector.update(
            processes: [
                sample(
                    pid: 120,
                    name: "Cursor",
                    bundle: "com.example.cursor-preview",
                    cpu: 60_000_100
                ),
            ],
            at: time(1)
        )
        XCTAssertFalse(state.shouldHold)
        XCTAssertTrue(state.sources.isEmpty)
    }

    func testAutomaticStateCanBeRestrictedImmediatelyAfterPreferenceChange() {
        let state = AutomaticWakeState(
            shouldHold: true,
            sources: [
                AutomaticWakeSource(surface: .codexCLI, evidence: .activeProcess),
                AutomaticWakeSource(surface: .claudeCLI, evidence: .recentActivity),
            ]
        )

        XCTAssertEqual(
            state.restricted(to: Set([.claudeCLI])),
            AutomaticWakeState(
                shouldHold: true,
                sources: [
                    AutomaticWakeSource(surface: .claudeCLI, evidence: .recentActivity),
                ]
            )
        )
        XCTAssertEqual(
            state.restricted(to: []),
            AutomaticWakeState(shouldHold: false, sources: [])
        )
    }

    func testSnapshotFailureDoesNotRestoreDisabledSurface() {
        var detector = AgentActivityDetector()
        _ = detector.update(
            processes: [sample(pid: 101, name: "codex", terminal: false, cpu: 100)],
            at: time(0)
        )
        XCTAssertTrue(
            detector.update(
                processes: [sample(pid: 101, name: "codex", terminal: false, cpu: 50_000_100)],
                at: time(1)
            ).shouldHold
        )
        XCTAssertEqual(
            detector.tickWithoutSnapshot(
                at: time(2),
                enabledSurfaces: Set([.claudeCLI])
            ),
            AutomaticWakeState(shouldHold: false, sources: [])
        )
    }

    private func time(_ seconds: UInt64) -> MonotonicTime {
        MonotonicTime(seconds: seconds)
    }

    private func state(
        _ surface: AgentSurface,
        _ evidence: AgentActivityEvidence
    ) -> AutomaticWakeState {
        AutomaticWakeState(
            shouldHold: true,
            sources: [AutomaticWakeSource(surface: surface, evidence: evidence)]
        )
    }

    private func sample(
        pid: Int32,
        start: UInt64 = 1,
        parent: Int32? = nil,
        name: String,
        bundle: String? = nil,
        terminal: Bool = false,
        cpu: UInt64 = 0
    ) -> AgentProcessSample {
        AgentProcessSample(
            identity: AgentProcessIdentity(
                processIdentifier: pid,
                startTimeMicroseconds: start
            ),
            parentProcessIdentifier: parent,
            executableName: name,
            bundleIdentifier: bundle,
            hasControllingTerminal: terminal,
            cumulativeCPUTimeNanoseconds: cpu
        )
    }
}
