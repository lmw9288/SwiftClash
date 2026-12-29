import Foundation

/// Deterministic 3-layer YAML compiler for Mihomo / Clash configs:
///   Layer 1: Raw subscription YAML (read-only; anchors, aliases, comments preserved)
///   Layer 2: User custom rules (prepended to `rules:`) + optional raw YAML overrides
///   Layer 3: App runtime settings (ports, mode, ipv6, ephemeral controller, TUN/DNS)
public enum ConfigCompiler {
    /// Keys owned exclusively by SwiftClash runtime settings.
    private static let managedRuntimeKeys: Set<String> = [
        "port",
        "socks-port",
        "redir-port",
        "tproxy-port",
        "mixed-port",
        "allow-lan",
        "bind-address",
        "mode",
        "log-level",
        "ipv6",
        "external-controller",
        "external-controller-unix",
        "secret",
        "find-process-mode",
        "profile",
        "tun"
    ]

    public struct CompiledSection: Equatable, Sendable {
        public let key: String? // nil for preamble (leading comments/blank lines)
        public var lines: [String]
    }

    /// Minimal valid Clash/Mihomo config used when no subscription is active.
    public static func fallbackMinimalYAML() -> String {
        """
        proxies: []

        proxy-groups:
          - name: PROXY
            type: select
            proxies:
              - DIRECT

        rules:
          - MATCH,DIRECT
        """
    }

    /// Compiles the 3 layers into a single Mihomo `runtime.yaml` string.
    public static func compile(
        baseYAML: String?,
        customRules: [CustomRule],
        customProxyGroups: [CustomProxyGroup] = [],
        rawOverrideYAML: String,
        settings: AppSettings,
        controllerPort: Int,
        controllerSecret: String
    ) -> String {
        let source = {
            guard let baseYAML, !stripBOMAndNormalize(baseYAML).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return fallbackMinimalYAML()
            }
            return baseYAML
        }()

        var sections = parseTopLevelSections(source)

        // 1. Apply optional raw override YAML (supports Clash Verge `append-proxy-groups` and `prepend-rules` directives).
        var overridePrependedRules: [String] = []
        let trimmedOverride = stripBOMAndNormalize(rawOverrideYAML).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty {
            let overrideSections = parseTopLevelSections(trimmedOverride)
            for overrideSection in overrideSections {
                guard let key = overrideSection.key else { continue }
                if key == "append-proxy-groups" {
                    let bodyLines = trimTrailingBlankLines(Array(overrideSection.lines.dropFirst()))
                    appendProxyGroups(bodyLines, in: &sections)
                } else if key == "prepend-rules" {
                    let bodyLines = trimTrailingBlankLines(Array(overrideSection.lines.dropFirst()))
                    overridePrependedRules.append(contentsOf: extractRuleItems(from: bodyLines))
                } else {
                    replaceOrAppend(section: overrideSection, in: &sections)
                }
            }
        }

        // 1b. Append visual custom proxy groups (no raw YAML needed).
        let enabledGroups = customProxyGroups.filter { group in
            group.enabled
                && !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !group.proxies.isEmpty
        }
        if !enabledGroups.isEmpty {
            let groupLines = serializeCustomProxyGroups(enabledGroups)
            appendProxyGroups(groupLines, in: &sections)
        }

        // 2. Strip keys owned by App runtime settings (preserve `dns` unless TUN needs it).
        sections.removeAll { section in
            guard let key = section.key else { return false }
            return managedRuntimeKeys.contains(key)
        }

        // 3. Inject DNS block when TUN is enabled and base config doesn't define one.
        if settings.tunEnabled {
            let hasDNS = sections.contains { $0.key == "dns" }
            if !hasDNS {
                sections.append(CompiledSection(key: "dns", lines: defaultDNSLines(mode: settings.dnsMode)))
            }
        }

