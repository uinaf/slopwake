import Foundation

public struct AppUpdate: Sendable {
    public let version: String
    public let url: URL
    private let digest: String
    private let size: Int

    public enum Failure: Error {
        case invalidRelease, invalidDownload, invalidBundle, installationChanged
    }

    private struct Release: Decodable {
        let tag_name: String
        let immutable: Bool
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let digest: String?
            let size: Int
        }
    }

    public static func newer(_ version: String, than installed: String) throws -> Bool {
        func parts(_ value: String) throws -> [UInt32] {
            let numbers = value.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt32($0) }
            guard numbers.count == 3, numbers.map(String.init).joined(separator: ".") == value else {
                throw Failure.invalidRelease
            }
            return numbers
        }
        return try parts(installed).lexicographicallyPrecedes(parts(version))
    }

    public static func available(in data: Data, installed: String) throws -> Self? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard release.immutable, !release.draft, !release.prerelease, release.tag_name.first == "v" else {
            throw Failure.invalidRelease
        }
        let version = String(release.tag_name.dropFirst())
        guard try newer(version, than: installed) else { return nil }
        let name = "slopwake-\(version)-macos-universal.zip"
        let path = "https://github.com/uinaf/slopwake/releases/download/v\(version)/\(name)"
        guard let url = URL(string: path),
              let asset = release.assets.first(where: { $0.name == name }),
              asset.browser_download_url == path, (1...32_000_000).contains(asset.size),
              let digest = asset.digest, digest.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil else {
            throw Failure.invalidRelease
        }
        return Self(version: version, url: url, digest: digest, size: asset.size)
    }

    func verify(size: Int, sha256: String) throws {
        guard self.size == size, "sha256:" + sha256 == digest else { throw Failure.invalidDownload }
    }
}
