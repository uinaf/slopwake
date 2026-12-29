import XCTest
@testable import SlopwakeCore

final class AppUpdateTests: XCTestCase {
    private let release = """
    {"tag_name":"v1.10.0","draft":false,"prerelease":false,"immutable":true,
     "assets":[{"name":"slopwake-1.10.0-macos-universal.zip","size":3,
     "browser_download_url":"https://github.com/uinaf/slopwake/releases/download/v1.10.0/slopwake-1.10.0-macos-universal.zip",
     "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]}
    """

    func testOnlyNewerStableReleases() throws {
        let data = Data(release.utf8)
        XCTAssertNil(try AppUpdate.available(in: data, installed: "1.10.0"))
        XCTAssertNil(try AppUpdate.available(in: data, installed: "2.0.0"))
        let update = try XCTUnwrap(AppUpdate.available(in: data, installed: "1.9.9"))
        XCTAssertEqual(update.version, "1.10.0")
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try update.verify(size: 3, sha256: hash)
        XCTAssertThrowsError(try update.verify(size: 3, sha256: String(repeating: "0", count: 64)))
        XCTAssertThrowsError(try update.verify(size: 2, sha256: hash))
    }

    func testRejectsUntrustedAssetsAndMalformedReleases() {
        for (before, after) in [
            ("github.com", "example.org"), ("sha256:", "sha1:"), ("1.10.0", "1.10.0-beta"),
            ("v1.10.0", "v01.10.0"), ("true", "false"), ("false", "true"), ("\"size\":3", "\"size\":-1")
        ] {
            let data = Data(release.replacingOccurrences(of: before, with: after).utf8)
            XCTAssertThrowsError(try AppUpdate.available(in: data, installed: "1.6.0"), before)
        }
    }
}
