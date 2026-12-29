import Foundation

public enum AgentSurface: String, CaseIterable, Hashable, Sendable {
    case opencodeDesktop
    case opencodeCLI
    case codexDesktop
    case codexCLI
    case claudeDesktop
    case claudeCLI
    // Keep the pre-rebrand identifiers used in saved detector preferences.
    case grokBuildDesktop = "cursorDesktop"
    case grokBuildCLI = "cursorCLI"

    public var displayName: String {
        switch self {
        case .opencodeDesktop: "OpenCode Desktop"
        case .opencodeCLI: "OpenCode CLI"
        case .codexDesktop: "Codex Desktop"
        case .codexCLI: "Codex CLI"
        case .claudeDesktop: "Claude Desktop"
        case .claudeCLI: "Claude CLI"
        case .grokBuildDesktop: "Grok Build Desktop"
        case .grokBuildCLI: "Grok Build CLI"
        }
    }
}

public enum AgentActivityEvidence: String, Equatable, Sendable {
    case appRunning = "running"
    case activeProcess = "active process"
    case recentActivity = "recent activity"
}

public struct MonotonicTime: Equatable, Sendable {
    public let seconds: UInt64

    public init(seconds: UInt64) {
        self.seconds = seconds
    }
}

public struct AgentProcessIdentity: Hashable, Sendable {
    public let processIdentifier: Int32
    public let startTimeMicroseconds: UInt64

    public init(processIdentifier: Int32, startTimeMicroseconds: UInt64) {
        self.processIdentifier = processIdentifier
        self.startTimeMicroseconds = startTimeMicroseconds
    }
}

public struct AgentProcessSample: Equatable, Sendable {
    public let identity: AgentProcessIdentity
    public let parentProcessIdentifier: Int32?
    public let executableName: String
    public let bundleIdentifier: String?
    public let hasControllingTerminal: Bool
    public let cumulativeCPUTimeNanoseconds: UInt64

    public init(
        identity: AgentProcessIdentity,
        parentProcessIdentifier: Int32? = nil,
        executableName: String,
        bundleIdentifier: String? = nil,
        hasControllingTerminal: Bool,
        cumulativeCPUTimeNanoseconds: UInt64
    ) {
        self.identity = identity
        self.parentProcessIdentifier = parentProcessIdentifier
        self.executableName = executableName
        self.bundleIdentifier = bundleIdentifier
        self.hasControllingTerminal = hasControllingTerminal
        self.cumulativeCPUTimeNanoseconds = cumulativeCPUTimeNanoseconds
    }
}

public struct AutomaticWakeSource: Equatable, Sendable {
    public let surface: AgentSurface
    public let evidence: AgentActivityEvidence

    public init(surface: AgentSurface, evidence: AgentActivityEvidence) {
        self.surface = surface
        self.evidence = evidence
    }
}

public struct AutomaticWakeState: Equatable, Sendable {
    public let shouldHold: Bool
    public let sources: [AutomaticWakeSource]

    public init(
        shouldHold: Bool,
        sources: [AutomaticWakeSource]
    ) {
        self.shouldHold = shouldHold
        self.sources = sources
    }

    public func restricted(to enabledSurfaces: Set<AgentSurface>) -> AutomaticWakeState {
        let restrictedSources = sources.filter { enabledSurfaces.contains($0.surface) }
        return AutomaticWakeState(
            shouldHold: shouldHold && !restrictedSources.isEmpty,
            sources: restrictedSources
        )
    }
}

public struct AgentActivityDetector: Sendable {
    public static let defaultQuietPeriodSeconds: UInt64 = 30 * 60
    public static let minimumActivityCPUTimeNanoseconds: UInt64 = 50_000_000

    private struct SessionKey: Hashable, Sendable {
        let surface: AgentSurface
        let identity: AgentProcessIdentity
    }

    private struct SessionState: Sendable {
        var lastCPUTimeNanoseconds: UInt64
        var lastActivity: MonotonicTime?
    }

    private struct ActivityTreeState: Sendable {
        var cpuTimeByProcess: [AgentProcessIdentity: UInt64]
        var cumulativeCPUTimeNanoseconds: UInt64
    }

    private let quietPeriodSeconds: UInt64
    private var sessions: [SessionKey: SessionState] = [:]
    private var lastSeen: [SessionKey: MonotonicTime] = [:]
    private var remoteCodexDesktopRoots: Set<AgentProcessIdentity> = []
    private var activityTreeStates: [SessionKey: ActivityTreeState] = [:]

