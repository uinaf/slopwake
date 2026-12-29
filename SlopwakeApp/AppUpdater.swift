import Foundation
import Observation
import OSLog
import SlopwakeCore

protocol PendingUpdate: Sendable {
    var version: String { get }
    func install() throws
}

extension StagedUpdate: PendingUpdate {}

@MainActor
@Observable
final class AppUpdater {
    private let defaults: UserDefaults
    private let fetch: @Sendable () async throws -> (any PendingUpdate)?
    private var staged: (any PendingUpdate)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?
    private(set) var automatic: Bool
    private(set) var checking = false
    private(set) var status: String?
    private(set) var previousInstallFailed: Bool
    var ready: Bool { staged != nil }

    init(defaults: UserDefaults = .standard,
         fetch: @escaping @Sendable () async throws -> (any PendingUpdate)? = AppUpdater.download) {
        self.defaults = defaults
        self.fetch = fetch
        automatic = defaults.bool(forKey: "automaticUpdates")
        previousInstallFailed = defaults.bool(forKey: "updateInstallFailed")
        if automatic { schedule() }
    }

    func setAutomatic(_ enabled: Bool) {
        automatic = enabled
        defaults.set(enabled, forKey: "automaticUpdates")
        if enabled {
            schedule()
        } else {
            timer?.cancel()
            cancel()
        }
    }

    private func schedule() {
        timer?.cancel()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                do { try await Task.sleep(for: .seconds(86400)) } catch { return }
            }
        }
    }

    func cancel() {
        request?.cancel()
        checking = false
        staged = nil
        status = nil
    }

    func check() {
        guard !checking, !ready else { return }
        checking = true
        status = "checking for updates…"
        request = Task { [weak self, fetch] in
            let result: Result<(any PendingUpdate)?, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await fetch())
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled else { return }
            checking = false
            switch result {
            case .success(let update):
                staged = update
                if update == nil {
                    previousInstallFailed = false
                    defaults.removeObject(forKey: "updateInstallFailed")
                }
                status = update.map { "v\($0.version) will install on quit" } ?? "up to date"
            case .failure(let error):
                Self.log(error)
                status = "update failed · try again"
            }
        }
    }

    func installOnQuit() {
        guard let staged else { return }
        defer { self.staged = nil }
        do {
            try staged.install()
            defaults.removeObject(forKey: "updateInstallFailed")
        } catch {
            defaults.set(true, forKey: "updateInstallFailed")
            Self.log(error)
        }
    }

    private static func log(_ error: Error) {
        Logger(subsystem: "dev.uinaf.slopwake", category: "updates").error("Update failed: \(error)")
    }

    @concurrent
    nonisolated static func download() async throws -> (any PendingUpdate)? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            throw AppUpdate.Failure.invalidBundle
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let latest = URL(string: "https://api.github.com/repos/uinaf/slopwake/releases/latest")!
        let (metadata, response) = try await session.data(from: latest)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppUpdate.Failure.invalidRelease }
        guard let update = try AppUpdate.available(in: metadata, installed: version) else { return nil }
        try Task.checkCancellation()
        let (file, download) = try await session.download(from: update.url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (download as? HTTPURLResponse)?.statusCode == 200,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_000_000
        else { throw AppUpdate.Failure.invalidDownload }
        try Task.checkCancellation()
        return try StagedUpdate(update: update, archive: Data(contentsOf: file),
                                installed: Bundle.main.bundleURL, previousVersion: version)
    }
}
