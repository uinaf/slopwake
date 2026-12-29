import Foundation

public final class StagedUpdate: Sendable {
    public let version: String
    private let directory: URL
    private let installed: URL
    private let previousVersion: String
    private var candidate: URL { directory.appendingPathComponent("slopwake.app") }

    public init(update: AppUpdate, archive: Data, installed: URL, previousVersion: String) throws {
        guard try AppUpdate.newer(update.version, than: previousVersion) else {
            throw AppUpdate.Failure.invalidRelease
        }
        self.installed = installed
        self.previousVersion = previousVersion
        version = update.version
        directory = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true
        )
        do {
            let zip = directory.appendingPathComponent("update.zip")
            try archive.write(to: zip, options: .withoutOverwriting)
            let checksum = try run("/usr/bin/shasum", ["-a", "256", zip.path], limit: 8192)
            try update.verify(size: archive.count, sha256: String(decoding: checksum.prefix(64), as: UTF8.self))
            try unpack(zip)
            try validate(candidate, version: version)
            try run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    // Only called on termination. Homebrew or another copy may have updated the app meanwhile.
    public func install() throws {
        try validate(installed, version: previousVersion)
        try validate(candidate, version: version)
        guard renamex_np(candidate.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func validate(_ app: URL, version: String) throws {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.uinaf.slopwake",
              info["CFBundleExecutable"] as? String == "slopwake",
              info["CFBundleShortVersionString"] as? String == version else {
            throw AppUpdate.Failure.installationChanged
        }
        let requirement = """
        =anchor apple generic and identifier "dev.uinaf.slopwake" and certificate leaf[subject.OU] = "54QY62678F" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
        try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures", "-R", requirement, app.path])
    }

    private func unpack(_ zip: URL) throws {
        // Match the release signer's fixed bundle layout. Never extract archive-supplied paths or links.
        for file in ["Info.plist", "PkgInfo", "CodeResources", "_CodeSignature/CodeResources",
                     "MacOS/slopwake", "Resources/AppIcon.icns", "Resources/Assets.car"] {
            let path = "slopwake.app/Contents/" + file
            let target = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = try run("/usr/bin/unzip", ["-p", zip.path, path], limit: 32_000_000)
            guard !bytes.isEmpty else { throw AppUpdate.Failure.invalidBundle }
            try bytes.write(to: target, options: .withoutOverwriting)
            let mode = file == "MacOS/slopwake" ? 0o755 : 0o644
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
        }
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String], limit: Int = 0) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= limit else { throw AppUpdate.Failure.invalidBundle }
            data.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AppUpdate.Failure.invalidBundle }
        return data
    }
}