    public init(quietPeriodSeconds: UInt64 = Self.defaultQuietPeriodSeconds) {
        self.quietPeriodSeconds = quietPeriodSeconds
    }

    public mutating func update(
        processes: [AgentProcessSample],
        at now: MonotonicTime,
        unavailableProcessIdentifiers: Set<Int32> = [],
        enabledSurfaces: Set<AgentSurface> = Set(AgentSurface.allCases)
    ) -> AutomaticWakeState {
        var processesByIdentifier: [Int32: AgentProcessSample] = [:]
        for process in processes {
            processesByIdentifier[process.identity.processIdentifier] = process
        }
        let normalizedProcesses = Array(processesByIdentifier.values)
        let children = Dictionary(grouping: normalizedProcesses, by: \.parentProcessIdentifier)
        let currentIdentities = Set(normalizedProcesses.map(\.identity))
        let desktopRoots = desktopRootProcesses(
            in: normalizedProcesses,
            currentIdentities: currentIdentities,
            processesByIdentifier: processesByIdentifier,
            unavailableProcessIdentifiers: unavailableProcessIdentifiers
        )
        var currentSessionKeys: Set<SessionKey> = []
        lastSeen = lastSeen.filter {
            unavailableProcessIdentifiers.contains($0.key.identity.processIdentifier) &&
                enabledSurfaces.contains($0.key.surface) &&
                elapsedSeconds(from: $0.value, to: now) < quietPeriodSeconds
        }
        var evidenceBySurface: [AgentSurface: AgentActivityEvidence] = [:]

        for (surface, roots) in desktopRoots {
            guard enabledSurfaces.contains(surface) else {
                continue
            }
            for root in roots {
                let sessionKey = SessionKey(surface: surface, identity: root.identity)
                if root.bundleIdentifier == nil {
                    lastSeen[sessionKey] = now
                }
                currentSessionKeys.insert(sessionKey)
                let hasLocalAgent = surface == .claudeDesktop && normalizedProcesses.contains { process in
                    Self.claudeLocalAgentNames.contains(process.executableName.lowercased()) &&
                        isDescendant(
                            process,
                            of: root.identity.processIdentifier,
                            processesByIdentifier: processesByIdentifier
                        )
                }
                let activitySample = aggregateActivity(
                    for: sessionKey,
                    root: root,
                    activityProcesses: activityTree(root: root, surface: surface, children: children),
                    currentIdentities: currentIdentities,
                    unavailableProcessIdentifiers: unavailableProcessIdentifiers
                )
                if let evidence = activityEvidence(
                    for: sessionKey,
                    sample: activitySample,
                    at: now,
                    forceActive: hasLocalAgent
                ) {
                    evidenceBySurface[surface] = stronger(evidenceBySurface[surface], evidence)
                }
            }
        }

        for process in normalizedProcesses {
            guard let surface = cliSurface(for: process.executableName),
                  enabledSurfaces.contains(surface),
                  process.bundleIdentifier == nil,
                  !isCodexManagedDaemonUpdater(process, children: children[process.identity.processIdentifier] ?? []),
                  process.hasControllingTerminal || !belongsToDesktopApp(
                      process,
                      surface: surface,
                      desktopRoots: desktopRoots,
                      processesByIdentifier: processesByIdentifier
                  ) else {
                continue
            }

            let sessionKey = SessionKey(surface: surface, identity: process.identity)
            lastSeen[sessionKey] = now
            currentSessionKeys.insert(sessionKey)
            let activitySample = aggregateActivity(
                for: sessionKey,
                root: process,
                activityProcesses: activityTree(root: process, surface: surface, children: children),
                currentIdentities: currentIdentities,
                unavailableProcessIdentifiers: unavailableProcessIdentifiers
            )
            if let evidence = activityEvidence(
                for: sessionKey,
                sample: activitySample,
                at: now,
                forceActive: false
            ) {
                evidenceBySurface[surface] = stronger(evidenceBySurface[surface], evidence)
            }
        }

        for (sessionKey, session) in sessions
        where unavailableProcessIdentifiers.contains(sessionKey.identity.processIdentifier) &&
            enabledSurfaces.contains(sessionKey.surface) {
            if let evidence = retainedEvidence(for: session, at: now) {
                currentSessionKeys.insert(sessionKey)
                evidenceBySurface[sessionKey.surface] = stronger(
                    evidenceBySurface[sessionKey.surface],
                    evidence
                )
            }
        }

        sessions = sessions.filter { currentSessionKeys.contains($0.key) }
        activityTreeStates = activityTreeStates.filter { currentSessionKeys.contains($0.key) }
        let sources = evidenceBySurface
            .map { AutomaticWakeSource(surface: $0.key, evidence: $0.value) }
            .sorted { $0.surface.rawValue < $1.surface.rawValue }
        return resolveHoldState(sources: sources)
    }

