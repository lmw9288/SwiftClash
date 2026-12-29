import SwiftClashCore
import SwiftUI

struct ProxiesView: View {
    @Bindable var state: AppState
    @State private var searchText = ""
    @State private var sortByDelay = false

    private let columns = [
        GridItem(.adaptive(minimum: 185, maximum: 260), spacing: 10)
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("搜索节点或策略组...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)

                Toggle("按延迟排序", isOn: $sortByDelay)
                    .toggleStyle(.checkbox)

                Spacer()

                Button {
                    Task { await state.refreshProxiesAndRules() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .padding(14)

            Divider()

            if state.orderedGroupNames.isEmpty {
                ContentUnavailableView(
                    "暂无可用节点",
                    systemImage: "globe.slash",
                    description: Text(state.coreStatus == .missingBinary
                        ? "请先在「设置」中下载或选择 mihomo 内核。"
                        : "请先在「订阅」中添加 Clash 配置并启动内核。")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(filteredGroupNames, id: \.self) { groupName in
                            if let group = state.proxyNodes[groupName] {
                                groupSection(group)
                            }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private var filteredGroupNames: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return state.orderedGroupNames }
        return state.orderedGroupNames.filter { groupName in
            if groupName.lowercased().contains(query) { return true }
            let members = state.proxyNodes[groupName]?.all ?? []
            return members.contains { $0.lowercased().contains(query) }
        }
    }

    private func groupSection(_ group: MihomoProxyNode) -> some View {
        let isTesting = state.isTestingGroup.contains(group.name)
        let members = filteredMembers(for: group)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(group.name)
                    .font(.title3.weight(.semibold))
                Text(group.type)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                if let now = group.now {
                    Text("当前: \(now)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await state.testGroupDelay(group: group.name) }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("测速", systemImage: "bolt.fill")
                    }
                }
                .controlSize(.small)
                .disabled(isTesting)
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(members, id: \.self) { memberName in
                    let node = state.proxyNodes[memberName]
                    let isSelected = group.now == memberName
                    nodeCard(
                        name: memberName,
                        type: node?.type ?? "",
                        delay: node?.latestDelay,
                        alive: node?.alive,
                        isSelected: isSelected,
                        selectable: group.isSelectable
                    ) {
                        Task { await state.selectProxy(group: group.name, node: memberName) }
                    }
                }
            }
        }
    }

    private func filteredMembers(for group: MihomoProxyNode) -> [String] {
        var members = group.all ?? []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty && !group.name.lowercased().contains(query) {
            members = members.filter { $0.lowercased().contains(query) }
        }
        if sortByDelay {
            members.sort { a, b in
                let da = state.proxyNodes[a]?.latestDelay ?? Int.max
                let db = state.proxyNodes[b]?.latestDelay ?? Int.max
                if da != db { return da < db }
                return a < b
            }
        }
        return members
    }

    private func nodeCard(
        name: String,
        type: String,
        delay: Int?,
        alive: Bool?,
        isSelected: Bool,
        selectable: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        Button {
            if selectable { onTap() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .font(.caption)
                    }
                }

                HStack {
                    Text(type)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    DelayBadge(delay: delay, alive: alive)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1.2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
