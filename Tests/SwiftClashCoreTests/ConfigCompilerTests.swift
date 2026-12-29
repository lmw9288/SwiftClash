import XCTest
@testable import SwiftClashCore

final class ConfigCompilerTests: XCTestCase {
    func testPreservesAnchorsAliasesAndComments() {
        let baseYAML = """
        # Provider header comment
        port: 7890
        socks-port: 7891
        external-controller: 0.0.0.0:9090
        secret: old-secret
        mode: global

        x-common: &common
          udp: true
          skip-cert-verify: false

        proxies:
          # HK node
          - name: HK-1
            type: ss
            <<: *common

        proxy-groups:
          - name: PROXY
            type: select
            proxies:
              - HK-1
              - DIRECT

        rules:
          - GEOIP,CN,DIRECT
          - MATCH,PROXY
        """

        let customRules = [
            CustomRule(enabled: true, type: .domainSuffix, payload: "claude.ai", target: "PROXY"),
            CustomRule(enabled: false, type: .domain, payload: "disabled.example", target: "REJECT")
        ]

        let compiled = ConfigCompiler.compile(
            baseYAML: baseYAML,
            customRules: customRules,
            rawOverrideYAML: "",
            settings: AppSettings(mixedPort: 7899, mode: .rule, tunEnabled: false),
            controllerPort: 45123,
            controllerSecret: "abc123"
        )

        XCTAssertTrue(compiled.contains("mixed-port: 7899"))
        XCTAssertTrue(compiled.contains("mode: rule"))
        XCTAssertTrue(compiled.contains("external-controller: '127.0.0.1:45123'"))
        XCTAssertTrue(compiled.contains("secret: 'abc123'"))
        XCTAssertTrue(compiled.contains("profile:\n  store-selected: true"))
        XCTAssertFalse(compiled.contains("old-secret"))
        XCTAssertFalse(compiled.contains("0.0.0.0:9090"))
        XCTAssertFalse(compiled.contains("socks-port: 7891"))

        // Anchors, aliases, and comments preserved verbatim
        XCTAssertTrue(compiled.contains("x-common: &common"))
        XCTAssertTrue(compiled.contains("<<: *common"))
        XCTAssertTrue(compiled.contains("# HK node"))

        // Enabled custom rule prepended; disabled omitted
        XCTAssertTrue(compiled.contains("- DOMAIN-SUFFIX,claude.ai,PROXY"))
        XCTAssertFalse(compiled.contains("disabled.example"))

        let customRange = compiled.range(of: "DOMAIN-SUFFIX,claude.ai,PROXY")!
        let geoRange = compiled.range(of: "GEOIP,CN,DIRECT")!
        XCTAssertLessThan(customRange.lowerBound, geoRange.lowerBound)
    }

    func testMatchesColumnZeroRulesIndentation() {
        let baseYAML = """
        rules:
        - DOMAIN-SUFFIX,apple.com,DIRECT
        - MATCH,PROXY
        """

        let compiled = ConfigCompiler.compile(
            baseYAML: baseYAML,
            customRules: [CustomRule(type: .processName, payload: "WeChat", target: "DIRECT")],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )

        XCTAssertTrue(compiled.contains("rules:\n- PROCESS-NAME,WeChat,DIRECT\n- DOMAIN-SUFFIX,apple.com,DIRECT"))
    }