    public mutating func tickWithoutSnapshot(
        at now: MonotonicTime,
        enabledSurfaces: Set<AgentSurface> = Set(AgentSurface.allCases)
    ) -> AutomaticWakeState {
        var evidenceBySurface: [AgentSurface: AgentActivityEvidence] = [:]
        for (sessionKey, session) in sessions
        where enabledSurfaces.contains(sessionKey.surface) {
            if let evidence = retainedEvidence(for: session, at: now) {
                evidenceBySurface[sessionKey.surface] = stronger(
                    evidenceBySurface[sessionKey.surface],
                    evidence
                )
            }
        }
        let sources = evidenceBySurface
            .map { AutomaticWakeSource(surface: $0.key, evidence: $0.value) }
            .sorted { $0.surface.rawValue < $1.surface.rawValue }
        return resolveHoldState(sources: sources)
    }

    private func resolveHoldState(sources: [AutomaticWakeSource]) -> AutomaticWakeState {
        AutomaticWakeState(shouldHold: !sources.isEmpty, sources: sources)
    }

    private mutating func activityEvidence(
        for sessionKey: SessionKey,
        sample: AgentProcessSample,
        at now: MonotonicTime,
        forceActive: Bool
    ) -> AgentActivityEvidence? {
        var session = sessions[sessionKey] ?? SessionState(
            lastCPUTimeNanoseconds: sample.cumulativeCPUTimeNanoseconds,
            lastActivity: nil
        )
        let cpuTimeDelta = sample.cumulativeCPUTimeNanoseconds >= session.lastCPUTimeNanoseconds
            ? sample.cumulativeCPUTimeNanoseconds - session.lastCPUTimeNanoseconds
            : 0
        let counterAdvanced = cpuTimeDelta >= Self.minimumActivityCPUTimeNanoseconds
        session.lastCPUTimeNanoseconds = sample.cumulativeCPUTimeNanoseconds
        if forceActive || counterAdvanced {
            session.lastActivity = now
        }
        let evidence: AgentActivityEvidence?
        if forceActive || counterAdvanced {
            evidence = .activeProcess
        } else if let lastActivity = session.lastActivity,
                  elapsedSeconds(from: lastActivity, to: now) < quietPeriodSeconds {
            evidence = .recentActivity
        } else {
            evidence = nil
        }
        sessions[sessionKey] = session
        return evidence
    }

    private func retainedEvidence(
        for session: SessionState,
        at now: MonotonicTime
    ) -> AgentActivityEvidence? {
        guard let lastActivity = session.lastActivity,
              elapsedSeconds(from: lastActivity, to: now) < quietPeriodSeconds else {
            return nil
        }
        return .recentActivity
    }

    private mutating func desktopRootProcesses(
        in processes: [AgentProcessSample],
        currentIdentities: Set<AgentProcessIdentity>,
        processesByIdentifier: [Int32: AgentProcessSample],
        unavailableProcessIdentifiers: Set<Int32>
    ) -> [AgentSurface: [AgentProcessSample]] {
        remoteCodexDesktopRoots = remoteCodexDesktopRoots.filter { identity in
            currentIdentities.contains(identity) ||
                unavailableProcessIdentifiers.contains(identity.processIdentifier)
        }
        var roots: [AgentSurface: [AgentProcessSample]] = [:]
        for process in processes {
            if let bundleIdentifier = process.bundleIdentifier,
               let surface = Self.desktopSurface(for: bundleIdentifier) {
                roots[surface, default: []].append(process)
                continue
            }
            if remoteCodexDesktopRoots.contains(process.identity) || isRemoteCodexDesktopRoot(
                process,
                processes: processes,
                processesByIdentifier: processesByIdentifier
            ) {
                remoteCodexDesktopRoots.insert(process.identity)
                roots[.codexDesktop, default: []].append(process)
            }
        }
        return roots
    }

    private func isRemoteCodexDesktopRoot(
        _ process: AgentProcessSample,
        processes: [AgentProcessSample],
        processesByIdentifier: [Int32: AgentProcessSample]
    ) -> Bool {
        guard process.executableName.lowercased() == "codex",
              !process.hasControllingTerminal,
              let parentProcessIdentifier = process.parentProcessIdentifier,
              let launchShell = processesByIdentifier[parentProcessIdentifier],
              launchShell.executableName.lowercased() == "sh",
              launchShell.parentProcessIdentifier == 1 else {
            return false
        }
        return processes.contains { candidate in
            Self.codexDesktopWorkerNames.contains(candidate.executableName.lowercased()) &&
                isDescendant(
                    candidate,
                    of: process.identity.processIdentifier,
                    processesByIdentifier: processesByIdentifier
                )
        }
    }

