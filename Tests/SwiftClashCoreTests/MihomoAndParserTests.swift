import XCTest
@testable import SwiftClashCore

final class MihomoAndParserTests: XCTestCase {
    func testSubscriptionInfoParser() {
        let header = "upload=1024; download=2048; total=10240; expire=1800000000"
        let info = SubscriptionInfo.parse(header: header)
        XCTAssertEqual(info?.upload, 1024)
        XCTAssertEqual(info?.download, 2048)
        XCTAssertEqual(info?.total, 10240)
        XCTAssertEqual(info?.used, 3072)
        XCTAssertEqual(info?.remaining, 7168)
        XCTAssertEqual(info?.expire, 1800000000)

        let noExpire = SubscriptionInfo.parse(header: "total=5000; download=1000")
        XCTAssertEqual(noExpire?.total, 5000)
        XCTAssertEqual(noExpire?.download, 1000)
        XCTAssertNil(noExpire?.expireDate)

        XCTAssertNil(SubscriptionInfo.parse(header: ""))
        XCTAssertNil(SubscriptionInfo.parse(header: "invalid=abc"))
    }

    func testEncodeProxyPathComponent() {
        let encoded = MihomoClient.encodeProxyPathComponent("🇭🇰 香港 01/IEPL?a=1#b")
        XCTAssertFalse(encoded.contains("/"))
        XCTAssertFalse(encoded.contains("?"))
        XCTAssertFalse(encoded.contains("#"))
        XCTAssertFalse(encoded.contains(" "))
        XCTAssertEqual(encoded.removingPercentEncoding, "🇭🇰 香港 01/IEPL?a=1#b")
    }

    func testDecodeMihomoProxiesAndRules() throws {
        let proxiesJSON = """
        {
          "proxies": {
            "PROXY": {
              "name": "PROXY",
              "type": "Selector",
              "now": "HK-01",
              "all": ["HK-01", "DIRECT"],
              "udp": true
            },
            "HK-01": {
              "name": "HK-01",
              "type": "Shadowsocks",
              "history": [{"time": "2026-01-01T00:00:00Z", "delay": 42}],
              "alive": true
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(MihomoProxiesResponse.self, from: Data(proxiesJSON.utf8))
        XCTAssertEqual(decoded.proxies["PROXY"]?.isGroup, true)
        XCTAssertEqual(decoded.proxies["PROXY"]?.isSelectable, true)
        XCTAssertEqual(decoded.proxies["HK-01"]?.latestDelay, 42)
        XCTAssertEqual(decoded.proxies["HK-01"]?.isGroup, false)

        let rulesJSON = """
        {"rules":[{"type":"DomainSuffix","payload":"google.com","proxy":"PROXY","size":0}]}
        """
        let rules = try JSONDecoder().decode(MihomoRulesResponse.self, from: Data(rulesJSON.utf8))
        XCTAssertEqual(rules.rules.first?.payload, "google.com")
    }

    func testDecodeTrafficAndConnections() throws {
        let trafficJSON = #"{"up":1234,"down":5678}"#
        let traffic = try JSONDecoder().decode(MihomoTraffic.self, from: Data(trafficJSON.utf8))
        XCTAssertEqual(traffic.up, 1234)
        XCTAssertEqual(traffic.down, 5678)

        let connJSON = """
        {
          "downloadTotal": 100,
          "uploadTotal": 200,
          "connections": [{
            "id": "conn-1",
            "metadata": {"host": "api.openai.com", "process": "curl", "network": "tcp"},
            "upload": 50,
            "download": 80,
            "start": "2026-01-01T00:00:00Z",
            "chains": ["HK-01", "PROXY"],
            "rule": "DomainSuffix",
            "rulePayload": "openai.com"
          }]
        }
        """
        let snap = try JSONDecoder().decode(MihomoConnectionsSnapshot.self, from: Data(connJSON.utf8))
        XCTAssertEqual(snap.connections?.first?.displayHost, "api.openai.com")
        XCTAssertEqual(snap.connections?.first?.displayProcess, "curl")
        XCTAssertEqual(snap.connections?.first?.chainSummary, "PROXY → HK-01")
    }

    func testAppStorageRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftClashTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = AppStorage(baseDirectory: tempDir)
        let profile = Profile(name: "Test Profile", url: "https://example.com/sub.yaml")
        let rule = CustomRule(type: .domainSuffix, payload: "github.com", target: "PROXY")
        let state = AppPersistedState(
            profiles: [profile],
            activeProfileId: profile.id,
            customRules: [rule],
            rawOverrideYAML: "ipv6: false",
            settings: AppSettings(mixedPort: 7895, mode: .global),
            systemProxyWasActiveByUs: true
        )

        try storage.saveState(state)
        try storage.saveProfileYAML("proxies: []\n", for: profile)

        let loaded = storage.loadState()
        XCTAssertEqual(loaded.profiles.count, 1)
        XCTAssertEqual(loaded.activeProfileId, profile.id)
        XCTAssertEqual(loaded.customRules.first?.formattedRule, "DOMAIN-SUFFIX,github.com,PROXY")
        XCTAssertEqual(loaded.settings.mixedPort, 7895)
        XCTAssertEqual(loaded.settings.mode, .global)
        XCTAssertTrue(loaded.systemProxyWasActiveByUs)
        XCTAssertEqual(storage.loadProfileYAML(for: profile), "proxies: []\n")
    }
}
