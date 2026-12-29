import SwiftClashCore
import SwiftUI

struct RulesView: View {
    @Bindable var state: AppState
    @State private var searchText = ""
    @State private var showAddSheet = false
    @State private var showOverrideEditor = false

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
            AddCustomRuleSheet(
                availableTargets: availableTargets,
                onSave: { rule in
                    Task { await state.addCustomRule(rule) }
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
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(state.customRules.enumerated()), id: \.element.id) { index, rule in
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
                    .frame(height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))

                HStack {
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

private struct AddCustomRuleSheet: View {
    let availableTargets: [String]
    let onSave: (CustomRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var type: CustomRuleType = .domainSuffix
    @State private var payload = ""
    @State private var target = "DIRECT"
    @State private var noResolve = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加优先规则")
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
                        ForEach(availableTargets, id: \.self) { t in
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
                        enabled: true,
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
        .frame(width: 440)
        .onAppear {
            target = availableTargets.first ?? "DIRECT"
        }
    }
}