    private func activityTree(
        root: AgentProcessSample,
        surface: AgentSurface,
        children: [Int32?: [AgentProcessSample]]
    ) -> [AgentProcessSample] {
        let workerNames: Set<String>
        switch surface {
        case .claudeDesktop, .grokBuildDesktop:
            return [root]
        case .opencodeDesktop:
            workerNames = Self.opencodeDesktopWorkerNames
        case .codexDesktop:
            workerNames = root.bundleIdentifier == nil
                ? Self.codexDesktopWorkerNames : Self.localCodexDesktopWorkerNames
        default:
            workerNames = []
        }
        var tree = [root]
        var visited: Set<Int32> = [root.identity.processIdentifier]
        var pending = [(root.identity.processIdentifier, workerNames.isEmpty)]
        while let (parent, insideWorker) = pending.popLast() {
            for child in children[parent] ?? [] {
                guard visited.insert(child.identity.processIdentifier).inserted,
                      child.bundleIdentifier.flatMap(Self.desktopSurface) == nil else {
                    continue
                }
                let worker = workerNames.contains(child.executableName.lowercased()) &&
                    (root.bundleIdentifier == nil || !child.hasControllingTerminal)
                if !worker && cliSurface(for: child.executableName) != nil {
                    continue
                }
                if insideWorker || worker {
                    tree.append(child)
                }
                pending.append((child.identity.processIdentifier, insideWorker || worker))
            }
        }
        return tree
    }

    private func isCodexManagedDaemonUpdater(
        _ process: AgentProcessSample,
        children: [AgentProcessSample]
    ) -> Bool {
        guard process.executableName.lowercased() == "codex",
              !process.hasControllingTerminal,
              process.parentProcessIdentifier == 1 else {
            return false
        }
        return children.contains { candidate in
            candidate.executableName.lowercased() == "codex" && !candidate.hasControllingTerminal
        }
    }

    private mutating func aggregateActivity(
        for sessionKey: SessionKey,
        root: AgentProcessSample,
        activityProcesses: [AgentProcessSample],
        currentIdentities: Set<AgentProcessIdentity>,
        unavailableProcessIdentifiers: Set<Int32>
    ) -> AgentProcessSample {
        var state = activityTreeStates[sessionKey] ?? ActivityTreeState(
            cpuTimeByProcess: [:],
            cumulativeCPUTimeNanoseconds: 0
        )
        let isInitialSample = state.cpuTimeByProcess.isEmpty
        var observedDelta: UInt64 = 0
        for process in activityProcesses {
            let processCPUTime = process.cumulativeCPUTimeNanoseconds
            let processDelta: UInt64
            if let previousCPUTime = state.cpuTimeByProcess[process.identity] {
                processDelta = processCPUTime >= previousCPUTime
                    ? processCPUTime - previousCPUTime
                    : 0
            } else {
                processDelta = isInitialSample ? 0 : processCPUTime
            }
            let sum = observedDelta.addingReportingOverflow(processDelta)
            observedDelta = sum.overflow ? .max : sum.partialValue
            state.cpuTimeByProcess[process.identity] = processCPUTime
        }
        state.cpuTimeByProcess = state.cpuTimeByProcess.filter { identity, _ in
            currentIdentities.contains(identity) ||
                unavailableProcessIdentifiers.contains(identity.processIdentifier)
        }
        let cumulativeSum = state.cumulativeCPUTimeNanoseconds.addingReportingOverflow(observedDelta)
        state.cumulativeCPUTimeNanoseconds = cumulativeSum.overflow ? .max : cumulativeSum.partialValue
        activityTreeStates[sessionKey] = state
        return AgentProcessSample(
            identity: root.identity,
            parentProcessIdentifier: root.parentProcessIdentifier,
            executableName: root.executableName,
            bundleIdentifier: root.bundleIdentifier,
            hasControllingTerminal: root.hasControllingTerminal,
            cumulativeCPUTimeNanoseconds: state.cumulativeCPUTimeNanoseconds
        )
    }

