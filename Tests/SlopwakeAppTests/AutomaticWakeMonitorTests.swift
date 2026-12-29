import SlopwakeCore
import Synchronization
@testable import slopwake
import XCTest

@MainActor
final class AutomaticWakeMonitorTests: XCTestCase {
    func testOpenCodePresenceSurvivesQuietAndMissingSamplesUntilLastAppQuits() async {
        let apps = Mutex<[pid_t: String]>([1: "ai.opencode.desktop", 2: "anomaly.opencode-rune.beta"])
        let seconds = Mutex<UInt64>(0)
        let monitor = AutomaticWakeMonitor(
            snapshotSource: FakeProcessSnapshotSource(result: nil),
            bundleIdentifiers: { apps.withLock { $0 } },
            currentTime: { MonotonicTime(seconds: seconds.withLock { $0 }) }
        )
        await monitor.poll()
        XCTAssertFalse(monitor.state.shouldHold)
        monitor.keepsOpenCodeAwake = true
        XCTAssertEqual(monitor.state.sources, [
            AutomaticWakeSource(surface: .opencodeDesktop, evidence: .appRunning)
        ])
        apps.withLock { $0[1] = nil }
        seconds.withLock { $0 = 3_600 }
        await monitor.poll()
        XCTAssertTrue(monitor.state.shouldHold)
        monitor.keepsOpenCodeAwake = false
        XCTAssertFalse(monitor.state.shouldHold)
        monitor.keepsOpenCodeAwake = true
        monitor.enabledSurfaces.remove(.opencodeDesktop)
        XCTAssertFalse(monitor.state.shouldHold)
        monitor.enabledSurfaces.insert(.opencodeDesktop)
        XCTAssertTrue(monitor.state.shouldHold)
        apps.withLock { $0 = [3: "com.openai.codex"] }
        await monitor.poll()
        XCTAssertFalse(monitor.state.shouldHold)
    }

    func testActiveCLISnapshotPublishesHoldStateAndIdleDaemonStaysIdle() async {
        let snapshotSource = FakeProcessSnapshotSource(
            result: SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "opencode", cpu: 100)],
                unavailableProcessIdentifiers: []
            )
        )
        let clock = Mutex(MonotonicTime(seconds: 0))
        let monitor = AutomaticWakeMonitor(
            snapshotSource: snapshotSource,
            bundleIdentifiers: { [:] },
            currentTime: { clock.withLock { $0 } }
        )
        var publications = 0
        monitor.stateChangeHandler = { _ in publications += 1 }

        await monitor.poll()
        XCTAssertFalse(monitor.state.shouldHold)
        XCTAssertEqual(publications, 0)

        snapshotSource.setResult(
            SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "opencode", cpu: 50_000_100)],
                unavailableProcessIdentifiers: []
            )
        )
        clock.withLock { $0 = MonotonicTime(seconds: 5) }
        await monitor.poll()

        XCTAssertEqual(
            monitor.state,
            AutomaticWakeState(
                shouldHold: true,
                sources: [AutomaticWakeSource(surface: .opencodeCLI, evidence: .activeProcess)]
            )
        )
        XCTAssertEqual(publications, 1)

        snapshotSource.setResult(
            SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "opencode", cpu: 100_000_100)],
                unavailableProcessIdentifiers: []
            )
        )
        clock.withLock { $0 = MonotonicTime(seconds: 10) }
        await monitor.poll()
        XCTAssertEqual(publications, 1)
    }

    func testDisabledSurfaceDoesNotPublishHoldState() async {
        let snapshotSource = FakeProcessSnapshotSource(
            result: SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "codex", cpu: 100)],
                unavailableProcessIdentifiers: []
            )
        )
        let clock = Mutex(MonotonicTime(seconds: 0))
        let monitor = AutomaticWakeMonitor(
            snapshotSource: snapshotSource,
            bundleIdentifiers: { [:] },
            currentTime: { clock.withLock { $0 } }
        )
        monitor.enabledSurfaces = []
        var publications = 0
        monitor.stateChangeHandler = { _ in publications += 1 }

        await monitor.poll()
        snapshotSource.setResult(
            SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "codex", cpu: 50_000_100)],
                unavailableProcessIdentifiers: []
            )
        )
        clock.withLock { $0 = MonotonicTime(seconds: 5) }
        await monitor.poll()

        XCTAssertFalse(monitor.state.shouldHold)
        XCTAssertEqual(publications, 0)
    }

    func testSamplingFailureRetainsHoldWithoutCallingNSWorkspace() async {
        let snapshotSource = FakeProcessSnapshotSource(
            result: SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "codex", cpu: 100)],
                unavailableProcessIdentifiers: []
            )
        )
        let clock = Mutex(MonotonicTime(seconds: 0))
        let monitor = AutomaticWakeMonitor(
            snapshotSource: snapshotSource,
            bundleIdentifiers: { [:] },
            currentTime: { clock.withLock { $0 } }
        )
        await monitor.poll()
        snapshotSource.setResult(
            SystemProcessSnapshot(
                processes: [sample(pid: 10, name: "codex", cpu: 50_000_100)],
                unavailableProcessIdentifiers: []
            )
        )
        clock.withLock { $0 = MonotonicTime(seconds: 5) }
        await monitor.poll()
        XCTAssertTrue(monitor.state.shouldHold)

        snapshotSource.setResult(nil)
        clock.withLock { $0 = MonotonicTime(seconds: 10) }
        await monitor.poll()

        XCTAssertTrue(monitor.state.shouldHold)
        XCTAssertEqual(monitor.state.sources.map(\.surface), [.codexCLI])
    }
}

private final class FakeProcessSnapshotSource: ProcessSnapshotSourcing {
    private let storage: Mutex<SystemProcessSnapshot?>

    init(result: SystemProcessSnapshot?) {
        storage = Mutex(result)
    }

    func setResult(_ result: SystemProcessSnapshot?) {
        storage.withLock { $0 = result }
    }

    func snapshot(bundleIdentifiers: [pid_t: String]) -> SystemProcessSnapshot? {
        storage.withLock { $0 }
    }
}

private func sample(pid: Int32, name: String, cpu: UInt64 = 0) -> AgentProcessSample {
    AgentProcessSample(
        identity: AgentProcessIdentity(processIdentifier: pid, startTimeMicroseconds: 1),
        executableName: name,
        hasControllingTerminal: false,
        cumulativeCPUTimeNanoseconds: cpu
    )
}
