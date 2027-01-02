import SwiftClashCore
import SwiftUI

struct RulesView: View {
    @Bindable var state: AppState
    @FocusState private var isCustomSearchFocused: Bool
    @FocusState private var isActiveSearchFocused: Bool
    @FocusState private var isTesterFocused: Bool
    @State private var showAddSheet = false
    @State private var showBatchAddSheet = false
    @State private var editingRule: CustomRule?
    @State private var showAddGroupSheet = false
    @State private var editingGroup: CustomProxyGroup?
    @State private var showOverrideEditor = false
    @State private var selectedRuleTargetFilter: String? = nil

    private var customRuleTargetCounts: [(target: String, count: Int)] {
        var counts: [String: Int] = [:]
        for rule in state.customRules {
            let t = rule.target.isEmpty ? "RAW" : rule.target
            counts[t, default: 0] += 1
        }
        return counts.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .map { ($0.key, $0.value) }
    }

    private var filteredCustomRules: [(index: Int, rule: CustomRule)] {
        let query = state.customRuleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.customRules.enumerated().compactMap { index, rule in
            if let targetFilter = selectedRuleTargetFilter {
                let t = rule.target.isEmpty ? "RAW" : rule.target
                if t != targetFilter { return nil }
            }
            if query.isEmpty { return (index, rule) }
            let hit = rule.type.rawValue.lowercased().contains(query)
                || rule.payload.lowercased().contains(query)
                || rule.target.lowercased().contains(query)
            return hit ? (index, rule) : nil
        }
    }