    private func cliSurface(for executableName: String) -> AgentSurface? {
        let name = executableName.lowercased()
        switch name {
        case "opencode", "opencode-cli": return .opencodeCLI
        case "codex": return .codexCLI
        case "claude": return .claudeCLI
        case "grok-build", "grok-macos-aarch64", "grok-macos-x86_64": return .grokBuildCLI
        default:
            guard name.hasPrefix("agent-host-"),
                  name.wholeMatch(of: #/agent-host-[0-9]+\.[0-9]+\.[0-9]+-macos-(aarch64|x86_64)/#) != nil
            else { return nil }
            return .grokBuildCLI
        }
    }

    private func belongsToDesktopApp(
        _ process: AgentProcessSample,
        surface: AgentSurface,
        desktopRoots: [AgentSurface: [AgentProcessSample]],
        processesByIdentifier: [Int32: AgentProcessSample]
    ) -> Bool {
        let desktopSurface: AgentSurface
        switch surface {
        case .opencodeCLI: desktopSurface = .opencodeDesktop
        case .codexCLI: desktopSurface = .codexDesktop
        case .claudeCLI: desktopSurface = .claudeDesktop
        case .grokBuildCLI: desktopSurface = .grokBuildDesktop
        default: return false
        }
        return desktopRoots[desktopSurface, default: []].contains { root in
            process.identity == root.identity || isDescendant(
                process,
                of: root.identity.processIdentifier,
                processesByIdentifier: processesByIdentifier
            )
        }
    }

    private func isDescendant(
        _ process: AgentProcessSample,
        of rootProcessIdentifier: Int32,
        processesByIdentifier: [Int32: AgentProcessSample]
    ) -> Bool {
        var parentProcessIdentifier = process.parentProcessIdentifier
        var visited: Set<Int32> = []
        while let parent = parentProcessIdentifier, visited.insert(parent).inserted {
            if parent == rootProcessIdentifier {
                return true
            }
            parentProcessIdentifier = processesByIdentifier[parent]?.parentProcessIdentifier
        }
        return false
    }

    private func elapsedSeconds(from start: MonotonicTime, to end: MonotonicTime) -> UInt64 {
        end.seconds >= start.seconds ? end.seconds - start.seconds : 0
    }

    private func stronger(
        _ current: AgentActivityEvidence?,
        _ candidate: AgentActivityEvidence
    ) -> AgentActivityEvidence {
        if current == .activeProcess || candidate == .activeProcess {
            return .activeProcess
        }
        return .recentActivity
    }

    public func resolve(
        activity: AutomaticWakeState,
        modes: DetectionModes,
        runningBundles: some Sequence<String>,
        at now: MonotonicTime
    ) -> AutomaticWakeState {
        var sources = activity.sources.filter { modes[$0.surface] == .active }
        // Workspace remains authoritative for local apps even if process sampling fails.
        var running = Set(runningBundles.compactMap(Self.desktopSurface))
        for (key, seen) in lastSeen where elapsedSeconds(from: seen, to: now) < quietPeriodSeconds {
            running.insert(key.surface)
        }
        for surface in running.intersection(modes.runningSurfaces) {
            sources.append(AutomaticWakeSource(surface: surface, evidence: .appRunning))
        }
        sources.sort { $0.surface.rawValue < $1.surface.rawValue }
        return AutomaticWakeState(shouldHold: !sources.isEmpty, sources: sources)
    }

    private static func desktopSurface(for bundleIdentifier: String) -> AgentSurface? {
        let normalized = bundleIdentifier.lowercased()
        if let surface = desktopBundleIdentifiers[normalized] {
            return surface
        }
        if normalized == "anomaly.opencode-rune" || normalized.hasPrefix("anomaly.opencode-rune.") {
            return .opencodeDesktop
        }
        return nil
    }

    private static let desktopBundleIdentifiers: [String: AgentSurface] = [
        "ai.opencode.desktop": .opencodeDesktop,
        "ai.opencode.desktop.beta": .opencodeDesktop,
        "ai.opencode.desktop.dev": .opencodeDesktop,
        "com.openai.codex": .codexDesktop,
        "com.anthropic.claudefordesktop": .claudeDesktop,
        "com.todesktop.230313mzl4w4u92": .grokBuildDesktop,
    ]

    private static let claudeLocalAgentNames: Set<String> = [
        "claude",
        "claude-agent",
        "claude-code",
    ]

    private static let opencodeDesktopWorkerNames: Set<String> = [
        "opencode",
        "opencode-cli",
    ]

    private static let codexDesktopWorkerNames: Set<String> = [
        "codex-code-mode-host",
        "codex-exec-server",
    ]

    private static let localCodexDesktopWorkerNames: Set<String> = [
        "codex",
        "codex-code-mode-host",
        "codex-exec-server",
    ]
}
