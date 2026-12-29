import SwiftClashCore
import SwiftUI

struct ProxiesView: View {
    @Bindable var state: AppState
    @State private var searchText = ""
    @State private var sortByDelay = false
    @State private var expandedGroups: Set<String> = []
    @State private var initializedExpansion = false

    private let columns = [
        GridItem(.adaptive(minimum: 185, maximum: 260), spacing: 10)
    ]

    private var allFilteredExpanded: Bool {
        !filteredGroupNames.isEmpty && filteredGroupNames.allSatisfy { expandedGroups.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("搜索节点或策略组...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)

                Toggle("按延迟排序", isOn: $sortByDelay)
                    .toggleStyle(.checkbox)

                Spacer()

                if !state.orderedGroupNames.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if allFilteredExpanded {
                                expandedGroups.removeAll()
                            } else {
                                expandedGroups.formUnion(filteredGroupNames)
                            }
                        }
                    } label: {
                        Label(
                            allFilteredExpanded ? "全部折叠" : "全部展开",
                            systemImage: allFilteredExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                        )
                    }
                    .controlSize(.small)
                }

                Button {
                    Task { await state.refreshProxiesAndRules() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
            }
            .padding(14)

            Divider()

            if state.orderedGroupNames.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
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
        .onAppear {
            initializeExpansionIfNeeded()
        }
        .onChange(of: state.orderedGroupNames) { _, _ in
            initializeExpansionIfNeeded()
        }
    }

    private func initializeExpansionIfNeeded() {
        guard !initializedExpansion, !state.orderedGroupNames.isEmpty else { return }
        initializedExpansion = true
        if let first = state.orderedGroupNames.first {
            expandedGroups.insert(first)
        }
        for name in state.orderedGroupNames where name != "GLOBAL" {
            let count = state.proxyNodes[name]?.all?.count ?? 0
            if count > 0 && count <= 8 {
                expandedGroups.insert(name)
            }
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        switch state.coreStatus {
        case .missingBinary:
            ContentUnavailableView {
                Label("尚未找到 mihomo 内核", systemImage: "shippingbox")
            } description: {
                Text("订阅已保存，安装或指定 mihomo 内核后即可加载节点。")
            } actions: {
                HStack(spacing: 10) {
                    Button {
                        Task { await state.installMihomoFromGitHub() }
                    } label: {
                        if state.isDownloadingCore {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("一键下载最新 mihomo")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isDownloadingCore)

                    Button("打开设置") {
                        state.selectedTab = .settings
                    }
                }
            }
        case .starting:
            VStack(spacing: 12) {
                ProgressView()
                Text("正在启动内核并加载节点...")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .running:
            ContentUnavailableView(
                "暂无策略组",
                systemImage: "globe.slash",
                description: Text("请先在「订阅」中添加或刷新 Clash 配置。")
            )
        case .stopped, .error:
            ContentUnavailableView {
                Label("内核未运行", systemImage: "exclamationmark.triangle")
            } description: {
                Text(state.coreStatus.displayText)
            } actions: {
                Button("重新启动内核") {
                    Task { await state.restartCore() }
                }
                .buttonStyle(.borderedProminent)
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
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isExpanded = isSearching || expandedGroups.contains(group.name)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if expandedGroups.contains(group.name) {
                            expandedGroups.remove(group.name)
                        } else {
                            expandedGroups.insert(group.name)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        Text(group.name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(group.type)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                        Text("\(members.count) 节点")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        if let now = group.now {
                            Text("当前: \(now)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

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
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if isExpanded {
                Divider().padding(.horizontal, 12)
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
                .padding(12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.secondary.opacity(0.05))
        )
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