    func testHandlesInlineEmptyRulesAndMissingRules() {
        let emptyInline = """
        proxies: []
        rules: []
        """
        let c1 = ConfigCompiler.compile(
            baseYAML: emptyInline,
            customRules: [CustomRule(type: .domain, payload: "openai.com", target: "PROXY")],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertTrue(c1.contains("rules:\n  - DOMAIN,openai.com,PROXY"))
        XCTAssertFalse(c1.contains("rules: []"))

        let missingRules = "proxies: []\n"
        let c2 = ConfigCompiler.compile(
            baseYAML: missingRules,
            customRules: [CustomRule(type: .domain, payload: "openai.com", target: "PROXY")],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertTrue(c2.contains("rules:\n  - DOMAIN,openai.com,PROXY\n  - MATCH,DIRECT"))
    }

    func testInjectsTunAndDNSWhenEnabled() {
        let compiled = ConfigCompiler.compile(
            baseYAML: "proxies: []\nrules:\n  - MATCH,DIRECT\n",
            customRules: [],
            rawOverrideYAML: "",
            settings: AppSettings(tunEnabled: true, tunStack: .mixed, dnsMode: .fakeIP),
            controllerPort: 19090,
            controllerSecret: "sec"
        )

        XCTAssertTrue(compiled.contains("tun:\n  enable: true\n  stack: mixed"))
        XCTAssertTrue(compiled.contains("dns:\n  enable: true"))
        XCTAssertTrue(compiled.contains("enhanced-mode: fake-ip"))
    }

    func testHandlesUTF8BOMAndCRLF() {
        let raw = "\u{FEFF}proxies: []\r\nrules:\r\n  - MATCH,DIRECT\r\n"
        let compiled = ConfigCompiler.compile(
            baseYAML: raw,
            customRules: [],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertFalse(compiled.contains("\r"))
        XCTAssertFalse(compiled.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(compiled.contains("MATCH,DIRECT"))
    }

    func testAppliesRawOverrideYAML() {
        let base = """
        proxies: []
        sniffer:
          enable: false
        rules:
          - MATCH,DIRECT
        """
        let override = """
        sniffer:
          enable: true
          parse-pure-ip: true
        """
        let compiled = ConfigCompiler.compile(
            baseYAML: base,
            customRules: [],
            rawOverrideYAML: override,
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertTrue(compiled.contains("parse-pure-ip: true"))
        XCTAssertFalse(compiled.contains("enable: false\nrules:"))
    }

    func testAppendProxyGroupsAndRawRules() {
        let base = """
        proxy-groups:
            - { name: Main, type: select, proxies: [SG-1, DIRECT] }

        rules:
            - MATCH,Main
        """
        let override = """
        append-proxy-groups:
          - name: Antigravity
            type: select
            proxies:
              - SG-1
        prepend-rules:
          - 'DOMAIN-SUFFIX,example.org,Antigravity'
        """
        let rawRule = CustomRule(
            type: .raw,
            payload: "AND,((PROCESS-NAME,app),(NETWORK,udp),(DST-PORT,443)),REJECT",
            target: ""
        )
        let compiled = ConfigCompiler.compile(
            baseYAML: base,
            customRules: [rawRule],
            rawOverrideYAML: override,
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertFalse(compiled.contains("append-proxy-groups:"))
        XCTAssertFalse(compiled.contains("prepend-rules:"))
        XCTAssertTrue(compiled.contains("    - { name: Main, type: select, proxies: [SG-1, DIRECT] }\n    - name: Antigravity\n      type: select\n      proxies:\n        - SG-1"))
        XCTAssertTrue(compiled.contains("    - AND,((PROCESS-NAME,app),(NETWORK,udp),(DST-PORT,443)),REJECT"))
        XCTAssertTrue(compiled.contains("    - DOMAIN-SUFFIX,example.org,Antigravity"))
    }

    func testInjectsDefaultSnifferOnlyWhenAbsent() {
        let withoutSniffer = ConfigCompiler.compile(
            baseYAML: "proxies: []\nrules:\n  - MATCH,DIRECT\n",
            customRules: [],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertTrue(withoutSniffer.contains("sniffer:\n  enable: true\n  parse-pure-ip: true"))

        let withSniffer = ConfigCompiler.compile(
            baseYAML: "proxies: []\nsniffer:\n  enable: false\nrules:\n  - MATCH,DIRECT\n",
            customRules: [],
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertEqual(withSniffer.components(separatedBy: "\nsniffer:").count - 1, 1)
        XCTAssertTrue(withSniffer.contains("sniffer:\n  enable: false"))
    }

    func testCompilesCustomProxyGroups() {
        let base = """
        proxy-groups:
          - name: Main
            type: select
            proxies:
              - US-1
              - SG-1
        rules:
          - MATCH,Main
        """
        let groups = [
            CustomProxyGroup(name: "AI-Fast", type: .urlTest, proxies: ["US-1", "SG-1"], interval: 180),
            CustomProxyGroup(enabled: false, name: "DisabledGroup", type: .select, proxies: ["US-1"])
        ]
        let compiled = ConfigCompiler.compile(
            baseYAML: base,
            customRules: [],
            customProxyGroups: groups,
            rawOverrideYAML: "",
            settings: AppSettings(),
            controllerPort: 19090,
            controllerSecret: "sec"
        )
        XCTAssertTrue(compiled.contains("- name: 'AI-Fast'"))
        XCTAssertTrue(compiled.contains("type: url-test"))
        XCTAssertTrue(compiled.contains("interval: 180"))
        XCTAssertTrue(compiled.contains("- 'US-1'"))
        XCTAssertFalse(compiled.contains("DisabledGroup"))
    }
}
