@testable import FarhandCore
import XCTest

/// Which server an invite may name (security review F-33).
final class APIBasePolicyTests: XCTestCase {
    func testTheOfficialServerIsTheDefaultHoweverSpelled() {
        for debug in [true, false] {
            XCTAssertEqual(APIBasePolicy.allowed("", debugBuild: debug), "")
            XCTAssertEqual(APIBasePolicy.allowed("https://farhand.pmnotes.ai/api/v1", debugBuild: debug), "")
            XCTAssertEqual(APIBasePolicy.allowed("HTTPS://Farhand.PMNotes.ai:443/api/v1", debugBuild: debug), "")
        }
        XCTAssertEqual(APIClient.base(from: APIBasePolicy.allowed("https://farhand.pmnotes.ai/api/v1")), APIClient.defaultBase)
    }

    func testDebugBuildsTakeAServerOnThisMachine() {
        for base in ["http://localhost:8787/api/v1", "http://127.0.0.1:8787/api/v1", "http://[::1]:8787/api/v1",
                     "https://localhost:8443/api/v1", "http://localhost/api/v1", "http://127.0.0.1:50123/api/v1"] {
            XCTAssertEqual(APIBasePolicy.allowed(base, debugBuild: true), base, "kept as written: \(base)")
            XCTAssertEqual(APIBasePolicy.allowed(base, debugBuild: false), "", "release builds ignore \(base)")
            XCTAssertEqual(APIClient.base(from: APIBasePolicy.allowed(base, debugBuild: true)).absoluteString, base)
        }
        XCTAssertEqual(APIBasePolicy.allowed("HTTP://LOCALHOST:8787/api/v1", debugBuild: true), "http://localhost:8787/api/v1")
    }

    func testEverythingElseFallsBackToTheOfficialServer() {
        for base in [
            "http://farhand.pmnotes.ai/api/v1",                 // not https
            "https://farhand.pmnotes.ai:8443/api/v1",           // another port
            "https://farhand.pmnotes.ai/api/v2",                // another path
            "https://farhand.pmnotes.ai/api/v1/",
            "https://farhand.pmnotes.ai/api/v1/../admin",
            "https://farhand.pmnotes.ai/api/%761",
            "https://farhand.pmnotes.ai/api/v1?x=1",
            "https://farhand.pmnotes.ai/api/v1#frag",
            "https://farhand.pmnotes.ai",
            "https://user@farhand.pmnotes.ai/api/v1",           // userinfo
            "https://user:pw@farhand.pmnotes.ai/api/v1",
            "https://farhand.pmnotes.ai@evil.example/api/v1",
            "https://farhand.pmnotes.ai.evil.example/api/v1",
            "https://evil.example/api/v1",
            "https://farhand.pmnotes.ai\\@evil.example/api/v1",
            "https://farhand.pmnotes.ai /api/v1",
            "https://farhand.pmnotes.ai\n/api/v1",
            "wss://farhand.pmnotes.ai/api/v1",
            "ftp://localhost/api/v1",
            "http://192.168.1.5:8787/api/v1",                   // another machine, even in Debug
            "http://localhost.evil.example:8787/api/v1",
            "http://127.0.0.1.evil.example/api/v1",
            "http://user@localhost:8787/api/v1",
            "http://localhost:8787/api/v1?x=1",
            "http://localhost:8787/",
            "http://localhost:0/api/v1",
            "http://localhost:99999/api/v1",
            "http://0.0.0.0:8787/api/v1",
            "http://[::ffff:127.0.0.1]:8787/api/v1",
            "localhost:8787/api/v1",
            "//localhost:8787/api/v1",
            "/api/v1",
            "https://" + String(repeating: "a", count: 300) + "/api/v1",
        ] {
            XCTAssertEqual(APIBasePolicy.allowed(base, debugBuild: true), "", "debug: \(base.debugDescription)")
            XCTAssertEqual(APIBasePolicy.allowed(base, debugBuild: false), "", "release: \(base.debugDescription)")
        }
    }
}