        // 3b. Inject default TLS/HTTP sniffer matching Clash Verge if not defined,
        //     so pure-IP / gRPC / TLS connections accurately match domain rules.
        let hasSniffer = sections.contains { $0.key == "sniffer" }
        if !hasSniffer {
            sections.append(CompiledSection(key: "sniffer", lines: defaultSnifferLines()))
        }

        // 4. Prepend enabled custom rules (plus override `prepend-rules`) to the top of `rules:`.
        let enabledRules = customRules
            .filter { rule in
                guard rule.enabled else { return false }
                let hasPayload = !rule.payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if rule.type == .raw {
                    return hasPayload
                }
                let hasTarget = !rule.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return hasPayload && hasTarget
            }
            .map { yamlQuoteIfNeeded($0.formattedRule) }

        let allPrependedRules = enabledRules + overridePrependedRules.map { yamlQuoteIfNeeded($0) }
        if !allPrependedRules.isEmpty {
            prependRules(allPrependedRules, in: &sections)
        }

        // 5. Build Layer 3 runtime header.
        var runtimeLines: [String] = [
            "# Generated by SwiftClash — do not edit directly.",
            "mixed-port: \(settings.mixedPort)",
            "allow-lan: \(settings.allowLan ? "true" : "false")",
            "bind-address: '\(settings.allowLan ? "*" : "127.0.0.1")'",
            "mode: \(settings.mode.rawValue)",
            "log-level: \(settings.logLevel.rawValue)",
            "ipv6: \(settings.ipv6 ? "true" : "false")",
            "find-process-mode: always",
            "external-controller: '127.0.0.1:\(controllerPort)'",
            "secret: '\(controllerSecret)'",
            "profile:",
            "  store-selected: true",
            "  store-fake-ip: true"
        ]

        if settings.tunEnabled {
            runtimeLines.append(contentsOf: [
                "tun:",
                "  enable: true",
                "  stack: \(settings.tunStack.rawValue)",
                "  auto-route: true",
                "  auto-detect-interface: true",
                "  dns-hijack:",
                "    - any:53"
            ])
        } else {
            runtimeLines.append("tun:")
            runtimeLines.append("  enable: false")
        }

        var outputParts: [String] = [runtimeLines.joined(separator: "\n")]

