import Foundation

public protocol WakeProcess: AnyObject {
    var isRunning: Bool { get }
    var processIdentifier: Int32 { get }

    func run() throws
    func setTerminationHandler(_ handler: @escaping @Sendable () -> Void)
    func terminate()
    func forceTerminate()
    func waitUntilExit()
}

extension Process: WakeProcess {
    public func setTerminationHandler(_ handler: @escaping @Sendable () -> Void) {
        terminationHandler = { _ in handler() }
    }

    public func forceTerminate() {
        let processIdentifier = processIdentifier
        guard processIdentifier > 0 else {
            return
        }
        kill(processIdentifier, SIGKILL)
    }
}

public typealias WakeProcessFactory = @MainActor (URL, [String]) -> any WakeProcess

@MainActor
public final class CaffeinateController {
    private let ownerPID: Int32
    private let processFactory: WakeProcessFactory
    private let terminationGracePeriod: Duration
    private var process: (any WakeProcess)?
    private var activeProcessToken: UUID?
    private var requestedTerminationToken: UUID?
    private var preventsDisplaySleep = false
    private var pendingStartPreventsDisplaySleep: Bool?

    public var stateChangeHandler: (() -> Void)?
    public var unexpectedTerminationHandler: (() -> Void)?
    public private(set) var lastRestartError: (any Error)?

    public init(
        ownerPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        terminationGracePeriod: Duration = .seconds(2),
        processFactory: @escaping WakeProcessFactory = { executableURL, arguments in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            return process
        }
    ) {
        self.ownerPID = ownerPID
        self.terminationGracePeriod = terminationGracePeriod
        self.processFactory = processFactory
    }

    public var isHolding: Bool {
        process?.isRunning == true
    }

    public var processIdentifier: Int32? {
        guard let process, process.isRunning else {
            return nil
        }

        return process.processIdentifier
    }

    @discardableResult
    public func start(preventDisplaySleep: Bool = false) throws -> Bool {
        if let process {
            if process.isRunning {
                if requestedTerminationToken == activeProcessToken,
                   activeProcessToken != nil {
                    pendingStartPreventsDisplaySleep = preventDisplaySleep
                    process.forceTerminate()
                } else {
                    if preventsDisplaySleep != preventDisplaySleep {
                        pendingStartPreventsDisplaySleep = preventDisplaySleep
                        _ = stop()
                    }
                }
                return false
            }
            if let activeProcessToken = self.activeProcessToken {
                processDidTerminate(token: activeProcessToken)
                return false
            }
        }

        var arguments = ["-ims", "-w", String(ownerPID)]
        if preventDisplaySleep {
            arguments[0] = "-dims"
        }
        let newProcess = processFactory(
            URL(fileURLWithPath: "/usr/bin/caffeinate"),
            arguments
        )
        let processToken = UUID()
        process = newProcess
        activeProcessToken = processToken
        preventsDisplaySleep = preventDisplaySleep
        newProcess.setTerminationHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.processDidTerminate(token: processToken)
            }
        }

        do {
            try newProcess.run()
        } catch {
            process = nil
            activeProcessToken = nil
            throw error
        }
        lastRestartError = nil
        return true
    }

    @discardableResult
    public func stop() -> Bool {
        guard let process else {
            return false
        }

        guard let activeProcessToken,
              requestedTerminationToken != activeProcessToken else {
            pendingStartPreventsDisplaySleep = nil
            return false
        }

        guard process.isRunning else {
            processDidTerminate(token: activeProcessToken)
            return true
        }

        requestedTerminationToken = activeProcessToken
        process.terminate()
        scheduleForcedTermination(token: activeProcessToken)
        return true
    }

    private func scheduleForcedTermination(token: UUID) {
        Task { @MainActor [weak self, terminationGracePeriod] in
            try? await Task.sleep(for: terminationGracePeriod)
            guard let self,
                  self.activeProcessToken == token,
                  self.process?.isRunning == true else {
                return
            }
            self.process?.forceTerminate()
        }
    }

    private func processDidTerminate(token: UUID) {
        guard let wasRequested = clearProcess(token: token) else {
            return
        }
        let pendingStartPreventsDisplaySleep = pendingStartPreventsDisplaySleep
        self.pendingStartPreventsDisplaySleep = nil
        var restartFailed = false
        if let pendingStartPreventsDisplaySleep {
            do {
                try start(preventDisplaySleep: pendingStartPreventsDisplaySleep)
            } catch {
                lastRestartError = error
                restartFailed = true
            }
        }
        if !wasRequested || restartFailed {
            unexpectedTerminationHandler?()
        }
        stateChangeHandler?()
    }

    private func clearProcess(token: UUID) -> Bool? {
        guard activeProcessToken == token else {
            return nil
        }
        process?.waitUntilExit()
        let wasRequested = requestedTerminationToken == token
        process = nil
        activeProcessToken = nil
        requestedTerminationToken = nil
        return wasRequested
    }
}
