import SwiftClashCore
import SwiftUI

struct RulesView: View {
    @Bindable var state: AppState
    @State private var searchText = ""
    @State private var customSearchText = ""
    @State private var showAddSheet = false
    @State private var editingRule: CustomRule?
    @State private var showOverrideEditor = false

    private var filteredCustomRules: [(index: Int, rule: CustomRule)] {
        let query = customSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.customRules.enumerated().compactMap { index, rule in
            if query.isEmpty { return (index, rule) }
            let hit = rule.type.rawValue.lowercased().contains(query)
                || rule.payload.lowercased().contains(query)
                || rule.target.lowercased().contains(query)
            return hit ? (index, rule) : nil
        }
    }

    private var filteredActiveRules: [MihomoRuleItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return state.activeRules }
        return state.activeRules.filter { item in
            item.type.lowercased().contains(query)
                || item.payload.lowercased().contains(query)
                || item.proxy.lowercased().contains(query)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                customRulesSection
                overrideSection
                activeRulesSection
            }
            .padding(16)
        }
        .sheet(isPresented: $showAddSheet) {
            CustomRuleEditorSheet(
                existing: nil,
                availableTargets: availableTargets,
                onSave: { rule in
                    Task { await state.addCustomRule(rule) }
                }
            )
        }
        .sheet(item: $editingRule) { rule in
            CustomRuleEditorSheet(
                existing: rule,
                availableTargets: availableTargets,
                onSave: { updated in
                    Task { await state.updateCustomRule(updated) }
                }
            )
        }
    }

    private var availableTargets: [String] {
        var targets = state.orderedGroupNames
        for builtin in ["DIRECT", "REJECT"] where !targets.contains(builtin) {
            targets.append(builtin)
        }
        return targets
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
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("搜索优先规则...", text: $customSearchText)
                            .textFieldStyle(.plain)
                        if !customSearchText.isEmpty {
                            Button {
                                customSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.10)))
                    .frame(maxWidth: 190)
                }
                Button {
                    showAddSheet = true
                } label: {
                    Label("添加规则", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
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
                let isFilteringCustom = !customSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                TextField("搜索规则...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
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

private struct CustomRuleEditorSheet: View {
    let existing: CustomRule?
    let availableTargets: [String]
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

                TextField(
                    type == .raw
                        ? "完整规则（例如 AND,((PROCESS-NAME,foo),(NETWORK,udp)),REJECT）"
                        : "匹配内容（例如 claude.ai / WeChat）",
                    text: $payload
                )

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
                    let rule = CustomRule(
                        id: existing?.id ?? UUID(),
                        enabled: existing?.enabled ?? true,
                        type: type,
                        payload: payload.trimmingCharacters(in: .whitespacesAndNewlines),
                        target: type == .raw ? "" : target,
                        noResolve: noResolve
                    )
                    onSave(rule)
                    dismiss()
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

    private var targetChoices: [String] {
        var list = availableTargets
        if let existing, !existing.target.isEmpty, !list.contains(existing.target) {
            list.insert(existing.target, at: 0)
        }
        return list
    }
}
