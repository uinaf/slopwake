import AppKit
import Foundation
import SlopwakeCore

@MainActor
final class AutomaticWakeMonitor {
    private let snapshotSource: any ProcessSnapshotSourcing
    private let bundleIdentifiers: @MainActor () -> [pid_t: String]
    private let currentTime: @MainActor () -> MonotonicTime
    private var detector: AgentActivityDetector
    private var pollingTask: Task<Void, Never>?

    private var activity = AutomaticWakeState(shouldHold: false, sources: [])
    var enabledSurfaces = Set(AgentSurface.allCases) {
        didSet { refreshState() }
    }
    var keepsOpenCodeAwake = false {
        didSet { refreshState() }
    }

    private(set) var state = AutomaticWakeState(
        shouldHold: false,
        sources: []
    )
    var stateChangeHandler: ((AutomaticWakeState) -> Void)?

    init(
        snapshotSource: any ProcessSnapshotSourcing = SystemProcessSnapshotSource(),
        detector: AgentActivityDetector = AgentActivityDetector(),
        bundleIdentifiers: @escaping @MainActor () -> [pid_t: String] = {
            var identifiers: [pid_t: String] = [:]
            for application in NSWorkspace.shared.runningApplications {
                if let bundleIdentifier = application.bundleIdentifier {
                    identifiers[application.processIdentifier] = bundleIdentifier
                }
            }
            return identifiers
        },
        currentTime: @escaping @MainActor () -> MonotonicTime = {
            MonotonicTime(seconds: UInt64(ProcessInfo.processInfo.systemUptime))
        }
    ) {
        self.snapshotSource = snapshotSource
        self.detector = detector
        self.bundleIdentifiers = bundleIdentifiers
        self.currentTime = currentTime
    }

    func start() {
        guard pollingTask == nil else {
            return
        }
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard !Task.isCancelled, let self else {
                    return
                }
                await poll()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    func poll() async {
        let bundleIdentifiers = bundleIdentifiers()
        let snapshotSource = snapshotSource
        let sampledProcesses = await Task.detached {
            snapshotSource.snapshot(bundleIdentifiers: bundleIdentifiers)
        }.value
        guard !Task.isCancelled else {
            return
        }
        let now = currentTime()
        if let snapshot = sampledProcesses {
            activity = detector.update(
                processes: snapshot.processes,
                at: now,
                unavailableProcessIdentifiers: snapshot.unavailableProcessIdentifiers,
                enabledSurfaces: enabledSurfaces
            )
        } else {
            activity = detector.tickWithoutSnapshot(
                at: now,
                enabledSurfaces: enabledSurfaces
            )
        }
        refreshState(using: bundleIdentifiers)
    }

    private func refreshState(using identifiers: [pid_t: String]? = nil) {
        var nextState = activity.restricted(to: enabledSurfaces)
        if keepsOpenCodeAwake && enabledSurfaces.contains(.opencodeDesktop) {
            nextState = AgentActivityDetector.usingOpenCodePresence(
                insteadOfActivityIn: nextState,
                runningBundles: (identifiers ?? bundleIdentifiers()).values
            )
        }
        guard nextState != state else {
            return
        }
        state = nextState
        stateChangeHandler?(nextState)
    }
}
