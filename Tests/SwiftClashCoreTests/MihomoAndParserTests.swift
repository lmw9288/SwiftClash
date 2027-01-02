import Darwin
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

    func testPortAvailabilityAndFallbackResolution() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindResult, 0)
        XCTAssertEqual(Darwin.listen(fd, 16), 0)

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        let occupiedPort = Int(UInt16(bigEndian: boundAddr.sin_port))

        XCTAssertFalse(MihomoProcessManager.isLocalPortAvailable(occupiedPort))
        XCTAssertFalse(MihomoProcessManager.canBindLoopback(occupiedPort))
        let resolved = MihomoProcessManager.resolveAvailableProxyPort(preferred: occupiedPort)
        XCTAssertNotEqual(resolved, occupiedPort)
        XCTAssertTrue(MihomoProcessManager.isLocalPortAvailable(resolved))
        XCTAssertTrue(MihomoProcessManager.canBindLoopback(resolved))
    }

    func testParseScutilProxyOutput() {
        let active = """
        <dictionary> {
          HTTPEnable : 1
          HTTPPort : 7897
          HTTPProxy : 127.0.0.1
          HTTPSEnable : 1
          HTTPSPort : 7897
          HTTPSProxy : 127.0.0.1
        }
        """
        let parsed = SystemProxyManager.parseScutilProxyOutput(active)
        XCTAssertTrue(parsed.httpEnabled)
        XCTAssertEqual(parsed.httpPort, 7897)
        XCTAssertTrue(parsed.httpsEnabled)
        XCTAssertEqual(parsed.httpsPort, 7897)

        let empty = "<dictionary> {\n}\n"
        let disabled = SystemProxyManager.parseScutilProxyOutput(empty)
        XCTAssertFalse(disabled.httpEnabled)
        XCTAssertNil(disabled.httpPort)
        XCTAssertFalse(disabled.httpsEnabled)
        XCTAssertNil(disabled.httpsPort)
    }

    func testParseHardwareServicesFiltersVirtualVPNs() {
        let output = """
        An asterisk (*) denotes that a network service is disabled.
        (1) USB 10/100/1000 LAN
        (Hardware Port: USB 10/100/1000 LAN, Device: en7)

        (*) Disabled Adapter
        (Hardware Port: USB Ethernet, Device: en8)

        (2) Wi-Fi
        (Hardware Port: Wi-Fi, Device: en0)

        (3) Clash Mi (system)
        (Hardware Port: com.nebula.clashmi, Device: )

        (4) UniFi Endpoint VPN
        (Hardware Port: com.ui.uid.standard-desktop, Device: )
        """
        let services = SystemProxyManager.parseHardwareServices(from: output)
        XCTAssertEqual(services, ["USB 10/100/1000 LAN", "Wi-Fi"])
    }

    func testAppSettingsBackwardsCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "mixedPort": 7897,
          "allowLan": false,
          "ipv6": false,
          "mode": "rule",
          "logLevel": "info",
          "systemProxyEnabled": false,
          "tunEnabled": false,
          "tunStack": "gvisor",
          "dnsMode": "fake-ip",
          "bypassDomains": ["localhost"],
          "showSpeedInMenuBar": true,
          "autoRefreshOnWake": true,
          "customMihomoPath": "",
          "delayTestURL": "https://www.gstatic.com/generate_204",
          "delayTestTimeoutMs": 5000
        }
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.mixedPort, 7897)
        XCTAssertTrue(decoded.proxyGuardEnabled)
        XCTAssertFalse(decoded.privilegedCoreEnabled)
        XCTAssertTrue(decoded.closeConnectionsOnProxySwitch)
        XCTAssertFalse(AppSettings().showSpeedInMenuBar)
        XCTAssertTrue(AppSettings().closeConnectionsOnProxySwitch)
        XCTAssertEqual(decoded.bypassDomains, ["localhost"])
    }

    func testProxyRegionClassifierAndChainResolver() {
        XCTAssertEqual(ProxyRegionClassifier.classify("美国洛杉矶-1|联通优化"), .unitedStates)
        XCTAssertEqual(ProxyRegionClassifier.classify("2x专线-新加坡-3"), .singapore)
        XCTAssertEqual(ProxyRegionClassifier.classify("日本cdn1|电信高速"), .japan)
        XCTAssertEqual(ProxyRegionClassifier.classify("🇭🇰 HK-Edge-01"), .hongKong)
        XCTAssertEqual(ProxyRegionClassifier.classify("TW Taipei"), .taiwan)
        XCTAssertEqual(ProxyRegionClassifier.classify("US-West-02"), .unitedStates)
        XCTAssertEqual(ProxyRegionClassifier.classify("August Node"), .other)
        XCTAssertEqual(ProxyRegionClassifier.classify("剩余流量：158.12 GB"), .other)
        XCTAssertEqual(ProxyRegionClassifier.classify("DIRECT"), .other)

        XCTAssertEqual(ProxyRegionClassifier.displayNameWithFlag("美国洛杉矶-1|联通优化"), "🇺🇸 美国洛杉矶-1|联通优化")
        XCTAssertEqual(ProxyRegionClassifier.displayNameWithFlag("🇺🇸 US-West-01"), "🇺🇸 US-West-01")
        XCTAssertEqual(ProxyRegionClassifier.displayNameWithFlag("DIRECT"), "DIRECT")
        XCTAssertEqual(ProxyRegionClassifier.displayNameWithFlag("♻️ 自动选择"), "♻️ 自动选择")

        let nodes: [String: MihomoProxyNode] = [
            "Gemini": MihomoProxyNode(name: "Gemini", type: "Selector", now: "Antigravity", all: ["Antigravity"]),
            "Antigravity": MihomoProxyNode(name: "Antigravity", type: "Selector", now: "2x专线-新加坡-3", all: ["2x专线-新加坡-3"]),
            "2x专线-新加坡-3": MihomoProxyNode(name: "2x专线-新加坡-3", type: "Vless", history: [MihomoDelayHistory(time: nil, delay: 88)], alive: true),
            "LoopA": MihomoProxyNode(name: "LoopA", type: "Selector", now: "LoopB", all: ["LoopB"]),
            "LoopB": MihomoProxyNode(name: "LoopB", type: "Selector", now: "LoopA", all: ["LoopA"])
        ]

        XCTAssertEqual(
            ProxyChainResolver.resolveSelectionChain(for: "Gemini", in: nodes),
            ["Antigravity", "2x专线-新加坡-3"]
        )
        XCTAssertEqual(
            ProxyChainResolver.resolveLeafNode(for: "Gemini", in: nodes)?.name,
            "2x专线-新加坡-3"
        )
        XCTAssertEqual(
            ProxyChainResolver.resolveLeafNode(for: "Gemini", in: nodes)?.latestDelay,
            88
        )
        XCTAssertEqual(
            ProxyChainResolver.resolveSelectionChain(for: "LoopA", in: nodes),
            ["LoopB"]
        )
    }

    func testRuleTesterEvaluationAndNormalization() {
        XCTAssertEqual(RuleTester.normalizeHost("https://api.github.com:443/repos/a/b?x=1"), "api.github.com")
        XCTAssertEqual(RuleTester.normalizeHost("example.com/path"), "example.com")
        XCTAssertEqual(RuleTester.normalizeHost("10.0.0.5:8080"), "10.0.0.5")

        let rules = [
            MihomoRuleItem(type: "PROCESS-NAME", payload: "language_server", proxy: "US-Group"),
            MihomoRuleItem(type: "DOMAIN", payload: "exact.example.com", proxy: "DIRECT"),
            MihomoRuleItem(type: "DOMAIN-SUFFIX", payload: "mempool.com", proxy: "DIRECT"),
            MihomoRuleItem(type: "IP-CIDR", payload: "10.0.0.0/8", proxy: "DIRECT"),
            MihomoRuleItem(type: "RuleSet", payload: "cn_domain", proxy: "DIRECT"),
            MihomoRuleItem(type: "MATCH", payload: "", proxy: "US-Group")
        ]
        let nodes: [String: MihomoProxyNode] = [
            "US-Group": MihomoProxyNode(name: "US-Group", type: "Selector", now: "LA-1", all: ["LA-1"]),
            "LA-1": MihomoProxyNode(name: "LA-1", type: "Vless", alive: true)
        ]

        let procMatch = RuleTester.evaluate(query: "daily-cloudcode-pa.googleapis.com", processName: "language_server", rules: rules, nodes: nodes)
        XCTAssertEqual(procMatch?.rule.type, "PROCESS-NAME")
        XCTAssertEqual(procMatch?.exitChain, ["US-Group", "LA-1"])
        XCTAssertFalse(procMatch?.hasUncertainRuleSet ?? true)

        let suffixMatch = RuleTester.evaluate(query: "https://devops.mempool.com/jobs", rules: rules, nodes: nodes)
        XCTAssertEqual(suffixMatch?.rule.payload, "mempool.com")
        XCTAssertEqual(suffixMatch?.exitChain, ["DIRECT"])

        let cidrMatch = RuleTester.evaluate(query: "10.12.3.4", rules: rules, nodes: nodes)
        XCTAssertEqual(cidrMatch?.rule.type, "IP-CIDR")
        XCTAssertEqual(cidrMatch?.exitChain, ["DIRECT"])

        let fallbackMatch = RuleTester.evaluate(query: "example.org", rules: rules, nodes: nodes)
        XCTAssertEqual(fallbackMatch?.rule.type, "MATCH")
        XCTAssertTrue(fallbackMatch?.hasUncertainRuleSet ?? false)
        XCTAssertEqual(fallbackMatch?.exitChain, ["US-Group", "LA-1"])
    }

    func testPersistedStateBackwardsCompatibleDecoding() throws {
        let legacy = """
        {
          "profiles": [],
          "customRules": [],
          "rawOverrideYAML": "",
          "settings": {},
          "systemProxyWasActiveByUs": false
        }
        """
        let state = try JSONDecoder().decode(AppPersistedState.self, from: Data(legacy.utf8))
        XCTAssertTrue(state.customProxyGroups.isEmpty)
        XCTAssertTrue(state.settings.favoriteProxies.isEmpty)
        XCTAssertTrue(state.settings.recentProxies.isEmpty)
        XCTAssertEqual(state.settings.profileAutoUpdateHours, 0)
        XCTAssertFalse(state.settings.silentLaunch)
        XCTAssertFalse(state.settings.showInDock)
        XCTAssertTrue(state.settings.hideInfoNodes)
        XCTAssertFalse(state.settings.sortProxiesByDelay)
        XCTAssertFalse(state.settings.hideTimedOutProxies)
        XCTAssertEqual(state.settings.proxyViewStyle, .compact)
        XCTAssertFalse(state.settings.hideReadOnlyGroups)
        XCTAssertFalse(state.settings.autoFailoverEnabled)
        XCTAssertTrue(state.settings.globalHotkeysEnabled)
    }

    func testRuleTemplatesAndBatchRuleParser() {
        let aiRules = RuleTemplateCatalog.rules(for: .aiServices, proxyTarget: "PROXY")
        XCTAssertGreaterThanOrEqual(aiRules.count, 5)
        XCTAssertTrue(aiRules.contains { $0.payload == "antigravity.google" && $0.target == "PROXY" })

        let lanRules = RuleTemplateCatalog.rules(for: .lanDirect, proxyTarget: "PROXY")
        XCTAssertTrue(lanRules.allSatisfy { $0.type == .ipCIDR && $0.target == "DIRECT" && $0.noResolve })

        let batch = """
        # comment line
        example.com

        DOMAIN-SUFFIX,github.com,PROXY
        IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
        AND,((PROCESS-NAME,foo),(NETWORK,udp)),REJECT
        """
        let parsed = BatchRuleParser.parse(text: batch, defaultType: .domainSuffix, defaultTarget: "DIRECT")
        XCTAssertEqual(parsed.count, 4)
        XCTAssertEqual(parsed[0].formattedRule, "DOMAIN-SUFFIX,example.com,DIRECT")
        XCTAssertEqual(parsed[1].formattedRule, "DOMAIN-SUFFIX,github.com,PROXY")
        XCTAssertEqual(parsed[2].formattedRule, "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve")
        XCTAssertEqual(parsed[3].type, .raw)
    }

    func testConnectionAggregatorGroupByProcess() {
        let conns = [
            MihomoConnection(
                id: "1",
                metadata: MihomoConnectionMetadata(host: "a.com", process: "curl"),
                upload: 10, download: 20, start: "", chains: ["US-1", "PROXY"], rule: "Match", rulePayload: ""
            ),
            MihomoConnection(
                id: "2",
                metadata: MihomoConnectionMetadata(host: "b.com", process: "Chrome"),
                upload: 100, download: 200, start: "", chains: ["DIRECT"], rule: "RuleSet", rulePayload: "cn"
            ),
            MihomoConnection(
                id: "3",
                metadata: MihomoConnectionMetadata(host: "c.com", process: "Chrome"),
                upload: 50, download: 50, start: "", chains: ["US-1", "PROXY"], rule: "Match", rulePayload: ""
            )
        ]
        let groups = ConnectionAggregator.groupByProcess(conns)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].process, "Chrome")
        XCTAssertEqual(groups[0].connectionCount, 2)
        XCTAssertEqual(groups[0].totalUpload, 150)
        XCTAssertEqual(groups[0].totalDownload, 250)
        XCTAssertEqual(groups[1].process, "curl")
        XCTAssertEqual(groups[1].totalTraffic, 30)
    }

    func testProxyNodeClassifierDetectsInfoNodes() {
        XCTAssertTrue(ProxyNodeClassifier.isInfoNode("剩余流量：158.12 GB"))
        XCTAssertTrue(ProxyNodeClassifier.isInfoNode("距离下次重置剩余：4 天"))
        XCTAssertTrue(ProxyNodeClassifier.isInfoNode("套餐到期：2027-02-01"))
        XCTAssertTrue(ProxyNodeClassifier.isInfoNode("如果很少节点可用，去官网更新软件"))
        XCTAssertTrue(ProxyNodeClassifier.isInfoNode("建议每天更新一次订阅"))
        XCTAssertFalse(ProxyNodeClassifier.isInfoNode("美国洛杉矶-1|联通优化"))
        XCTAssertFalse(ProxyNodeClassifier.isInfoNode("2x专线-新加坡-3"))
        XCTAssertFalse(ProxyNodeClassifier.isInfoNode("香港原生IP-1|勿跑大流量"))
    }

    func testMihomoRuntimeConfigAndHelperCredentialsDecoding() throws {
        let cfgJSON = """
        {
          "mixed-port": 7890,
          "mode": "rule",
          "find-process-mode": "always",
          "log-level": "info"
        }
        """
        let cfg = try JSONDecoder().decode(MihomoRuntimeConfig.self, from: Data(cfgJSON.utf8))
        XCTAssertEqual(cfg.mixedPort, 7890)
        XCTAssertEqual(cfg.mode, "rule")
        XCTAssertEqual(cfg.findProcessMode, "always")
        XCTAssertEqual(cfg.logLevel, "info")

        let creds = PrivilegedHelperCredentials(port: 19097, secret: "deadbeef1234")
        let encoded = try JSONEncoder().encode(creds)
        let decoded = try JSONDecoder().decode(PrivilegedHelperCredentials.self, from: encoded)
        XCTAssertEqual(decoded, creds)
    }

    func testParsePrimaryInterfaceAndServiceMap() {
        let scutilIPv4 = """
        <dictionary> {
          PrimaryInterface : en0
          PrimaryService : 1A5F5CCB-CB6C-45D7-A812-DFE603342020
          Router : 10.0.10.1
        }
        """
        XCTAssertEqual(SystemProxyManager.parsePrimaryInterface(from: scutilIPv4), "en0")

        let order = """
        An asterisk (*) denotes that a network service is disabled.
        (1) USB 10/100/1000 LAN
        (Hardware Port: USB 10/100/1000 LAN, Device: en7)

        (2) Wi-Fi
        (Hardware Port: Wi-Fi, Device: en0)

        (3) Clash Mi (system)
        (Hardware Port: com.nebula.clashmi, Device: )
        """
        let map = SystemProxyManager.parseServiceMap(from: order)
        XCTAssertEqual(map.count, 2)
        XCTAssertEqual(map[1].name, "Wi-Fi")
        XCTAssertEqual(map[1].device, "en0")
    }

    func testAsyncProcessRunnerNormalAndTimeout() async {
        let ok = await AsyncProcessRunner.run(executable: "/bin/echo", arguments: ["swiftclash-ok"], timeoutSeconds: 2.0)
        XCTAssertEqual(ok.exitCode, 0)
        XCTAssertFalse(ok.timedOut)
        XCTAssertTrue(ok.stdout.contains("swiftclash-ok"))

        let timed = await AsyncProcessRunner.run(executable: "/bin/sleep", arguments: ["5"], timeoutSeconds: 0.25)
        XCTAssertTrue(timed.timedOut)
    }

    func testUsageTrackerIngestDeltaDeduplicationAndSummary() {
        var tracker = UsageTracker()
        let cal = Calendar.current
        let day1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12))!
        let day0 = cal.date(byAdding: .day, value: -1, to: day1)!

        let s1 = MihomoConnectionsSnapshot(
            downloadTotal: 200,
            uploadTotal: 100,
            connections: [
                MihomoConnection(
                    id: "c1",
                    metadata: MihomoConnectionMetadata(host: "antigravity.google", process: "Antigravity"),
                    upload: 40, download: 60, start: "", chains: ["US-1", "三毛机场"], rule: "Match", rulePayload: ""
                ),
                MihomoConnection(
                    id: "c2",
                    metadata: MihomoConnectionMetadata(host: "feishu.cn", process: "Lark"),
                    upload: 10, download: 20, start: "", chains: ["DIRECT"], rule: "RuleSet", rulePayload: "cn"
                )
            ]
        )
        XCTAssertTrue(tracker.ingest(snapshot: s1, now: day0))

        // Second snapshot: c1 grows by +60/+40, c2 closed, global grew by +100/+100 -> residual +40/+60 captured.
        let s2 = MihomoConnectionsSnapshot(
            downloadTotal: 300,
            uploadTotal: 200,
            connections: [
                MihomoConnection(
                    id: "c1",
                    metadata: MihomoConnectionMetadata(host: "antigravity.google", process: "Antigravity"),
                    upload: 100, download: 100, start: "", chains: ["US-1", "三毛机场"], rule: "Match", rulePayload: ""
                )
            ]
        )
        XCTAssertTrue(tracker.ingest(snapshot: s2, now: day1))

        // Duplicate snapshot adds zero.
        XCTAssertFalse(tracker.ingest(snapshot: s2, now: day1))

        // Simulated Mihomo restart (counters drop): must NOT produce negative values.
        let sRestart = MihomoConnectionsSnapshot(
            downloadTotal: 50,
            uploadTotal: 20,
            connections: [
                MihomoConnection(
                    id: "c1",
                    metadata: MihomoConnectionMetadata(host: "antigravity.google", process: "Antigravity"),
                    upload: 5, download: 5, start: "", chains: ["US-1", "三毛机场"], rule: "Match", rulePayload: ""
                )
            ]
        )
        XCTAssertFalse(tracker.ingest(snapshot: sRestart, now: day1))

        let summary7 = tracker.store.summary(for: .last7Days, referenceDate: day1)
        XCTAssertEqual(summary7.dailySeries.count, 7)
        XCTAssertEqual(summary7.upload, 150) // s1(50) + s2(60+40)
        XCTAssertEqual(summary7.download, 180) // s1(80) + s2(40+60)
        XCTAssertEqual(summary7.proxyBytes, 200) // c1 total 100+100
        XCTAssertEqual(summary7.directBytes, 30) // c2 total 10+20
        XCTAssertEqual(summary7.topProcesses.first?.name, "Antigravity")
        XCTAssertEqual(summary7.topProcesses.first?.proxyBytes, 200)
        XCTAssertEqual(summary7.topProcesses.first?.directBytes, 0)
        XCTAssertEqual(summary7.topNodes.first?.name, "US-1")
        XCTAssertEqual(summary7.topHosts.first?.name, "antigravity.google")
        XCTAssertEqual(summary7.topHosts.first?.proxyBytes, 200)

        let legacyTotals = try? JSONDecoder().decode(TrafficTotals.self, from: Data(#"{"upload":10,"download":20}"#.utf8))
        XCTAssertEqual(legacyTotals?.upload, 10)
        XCTAssertEqual(legacyTotals?.download, 20)
        XCTAssertEqual(legacyTotals?.proxyBytes, 0)
        XCTAssertEqual(legacyTotals?.directBytes, 0)

        let day0Key = UsageStore.dateKey(for: day0)
        let singleDay0 = tracker.store.summary(forDateKey: day0Key)
        XCTAssertEqual(singleDay0.upload, 50)
        XCTAssertEqual(singleDay0.download, 80)
        XCTAssertEqual(singleDay0.proxyBytes, 100)
        XCTAssertEqual(singleDay0.directBytes, 30)
        XCTAssertEqual(singleDay0.topProcesses.first?.name, "Antigravity")

        let emptyDay = tracker.store.summary(forDateKey: "2020-01-01")
        XCTAssertEqual(emptyDay.total, 0)
        XCTAssertTrue(emptyDay.topProcesses.isEmpty)
    }

    func testAppStorageUsageStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftClashUsageTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = AppStorage(baseDirectory: tempDir)
        var store = UsageStore()
        store.days["2026-12-29"] = DailyUsageRecord(
            dateKey: "2026-12-29",
            upload: 512,
            download: 1024,
            proxyBytes: 1200,
            directBytes: 336,
            byProcess: ["Chrome": TrafficTotals(upload: 512, download: 1024)]
        )
        try storage.saveUsageStore(store)
        let loaded = storage.loadUsageStore()
        XCTAssertEqual(loaded, store)
    }

    func testMihomoClientWebSocketSessionTimeouts() async {
        let client = MihomoClient(port: 19090, secret: "test")
        let resourceTimeout = await client.webSocketResourceTimeout
        let requestTimeout = await client.webSocketRequestTimeout
        XCTAssertEqual(resourceTimeout, 0)
        XCTAssertGreaterThanOrEqual(requestTimeout, 3600)
    }

    func testSubscriptionSummaryInspect() {
        let yaml = """
        mixed-port: 7890
        proxies:
          - name: SG-1
            type: ss
          - name: US-1
            type: ss
            # nested field shouldn't count
            plugin-opts:
              - nested
        proxy-groups:
          - name: Proxy
            type: select
            proxies:
              - SG-1
              - US-1
        rules:
          - DOMAIN-SUFFIX,google.com,Proxy
          - MATCH,DIRECT
        """
        let summary = SubscriptionSummary.inspect(yaml)
        XCTAssertEqual(summary.nodeCount, 2)
        XCTAssertEqual(summary.groupCount, 1)
        XCTAssertEqual(summary.ruleCount, 2)
        XCTAssertTrue(summary.isUsableConfig)
        XCTAssertFalse(summary.hasProxyProviders)

        let empty = SubscriptionSummary.inspect("mixed-port: 7890\nlog-level: info\n")
        XCTAssertFalse(empty.isUsableConfig)
    }

    func testSubscriptionInfoDaysUntilExpire() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let future = SubscriptionInfo(upload: 0, download: 0, total: 100, expire: Int64(base.timeIntervalSince1970 + 86_400 * 3.2))
        XCTAssertEqual(future.daysUntilExpire(from: base), 4)

        let expired = SubscriptionInfo(upload: 0, download: 0, total: 100, expire: Int64(base.timeIntervalSince1970 - 3600))
        XCTAssertEqual(expired.daysUntilExpire(from: base), 0)

        let noExpire = SubscriptionInfo(upload: 0, download: 0, total: 100, expire: nil)
        XCTAssertNil(noExpire.daysUntilExpire(from: base))
    }

    func testSubscriptionFetcherMetadataParsing() {
        let urlWithFragment = URL(string: "https://example.com/sub?token=abc#%E4%B8%89%E6%AF%9B%E6%9C%BA%E5%9C%BA.yaml")!
        let plainResponse = HTTPURLResponse(url: urlWithFragment, statusCode: 200, httpVersion: nil, headerFields: [
            "profile-update-interval": "12"
        ])!
        XCTAssertEqual(SubscriptionFetcher.parseSuggestedName(from: plainResponse, fallbackURL: urlWithFragment), "三毛机场")
        XCTAssertEqual(SubscriptionFetcher.parseUpdateIntervalHours(from: plainResponse), 12)

        let cdResponse = HTTPURLResponse(url: urlWithFragment, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Disposition": "attachment; filename*=UTF-8''My%20Airport.yml"
        ])!
        XCTAssertEqual(SubscriptionFetcher.parseSuggestedName(from: cdResponse, fallbackURL: urlWithFragment), "My Airport")
        XCTAssertNil(SubscriptionFetcher.parseUpdateIntervalHours(from: cdResponse))
    }

    func testTunHelperNewsyslogRotationConfig() {
        let conf = TunHelperManager.newsyslogConfContent
        XCTAssertTrue(conf.contains(TunHelperManager.logFilePath))
        XCTAssertTrue(conf.contains("5120"))
        XCTAssertTrue(conf.contains("ZN"))
    }
}