    private var filteredActiveRules: [MihomoRuleItem] {
        let query = state.ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return state.activeRules }
        return state.activeRules.filter { item in
            item.type.lowercased().contains(query)
                || item.payload.lowercased().contains(query)
                || item.proxy.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("规则页签", selection: $state.rulesSubTabRaw) {
                    Text("我的规则 (\(state.customRules.count))").tag("custom")
                    Text("生效规则 (\(state.activeRules.count))").tag("active")
                    Text("规则测试").tag("tester")
                    Text("策略组 & 覆写").tag("groups")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 480)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch state.rulesSubTabRaw {
                    case "active":
                        activeRulesSection
                    case "tester":
                        ruleTesterSection
                    case "groups":
                        customProxyGroupsSection
                        overrideSection
                    default:
                        customRulesSection
                    }
                }
                .padding(16)
            }
        }
        .sheet(isPresented: $showAddSheet) {
            CustomRuleEditorSheet(
                existing: nil,
                availableTargets: availableTargets,
                runningProcesses: state.runningAppProcessNames(),
                onSave: { rule in
                    Task { await state.addCustomRule(rule) }
                }
            )
        }
        .sheet(isPresented: $showBatchAddSheet) {
            BatchAddRulesSheet(
                availableTargets: availableTargets,
                onSave: { rules in
                    Task { await state.addBatchCustomRules(rules) }
                }
            )
        }
        .sheet(item: $editingRule) { rule in
            CustomRuleEditorSheet(
                existing: rule,
                availableTargets: availableTargets,
                runningProcesses: state.runningAppProcessNames(),
                onSave: { updated in
                    Task { await state.updateCustomRule(updated) }
                }
            )
        }
        .sheet(isPresented: $showAddGroupSheet) {
            CustomProxyGroupEditorSheet(
                existing: nil,
                availableMembers: availableGroupMembers,
                onSave: { group in
                    Task { await state.addCustomProxyGroup(group) }
                }
            )
        }
        .sheet(item: $editingGroup) { group in
            CustomProxyGroupEditorSheet(
                existing: group,
                availableMembers: availableGroupMembers,
                onSave: { updated in
                    Task { await state.updateCustomProxyGroup(updated) }
                }
            )
        }
        .onChange(of: state.searchFocusTick) { _, _ in
            if state.selectedTab == .rules {
                switch state.rulesSubTabRaw {
                case "active": isActiveSearchFocused = true
                case "tester": isTesterFocused = true
                default: isCustomSearchFocused = true
                }
            }
        }
    }

    private var availableGroupMembers: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for builtin in ["DIRECT", "REJECT"] {
            if seen.insert(builtin).inserted { result.append(builtin) }
        }
        for groupName in state.orderedGroupNames where groupName != "GLOBAL" {
            if seen.insert(groupName).inserted { result.append(groupName) }
        }
        for (name, node) in state.proxyNodes.sorted(by: { $0.key < $1.key }) where !node.isGroup {
            if seen.insert(name).inserted { result.append(name) }
        }
        return result
    }

    private var availableTargets: [String] {
        var targets = state.orderedGroupNames.filter { $0 != "GLOBAL" }
        for g in state.customProxyGroups where g.enabled && !targets.contains(g.name) {
            targets.append(g.name)
        }
        for builtin in ["DIRECT", "REJECT"] where !targets.contains(builtin) {
            targets.append(builtin)
        }
        return targets
    }

    // MARK: - Rule Tester

    private func runLiveRouteProbe() {
        let query = state.ruleTestQuery
        let normalized = RuleTester.normalizeHost(query)
        guard !state.isProbingRoute, !normalized.isEmpty else { return }
        state.liveRuleProbeFailed = false
        state.liveRuleProbeHost = ""
        state.liveRuleProbeRule = ""
        state.liveRuleProbeChain = []
        Task {
            if let res = await state.probeRouteLive(urlOrHost: query) {
                state.liveRuleProbeHost = normalized
                state.liveRuleProbeRule = res.rule
                state.liveRuleProbeChain = res.chain
            } else {
                state.liveRuleProbeFailed = true
            }
        }
    }

    private var ruleTesterSection: some View {
        let localMatch = RuleTester.evaluate(
            query: state.ruleTestQuery,
            processName: state.ruleTestProcess,
            rules: state.activeRules,
            nodes: state.proxyNodes
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("路由规则测试器")
                        .font(.title3.weight(.semibold))
                    Text("输入域名/网址（可选填进程名），即时预览命中规则；按回车或点「实测内核」可精确验证 RuleSet 与 GEOIP。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                SCSearchField(
                    placeholder: "例如 https://antigravity.google 或 mempool.com",
                    text: $state.ruleTestQuery,
                    maxWidth: nil,
                    focus: $isTesterFocused,
                    onSubmit: runLiveRouteProbe
                )
                SCSearchField(
                    placeholder: "进程名（可选）",
                    text: $state.ruleTestProcess,
                    maxWidth: 180,
                    onSubmit: runLiveRouteProbe
                )
                Button(action: runLiveRouteProbe) {
                    if state.isProbingRoute {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("实测内核", systemImage: "bolt.horizontal")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isProbingRoute || RuleTester.normalizeHost(state.ruleTestQuery).isEmpty)
            }

            HStack(spacing: 6) {
                Text("常用:")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                ForEach(["antigravity.google", "chatgpt.com", "vercel.com", "unisat.io", "byteplus.com"], id: \.self) { host in
                    Button {
                        state.ruleTestQuery = host
                        runLiveRouteProbe()
                    } label: {
                        Text(host)
                            .font(.system(size: 10.5, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(SCTheme.subtleSurface))
                            .overlay(Capsule().strokeBorder(SCTheme.hairline, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isProbingRoute)
                }
                Spacer()
            }

            if !state.liveRuleProbeHost.isEmpty && state.liveRuleProbeHost == RuleTester.normalizeHost(state.ruleTestQuery) {
                HStack(spacing: 8) {
                    SCBadgePill(text: "内核实测", color: .green, filled: true)
                    Text(state.liveRuleProbeRule)
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(state.liveRuleProbeChain.joined(separator: " → "))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(state.liveRuleProbeChain.contains("DIRECT") ? Color.green : Color.accentColor)
                    Spacer()
                    Button {
                        let summary = "\(state.liveRuleProbeHost) → \(state.liveRuleProbeRule) → \(state.liveRuleProbeChain.joined(separator: " → "))"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary, forType: .string)
                        state.showToast("已复制实测结果")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("复制实测结果")

                    Button("查看日志") {
                        state.logSearchText = state.liveRuleProbeHost
                        state.selectedTab = .logs
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.09)))
            } else if let localMatch {
                HStack(spacing: 8) {
                    SCBadgePill(
                        text: localMatch.hasUncertainRuleSet ? "本地预估" : "本地命中",
                        color: localMatch.hasUncertainRuleSet ? .orange : .accentColor
                    )
                    Text(localMatch.rule.payload.isEmpty ? localMatch.rule.type : "\(localMatch.rule.type)(\(localMatch.rule.payload))")
                        .font(.system(.caption, design: .monospaced))
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(localMatch.exitChain.joined(separator: " → "))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(localMatch.exitChain.contains("DIRECT") ? Color.green : Color.primary)
                    Spacer()
                    if localMatch.hasUncertainRuleSet {
                        Text("前面含 RuleSet/GEOIP，建议点「实测内核」")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(SCTheme.subtleSurface))
            } else if state.liveRuleProbeFailed && !state.ruleTestQuery.isEmpty {
                Text("内核实测未抓到匹配日志，请确认网址可访问或查看「日志」页。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    // MARK: - Visual Custom Proxy Groups

    private var customProxyGroupsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自定义策略组（免写 YAML）")
                        .font(.title3.weight(.semibold))
                    Text("可视化创建 select / url-test / fallback 策略组，更新订阅不会丢失。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showAddGroupSheet = true
                } label: {
                    Label("新建策略组", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if state.customProxyGroups.isEmpty {
                Text("暂无自定义策略组。点击「新建策略组」即可勾选节点组建专属分组。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(SCTheme.subtleSurface))
            } else {
                VStack(spacing: 6) {
                    ForEach(state.customProxyGroups) { group in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { group.enabled },
                                set: { _ in Task { await state.toggleCustomProxyGroup(id: group.id) } }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            SCBadgePill(text: group.type.rawValue, color: .accentColor)

                            Text(group.name)
                                .font(.callout.weight(.medium))

                            Text("\(group.proxies.count) 成员")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            if let liveNow = state.proxyNodes[group.name]?.now {
                                let leaf = ProxyChainResolver.resolveLeafNode(for: liveNow, in: state.proxyNodes)
                                Text("→ \(ProxyRegionClassifier.displayNameWithFlag(leaf?.name ?? liveNow))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            let refCount = state.customRules.filter { $0.target == group.name }.count
                            if refCount > 0 {
                                Button {
                                    selectedRuleTargetFilter = group.name
                                    state.rulesSubTabRaw = "custom"
                                } label: {
                                    SCBadgePill(text: "\(refCount) 条规则", color: .blue)
                                }
                                .buttonStyle(.plain)
                                .help("点击查看指向「\(group.name)」的规则")
                            }

                            Spacer()

                            Button {
                                editingGroup = group
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("编辑策略组")

                            Button(role: .destructive) {
                                Task { await state.deleteCustomProxyGroup(id: group.id) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("删除策略组")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(SCTheme.subtleSurface))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SCTheme.hairline, lineWidth: 0.6))
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    // MARK: - Custom Prepend Rules

    private var customRulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("我的优先规则")
                        .font(.title3.weight(.semibold))
                    Text("自动插入订阅规则最顶部，更新订阅永远不会被覆盖。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !state.customRules.isEmpty {
                    SCSearchField(
                        placeholder: "搜索优先规则...",
                        text: $state.customRuleSearchText,
                        maxWidth: 190,
                        focus: $isCustomSearchFocused
                    )
                }
                Menu {
                    ForEach(RuleTemplate.allCases) { template in
                        Button {
                            Task { await state.applyRuleTemplate(template) }
                        } label: {
                            Label(template.displayName, systemImage: template.systemImage)
                        }
                    }
                } label: {
                    Label("分流模板", systemImage: "square.stack.3d.up")
                }
                .controlSize(.small)
                .fixedSize()
                .help("一键追加常用分流规则模板")

                Button {
                    showBatchAddSheet = true
                } label: {
                    Label("批量添加", systemImage: "text.badge.plus")
                }
                .controlSize(.small)
                .help("每行一条域名、IP 段或完整 Clash 规则")

                Button {
                    showAddSheet = true
                } label: {
                    Label("添加规则", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if customRuleTargetCounts.count >= 2 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        targetFilterPill(title: "全部", target: nil, count: state.customRules.count)
                        ForEach(customRuleTargetCounts, id: \.target) { item in
                            targetFilterPill(title: item.target, target: item.target, count: item.count)
                        }
                    }
                }
            }

            if state.customRules.isEmpty {
                Text("暂无自定义规则。点击「添加规则」，或在「连接」列表右键域名一键添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            } else if filteredCustomRules.isEmpty {
                Text("没有匹配的优先规则")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            } else {
                let isFilteringCustom = !state.customRuleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedRuleTargetFilter != nil
                VStack(spacing: 6) {
                    ForEach(filteredCustomRules, id: \.rule.id) { item in
                        let index = item.index
                        let rule = item.rule
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { rule.enabled },
                                set: { _ in Task { await state.toggleCustomRule(id: rule.id) } }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            Text(rule.type.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))

                            Text(rule.payload)
                                .font(.system(.callout, design: .monospaced))
                                .lineLimit(1)

                            Spacer()

                            if !rule.target.isEmpty {
                                Text(rule.target)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }

                            Button {
                                editingRule = rule
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("编辑规则")

                            if !isFilteringCustom {
                                Button {
                                    Task { await state.moveCustomRule(from: index, direction: -1) }
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == 0)

                                Button {
                                    Task { await state.moveCustomRule(from: index, direction: 1) }
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.borderless)
                                .disabled(index == state.customRules.count - 1)
                            }

                            Button(role: .destructive) {
                                Task { await state.deleteCustomRule(id: rule.id) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
                    }
                }
            }
        }
    }

    // MARK: - Optional Raw YAML Override

    private func targetFilterPill(title: String, target: String?, count: Int) -> some View {
        let isActive = selectedRuleTargetFilter == target
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedRuleTargetFilter = (isActive && target != nil) ? nil : target
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption2.weight(isActive ? .semibold : .regular))
                Text("\(count)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(isActive ? Color.white.opacity(0.85) : .secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(isActive ? Color.accentColor : Color.secondary.opacity(0.11)))
            .foregroundStyle(isActive ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var overrideSection: some View {
        DisclosureGroup("高级 YAML 覆写（可选）", isExpanded: $showOverrideEditor) {
            VStack(alignment: .leading, spacing: 8) {
                Text("在此填写的顶级 YAML 块（如 sniffer / dns）会在编译时覆盖订阅对应字段，校验失败不会影响当前运行。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $state.rawOverrideYAML)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 170)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))

                HStack {
                    Menu("插入模板") {
                        Button("hosts 映射") {
                            let snippet = "\nhosts:\n  'example.internal': '127.0.0.1'\n"
                            state.rawOverrideYAML = state.rawOverrideYAML.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + snippet
                        }
                        Button("追加策略组") {
                            let snippet = """

                            append-proxy-groups:
                              - name: '自定义组'
                                type: select
                                proxies:
                                  - 'DIRECT'
                            """
                            state.rawOverrideYAML = state.rawOverrideYAML.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + snippet + "\n"
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    Spacer()
                    Button("校验并热重载") {
                        Task { await state.applyConfigAndReload() }
                    }
                    .controlSize(.small)
                }
            }
            .padding(.top, 6)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
    }

    // MARK: - Active Compiled Rules

    private var activeRulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("当前生效规则 (\(filteredActiveRules.count))")
                    .font(.title3.weight(.semibold))
                Spacer()
                SCSearchField(
                    placeholder: "搜索规则...",
                    text: $state.ruleSearchText,
                    maxWidth: 230,
                    focus: $isActiveSearchFocused
                )
            }

            LazyVStack(spacing: 4) {
                ForEach(filteredActiveRules.prefix(200)) { item in
                    HStack(spacing: 10) {
                        Text(item.type)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Text(item.payload)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Text(item.proxy)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.05)))
                }
                if filteredActiveRules.count > 200 {
                    Text("仅显示前 200 条，请使用上方搜索框精确查找。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
        }
    }
}

private struct CustomProxyGroupEditorSheet: View {
    let existing: CustomProxyGroup?
    let availableMembers: [String]
    let onSave: (CustomProxyGroup) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type: CustomProxyGroupType = .select
    @State private var selectedMembers: [String] = []
    @State private var interval = 300
    @State private var searchText = ""
    @State private var selectedRegion: ProxyRegion? = nil

    private var filteredCandidates: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return availableMembers.filter { member in
            if let region = selectedRegion, member != "DIRECT", member != "REJECT" {
                if ProxyRegionClassifier.classify(member) != region { return false }
            }
            if query.isEmpty { return true }
            return member.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? "新建自定义策略组" : "编辑自定义策略组")
                .font(.headline)

            HStack(spacing: 12) {
                TextField("策略组名称（例如 AI 专线）", text: $name)
                    .textFieldStyle(.roundedBorder)
                Picker("类型", selection: $type) {
                    ForEach(CustomProxyGroupType.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .frame(width: 220)
            }

            if type == .urlTest || type == .fallback {
                HStack(spacing: 8) {
                    Text("自动测速间隔（秒）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Stepper("\(interval)s", value: $interval, in: 60...1800, step: 60)
                    Spacer()
                }
            }

            HStack(spacing: 8) {
                SCSearchField(placeholder: "筛选节点...", text: $searchText, maxWidth: 220)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Button("全部") { selectedRegion = nil }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(selectedRegion == nil ? .accentColor : .secondary)
                        ForEach([ProxyRegion.unitedStates, .singapore, .japan, .hongKong, .taiwan, .korea, .europe], id: \.id) { region in
                            Button("\(region.flag) \(region.displayName)") {
                                selectedRegion = (selectedRegion == region) ? nil : region
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(selectedRegion == region ? .accentColor : .secondary)
                        }
                    }
                }
            }

            HStack {
                Text("已选 \(selectedMembers.count) 个成员（按勾选顺序生效）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !selectedMembers.isEmpty {
                    Button("清空选择") { selectedMembers.removeAll() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }

            List(filteredCandidates, id: \.self) { member in
                let isPicked = selectedMembers.contains(member)
                Button {
                    if let idx = selectedMembers.firstIndex(of: member) {
                        selectedMembers.remove(at: idx)
                    } else {
                        selectedMembers.append(member)
                    }
                } label: {
                    HStack {
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isPicked ? Color.accentColor : Color.secondary)
                        Text(member)
                        Spacer()
                        if let order = selectedMembers.firstIndex(of: member) {
                            SCBadgePill(text: "#\(order + 1)", color: .accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.bordered)
            .frame(height: 240)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存并应用") {
                    let group = CustomProxyGroup(
                        id: existing?.id ?? UUID(),
                        enabled: existing?.enabled ?? true,
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        type: type,
                        proxies: selectedMembers,
                        interval: interval
                    )
                    onSave(group)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedMembers.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 600)
        .onAppear {
            if let existing {
                name = existing.name
                type = existing.type
                selectedMembers = existing.proxies
                interval = existing.interval
            }
        }
    }
}

private struct BatchAddRulesSheet: View {
    let availableTargets: [String]
    let onSave: ([CustomRule]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var defaultType: CustomRuleType = .domainSuffix
    @State private var defaultTarget = "DIRECT"
    @State private var noResolve = false

    private var parsedRules: [CustomRule] {
        BatchRuleParser.parse(
            text: text,
            defaultType: defaultType,
            defaultTarget: defaultTarget,
            noResolve: noResolve
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("批量添加优先规则")
                .font(.headline)

            Text("每行输入一个域名/IP（按下方默认类型与目标生成），或直接粘贴完整 Clash 规则（如 DOMAIN-SUFFIX,foo.com,DIRECT）。# 开头为注释。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Picker("默认类型", selection: $defaultType) {
                    ForEach(CustomRuleType.allCases.filter { $0 != .raw }) { item in
                        Text("\(item.displayName)").tag(item)
                    }
                }
                Picker("默认目标", selection: $defaultTarget) {
                    ForEach(availableTargets, id: \.self) { t in
                        Text(t).tag(t)
                    }
                }
                if defaultType.supportsNoResolve {
                    Toggle("no-resolve", isOn: $noResolve)
                        .fixedSize()
                }
            }

            TextEditor(text: $text)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 190)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))

            HStack {
                Text("将解析 \(parsedRules.count) 条规则（自动跳过空行、注释与重复项）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                Button("添加并应用") {
                    onSave(parsedRules)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(parsedRules.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 560)
        .onAppear {
            defaultTarget = availableTargets.first ?? "DIRECT"
        }
    }
}

private struct CustomRuleEditorSheet: View {
    let existing: CustomRule?
    let availableTargets: [String]
    let runningProcesses: [String]
    let onSave: (CustomRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var type: CustomRuleType = .domainSuffix
    @State private var payload = ""
    @State private var target = "DIRECT"
    @State private var noResolve = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "添加优先规则" : "编辑优先规则")
                .font(.headline)

            Form {
                Picker("规则类型", selection: $type) {
                    ForEach(CustomRuleType.allCases) { item in
                        Text("\(item.displayName) (\(item.rawValue))").tag(item)
                    }
                }

                HStack(spacing: 8) {
                    TextField(
                        type == .raw
                            ? "完整规则（例如 AND,((PROCESS-NAME,foo),(NETWORK,udp)),REJECT）"
                            : (type == .processName ? "进程名（例如 Antigravity / curl）" : "匹配内容（例如 claude.ai / 10.0.0.0/8）"),
                        text: $payload
                    )
                    .onSubmit {
                        saveAndDismiss()
                    }
                    if type == .processName && !runningProcesses.isEmpty {
                        Menu("从运行中 App 选择") {
                            ForEach(runningProcesses, id: \.self) { proc in
                                Button(proc) {
                                    payload = proc
                                }
                            }
                        }
                        .fixedSize()
                    }
                }

                if type != .raw {
                    Picker("出站目标", selection: $target) {
                        ForEach(targetChoices, id: \.self) { t in
                            Text(t).tag(t)
                        }
                    }
                }

                if type.supportsNoResolve {
                    Toggle("no-resolve（不解析域名 DNS）", isOn: $noResolve)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存并应用") {
                    saveAndDismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            if let existing {
                type = existing.type
                payload = existing.payload
                target = existing.target.isEmpty ? (availableTargets.first ?? "DIRECT") : existing.target
                noResolve = existing.noResolve
            } else {
                target = availableTargets.first ?? "DIRECT"
            }
        }
    }

    private func saveAndDismiss() {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rule = CustomRule(
            id: existing?.id ?? UUID(),
            enabled: existing?.enabled ?? true,
            type: type,
            payload: trimmed,
            target: type == .raw ? "" : target,
            noResolve: noResolve
        )
        onSave(rule)
        dismiss()
    }

    private var targetChoices: [String] {
        var list = availableTargets
        if let existing, !existing.target.isEmpty, !list.contains(existing.target) {
            list.insert(existing.target, at: 0)
        }
        return list
    }
}