        for section in sections {
            let body = trimTrailingBlankLines(section.lines).joined(separator: "\n")
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                outputParts.append(body)
            }
        }

        return outputParts.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Section Parsing

    /// Strips UTF-8 BOM and normalizes CRLF/CR line endings to LF.
    public static func stripBOMAndNormalize(_ text: String) -> String {
        var result = text
        if result.hasPrefix("\u{FEFF}") {
            result.removeFirst()
        }
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")
        return result
    }

    /// Splits a YAML document into top-level sections while preserving comments, anchors,
    /// aliases, merge keys, indented lists, and column-0 lists (`- item`).
    public static func parseTopLevelSections(_ rawYAML: String) -> [CompiledSection] {
        let normalized = stripBOMAndNormalize(rawYAML)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var sections: [CompiledSection] = []
        var currentKey: String?
        var currentLines: [String] = []

        func flush() {
            guard !currentLines.isEmpty else { return }
            sections.append(CompiledSection(key: currentKey, lines: currentLines))
            currentLines = []
        }

        for line in lines {
            if let key = extractTopLevelKey(from: line) {
                flush()
                currentKey = key
                currentLines = [line]
            } else {
                currentLines.append(line)
            }
        }
        flush()

        return sections
    }

    /// Returns the YAML key if `line` starts at column 0 and is a mapping key (e.g. `rules:` or `proxy-groups:`).
    /// Returns nil for comments, blank lines, indented lines, list items (`- ...`), and document markers (`---`/`...`).
    private static func extractTopLevelKey(from line: String) -> String? {
        guard !line.isEmpty else { return nil }
        guard let first = line.first else { return nil }
        // Must start at column 0, not whitespace, not comment, not list item.
        if first == " " || first == "\t" || first == "#" || first == "-" {
            return nil
        }
        if line == "---" || line == "..." || line.hasPrefix("--- ") || line.hasPrefix("... ") {
            return nil
        }

        // Support quoted keys like 'foo': or "foo":
        if first == "'" || first == "\"" {
            let quote = first
            var idx = line.index(after: line.startIndex)
            while idx < line.endIndex {
                if line[idx] == quote {
                    let afterQuote = line.index(after: idx)
                    if afterQuote < line.endIndex && line[afterQuote] == ":" {
                        let key = String(line[line.index(after: line.startIndex)..<idx])
                        let restIndex = line.index(after: afterQuote)
                        if restIndex == line.endIndex || line[restIndex] == " " || line[restIndex] == "\t" {
                            return key
                        }
                    }
                    return nil
                }
                idx = line.index(after: idx)
            }
            return nil
        }

        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let afterColon = line.index(after: colonIdx)
        // Must be followed by EOL or whitespace so URLs/timestamps aren't misread as keys.
        guard afterColon == line.endIndex || line[afterColon] == " " || line[afterColon] == "\t" else {
            return nil
        }

        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        return key
    }

    private static func serializeCustomProxyGroups(_ groups: [CustomProxyGroup]) -> [String] {
        var lines: [String] = []
        for group in groups {
            let name = yamlSingleQuoted(group.name.trimmingCharacters(in: .whitespacesAndNewlines))
            lines.append("  - name: \(name)")
            lines.append("    type: \(group.type.rawValue)")
            if group.type == .urlTest || group.type == .fallback {
                let url = yamlSingleQuoted(group.testURL.trimmingCharacters(in: .whitespacesAndNewlines))
                lines.append("    url: \(url)")
                lines.append("    interval: \(max(30, group.interval))")
            }
            lines.append("    proxies:")
            for proxy in group.proxies {
                let trimmed = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append("      - \(yamlSingleQuoted(trimmed))")
                }
            }
        }
        return lines
    }

    private static func yamlSingleQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "''"))'"
    }

    private static func replaceOrAppend(section: CompiledSection, in sections: inout [CompiledSection]) {
        guard let key = section.key else { return }
        if let idx = sections.firstIndex(where: { $0.key == key }) {
            sections[idx] = section
        } else {
            sections.append(section)
        }
    }

    private static func prependRules(_ newRuleValues: [String], in sections: inout [CompiledSection]) {
        guard let idx = sections.firstIndex(where: { $0.key == "rules" }) else {
            var lines = ["rules:"]
            lines.append(contentsOf: newRuleValues.map { "  - \($0)" })
            lines.append("  - MATCH,DIRECT")
            sections.append(CompiledSection(key: "rules", lines: lines))
            return
        }

        let existingLines = sections[idx].lines
        guard !existingLines.isEmpty else {
            sections[idx].lines = ["rules:"] + newRuleValues.map { "  - \($0)" }
            return
        }

        let header = existingLines[0]
        let inlineValue = inlineValueAfterColon(header)

        // Handle inline `rules: []` or `rules: null` or `rules: ~`
        if let inlineValue, ["[]", "null", "~"].contains(inlineValue) {
            sections[idx].lines = ["rules:"] + newRuleValues.map { "  - \($0)" }
            return
        }

        // Preserve any trailing comment on the `rules:` header line and match existing list indentation.
        let tail = Array(existingLines.dropFirst())
        let indent = detectListIndent(in: tail) ?? "  "
        let formattedNewLines = newRuleValues.map { "\(indent)- \($0)" }
        sections[idx].lines = [header] + formattedNewLines + tail
    }

    private static func detectListIndent(in lines: [String]) -> String? {
        for line in lines {
            let trimmedLeft = line.drop(while: { $0 == " " })
            if trimmedLeft.hasPrefix("- ") || trimmedLeft == "-" {
                let spaceCount = line.count - trimmedLeft.count
                return String(repeating: " ", count: spaceCount)
            }
        }
        return nil
    }

    private static func reindentListBlock(_ lines: [String], to targetIndent: String) -> [String] {
        guard let sourceIndent = detectListIndent(in: lines) else { return lines }
        let sourceCount = sourceIndent.count
        return lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                return line
            }
            let leadingSpaces = line.prefix(while: { $0 == " " }).count
            let stripped = String(line.dropFirst(min(leadingSpaces, sourceCount)))
            return targetIndent + stripped
        }
    }

    private static func appendProxyGroups(_ newGroupLines: [String], in sections: inout [CompiledSection]) {
        guard !newGroupLines.isEmpty else { return }
        guard let idx = sections.firstIndex(where: { $0.key == "proxy-groups" }) else {
            let reindented = reindentListBlock(newGroupLines, to: "  ")
            sections.append(CompiledSection(key: "proxy-groups", lines: ["proxy-groups:"] + reindented))
            return
        }

        let existingLines = trimTrailingBlankLines(sections[idx].lines)
        guard !existingLines.isEmpty else {
            let reindented = reindentListBlock(newGroupLines, to: "  ")
            sections[idx].lines = ["proxy-groups:"] + reindented
            return
        }

        let header = existingLines[0]
        let inlineValue = inlineValueAfterColon(header)
        if let inlineValue, ["[]", "null", "~"].contains(inlineValue) {
            let reindented = reindentListBlock(newGroupLines, to: "  ")
            sections[idx].lines = ["proxy-groups:"] + reindented
            return
        }

        let tail = Array(existingLines.dropFirst())
        let targetIndent = detectListIndent(in: tail) ?? "  "
        let reindented = reindentListBlock(newGroupLines, to: targetIndent)
        sections[idx].lines = [header] + tail + reindented
    }

    private static func extractRuleItems(from lines: [String]) -> [String] {
        lines.compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") else { return nil }
            var value = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2)
                || (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2) {
                value = String(value.dropFirst().dropLast())
            }
            return value.isEmpty ? nil : value
        }
    }

    private static func inlineValueAfterColon(_ line: String) -> String? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        var rest = String(line[line.index(after: colonIdx)...])
        if let hashIdx = rest.firstIndex(of: "#") {
            rest = String(rest[..<hashIdx])
        }
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func defaultSnifferLines() -> [String] {
        [
            "sniffer:",
            "  enable: true",
            "  parse-pure-ip: true",
            "  force-dns-mapping: true",
            "  override-destination: false",
            "  sniff:",
            "    TLS:",
            "      ports:",
            "        - 443",
            "        - 8443",
            "    HTTP:",
            "      ports:",
            "        - 80",
            "        - 8080-8880"
        ]
    }

    private static func defaultDNSLines(mode: DnsMode) -> [String] {
        var lines = [
            "dns:",
            "  enable: true",
            "  ipv6: false",
            "  enhanced-mode: \(mode.rawValue)"
        ]
        if mode == .fakeIP {
            lines.append(contentsOf: [
                "  fake-ip-range: 198.18.0.1/16",
                "  fake-ip-filter:",
                "    - '*.lan'",
                "    - '*.local'",
                "    - '+.msftconnecttest.com'",
                "    - '+.msftncsi.com'"
            ])
        }
        lines.append(contentsOf: [
            "  default-nameserver:",
            "    - 223.5.5.5",
            "    - 119.29.29.29",
            "  nameserver:",
            "    - https://dns.alidns.com/dns-query",
            "    - https://doh.pub/dns-query",
            "  fallback:",
            "    - https://1.1.1.1/dns-query",
            "    - https://dns.google/dns-query"
        ])
        return lines
    }

    private static func trimTrailingBlankLines(_ lines: [String]) -> [String] {
        var result = lines
        while let last = result.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            result.removeLast()
        }
        return result
    }

    /// Quotes a rule string if it contains YAML-special characters.
    private static func yamlQuoteIfNeeded(_ value: String) -> String {
        let needsQuote = value.contains(":") || value.contains("#") || value.contains("'") || value.contains("\"") || value.contains("[") || value.contains("]") || value.contains("{") || value.contains("}") || value.contains(" ")
        guard needsQuote else { return value }
        let escaped = value.replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }
}
