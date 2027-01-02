import AppKit
import SwiftClashCore
import SwiftUI

struct ProxiesView: View {
    @Bindable var state: AppState
    @FocusState private var isSearchFocused: Bool
    @State private var highlightedNodeKey: String?

    private let gridColumns = [
        GridItem(.adaptive(minimum: 195, maximum: 270), spacing: 10)
    ]

    private let compactColumns = [
        GridItem(.adaptive(minimum: 270, maximum: 520), spacing: 8)
    ]

    private var sortByDelay: Bool { state.settings.sortProxiesByDelay }
    private var hideTimedOut: Bool { state.settings.hideTimedOutProxies }

    private var isFiltering: Bool {
        !state.proxySearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.selectedProxyRegion != nil
    }

    private var visibleBaseGroupNames: [String] {
        state.orderedGroupNames.filter { name in
            if name == "GLOBAL" && state.settings.mode != .global {
                return false
            }
            if state.settings.hideReadOnlyGroups, name != "GLOBAL", state.proxyNodes[name]?.isSelectable == false {
                return false
            }
            return true
        }
    }

    private var allFilteredExpanded: Bool {
        !filteredGroupNames.isEmpty && filteredGroupNames.allSatisfy { state.expandedProxyGroups.contains($0) }
    }

    private var availableRegionCounts: [(region: ProxyRegion, count: Int)] {
        var uniqueNodes = Set<String>()
        var counts: [ProxyRegion: Int] = [:]
        for groupName in visibleBaseGroupNames where groupName != "GLOBAL" {
            for member in state.proxyNodes[groupName]?.all ?? [] {
                guard let node = state.proxyNodes[member], !node.isGroup else { continue }
                guard member != "DIRECT", member != "REJECT" else { continue }
                if state.settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(member) { continue }
                if uniqueNodes.insert(member).inserted {
                    let region = ProxyRegionClassifier.classify(member)
                    counts[region, default: 0] += 1
                }
            }
        }
        return ProxyRegion.allCases.compactMap { region in
            guard let count = counts[region], count > 0 else { return nil }
            return (region, count)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    SCSearchField(
                        placeholder: "搜索节点或策略组（回车切换首个）...",
                        text: $state.proxySearchText,
                        maxWidth: 280,
                        focus: $isSearchFocused,
                        onSubmit: switchToFirstSearchMatch
                    )

                    Spacer(minLength: 6)

                    Picker("视图", selection: Binding(
                        get: { state.settings.proxyViewStyle },
                        set: { state.setProxyViewStyle($0) }
                    )) {
                        Image(systemName: "list.bullet").tag(ProxyViewStyle.compact)
                            .help("紧凑列表视图")
                        Image(systemName: "square.grid.2x2").tag(ProxyViewStyle.grid)
                            .help("卡片网格视图")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 68)
                    .help("切换紧凑列表 / 卡片网格")

                    Button {
                        state.setSortProxiesByDelay(!state.settings.sortProxiesByDelay)
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(sortByDelay ? Color.accentColor : Color.primary)
                    }
                    .controlSize(.small)
                    .help(sortByDelay ? "当前按延迟排序（点击恢复默认顺序）" : "按延迟从低到高排序")

                    Menu {
                        Toggle("按延迟排序", isOn: Binding(
                            get: { state.settings.sortProxiesByDelay },
                            set: { state.setSortProxiesByDelay($0) }
                        ))
                        Toggle("隐藏超时节点", isOn: Binding(
                            get: { state.settings.hideTimedOutProxies },
                            set: { state.setHideTimedOutProxies($0) }
                        ))
                        Toggle("隐藏公告/流量伪节点", isOn: Binding(
                            get: { state.settings.hideInfoNodes },
                            set: { state.setHideInfoNodes($0) }
                        ))
                        Toggle("隐藏只读自动组", isOn: Binding(
                            get: { state.settings.hideReadOnlyGroups },
                            set: { state.setHideReadOnlyGroups($0) }
                        ))
                        Divider()
                        Toggle("自动故障切换（优先同地区）", isOn: Binding(
                            get: { state.settings.autoFailoverEnabled },
                            set: { state.setAutoFailoverEnabled($0) }
                        ))
                        Toggle("切节点自动断开旧连接", isOn: Binding(
                            get: { state.settings.closeConnectionsOnProxySwitch },
                            set: { state.setCloseConnectionsOnProxySwitch($0) }
                        ))
                        Divider()
                        Button("重置筛选与搜索") {
                            state.proxySearchText = ""
                            state.selectedProxyRegion = nil
                            state.setHideTimedOutProxies(false)
                        }
                        .disabled(!isFiltering && !hideTimedOut)
                    } label: {
                        Label(
                            (sortByDelay || hideTimedOut) ? "筛选*" : "筛选",
                            systemImage: (sortByDelay || hideTimedOut)
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle"
                        )
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("排序、隐藏超时与切换策略")

                    if !state.orderedGroupNames.isEmpty {
                        Button {
                            Task { await state.testAllGroupsDelay() }
                        } label: {
                            if state.isTestingAllGroups {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("全部测速", systemImage: "bolt.horizontal.fill")
                            }
                        }
                        .controlSize(.small)
                        .disabled(state.isTestingAllGroups)

                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                if allFilteredExpanded {
                                    state.expandedProxyGroups.removeAll()
                                } else {
                                    state.expandedProxyGroups.formUnion(filteredGroupNames)
                                }
                            }
                        } label: {
                            Image(systemName: allFilteredExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        }
                        .controlSize(.small)
                        .help(allFilteredExpanded ? "全部折叠" : "全部展开")
                    }

                    Button {
                        Task { await state.refreshProxiesAndRules() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("刷新节点列表")
                }

                if state.settings.mode == .direct {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text("当前为直连模式，所有流量直连不经过代理节点")
                            .font(.caption)
                        Spacer()
                        Button("切回规则模式") {
                            Task { await state.switchMode(.rule) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                }

                if availableRegionCounts.count >= 2 || sortByDelay || hideTimedOut {
                    regionFilterBar
                }

                if !favoriteProxyNames.isEmpty || !recentProxyNames.isEmpty {
                    favoritesBar
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if state.orderedGroupNames.isEmpty {
                emptyStateView
            } else {
                ScrollViewReader { proxy in
                    VStack(spacing: 0) {
                        if filteredGroupNames.count >= 3 && !isFiltering {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    Text("分组")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                    ForEach(filteredGroupNames, id: \.self) { gName in
                                        let leaf = ProxyChainResolver.resolveLeafNode(for: gName, in: state.proxyNodes)
                                        let dotColor: Color = {
                                            if let alive = leaf?.alive { return alive ? .green : .red }
                                            return .secondary.opacity(0.45)
                                        }()
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.18)) {
                                                state.expandedProxyGroups.insert(gName)
                                                proxy.scrollTo("group-header::\(gName)", anchor: .top)
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Circle()
                                                    .fill(dotColor)
                                                    .frame(width: 5.5, height: 5.5)
                                                Text(gName)
                                                    .font(.caption2.weight(.medium))
                                                    .lineLimit(1)
                                                if let delay = leaf?.latestDelay, delay > 0 {
                                                    Text("\(delay)ms")
                                                        .font(.system(size: 9, design: .monospaced))
                                                        .foregroundStyle(delay < 200 ? Color.green : (delay < 500 ? Color.orange : Color.red))
                                                }
                                            }
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Capsule().fill(SCTheme.subtleSurface))
                                            .overlay(Capsule().strokeBorder(SCTheme.hairline, lineWidth: 0.6))
                                        }
                                        .buttonStyle(.plain)
                                        .help("当前 → \(leaf?.name ?? gName)（点击跳转）")
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                            }
                            Divider()
                        }

                        if filteredGroupNames.isEmpty {
                            ContentUnavailableView {
                                Label("没有匹配的节点或策略组", systemImage: "magnifyingglass")
                            } description: {
                                Text("当前搜索、地区或「隐藏超时节点」筛选未命中任何结果。")
                            } actions: {
                                Button("重置筛选") {
                                    state.proxySearchText = ""
                                    state.selectedProxyRegion = nil
                                    state.setHideTimedOutProxies(false)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 12) {
                                    ForEach(filteredGroupNames, id: \.self) { groupName in
                                        if let group = state.proxyNodes[groupName] {
                                            groupSection(group, scrollProxy: proxy)
                                                .id("group-header::\(groupName)")
                                        }
                                    }
                                }
                                .padding(14)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            initializeExpansionIfNeeded()
        }
        .onChange(of: state.orderedGroupNames) { _, _ in
            initializeExpansionIfNeeded()
        }
        .onChange(of: state.searchFocusTick) { _, _ in
            if state.selectedTab == .proxies {
                isSearchFocused = true
            }
        }
        .onExitCommand {
            if !state.proxySearchText.isEmpty || state.selectedProxyRegion != nil {
                state.proxySearchText = ""
                state.selectedProxyRegion = nil
            }
        }
    }

    private func switchToFirstSearchMatch() {
        let query = state.proxySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let groupName = primarySelectableGroup,
              let group = state.proxyNodes[groupName] else { return }
        guard let firstMatch = filteredMembers(for: group).first(where: { name in
            if let node = state.proxyNodes[name], node.isGroup && !node.isSelectable {
                return true
            }
            return true
        }) else { return }
        state.proxySearchText = ""
        Task { await state.selectProxy(group: groupName, node: firstMatch) }
    }

    private var primarySelectableGroup: String? {
        visibleBaseGroupNames.first { $0 != "GLOBAL" && (state.proxyNodes[$0]?.isSelectable ?? false) }
    }

    private var favoriteProxyNames: [String] {
        state.settings.favoriteProxies.filter { state.proxyNodes[$0] != nil }
    }

    private var recentProxyNames: [String] {
        let favSet = Set(favoriteProxyNames)
        return state.settings.recentProxies.filter { state.proxyNodes[$0] != nil && !favSet.contains($0) }
    }

    private var favoritesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if !favoriteProxyNames.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                        Text("收藏")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(favoriteProxyNames, id: \.self) { name in
                        quickAccessChip(name: name)
                    }
                }
                if !recentProxyNames.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("最近")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(recentProxyNames, id: \.self) { name in
                        quickAccessChip(name: name)
                    }
                }
            }
        }
    }

    private func quickAccessChip(name: String) -> some View {
        let node = state.proxyNodes[name]
        let isSelected = primarySelectableGroup.flatMap { state.proxyNodes[$0]?.now } == name
        return Button {
            if let group = primarySelectableGroup {
                Task { await state.selectProxy(group: group, node: name) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(ProxyRegionClassifier.displayNameWithFlag(name))
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if let delay = node?.latestDelay, delay > 0 {
                    Text("\(delay)ms")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? Color.accentColor : SCTheme.cardSurface))
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : SCTheme.hairline, lineWidth: 0.7))
            .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .help(primarySelectableGroup.map { "点击在「\($0)」中快速切换到此节点" } ?? name)
    }

    private var regionFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if availableRegionCounts.count >= 2 {
                    regionPill(title: "全部", region: nil, count: nil)
                    ForEach(availableRegionCounts, id: \.region.id) { item in
                        regionPill(
                            title: "\(item.region.flag) \(item.region.displayName)",
                            region: item.region,
                            count: item.count
                        )
                    }
                }
                if sortByDelay {
                    activeOptionChip(title: "按延迟") { state.setSortProxiesByDelay(false) }
                }
                if hideTimedOut {
                    activeOptionChip(title: "隐藏超时") { state.setHideTimedOutProxies(false) }
                }
            }
        }
    }

    private func activeOptionChip(title: String, onClear: @escaping () -> Void) -> some View {
        Button(action: onClear) {
            HStack(spacing: 3) {
                Text(title)
                    .font(.caption2.weight(.medium))
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.orange.opacity(0.16)))
            .foregroundStyle(.orange)
        }
        .buttonStyle(.plain)
        .help("点击取消 \(title)")
    }

    private func regionPill(title: String, region: ProxyRegion?, count: Int?) -> some View {
        let isActive = state.selectedProxyRegion == region
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                state.selectedProxyRegion = (isActive && region != nil) ? nil : region
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(isActive ? Color.accentColor : Color.secondary.opacity(0.11)))
            .foregroundStyle(isActive ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func initializeExpansionIfNeeded() {
        guard !state.hasInitializedProxyExpansion, !state.orderedGroupNames.isEmpty else { return }
        state.hasInitializedProxyExpansion = true
        if let firstSelectable = visibleBaseGroupNames.first(where: { state.proxyNodes[$0]?.isSelectable == true })
            ?? visibleBaseGroupNames.first {
            state.expandedProxyGroups.insert(firstSelectable)
        }
        for name in state.orderedGroupNames where name != "GLOBAL" {
            let count = state.proxyNodes[name]?.all?.count ?? 0
            if count > 0 && count <= 8 {
                state.expandedProxyGroups.insert(name)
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
        let base = visibleBaseGroupNames
        let query = state.proxySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty || state.selectedProxyRegion != nil else { return base }
        return base.filter { groupName in
            guard let group = state.proxyNodes[groupName] else { return false }
            if state.selectedProxyRegion == nil && groupName.lowercased().contains(query) {
                return true
            }
            return !filteredMembers(for: group).isEmpty
        }
    }

    private func groupSection(_ group: MihomoProxyNode, scrollProxy: ScrollViewProxy) -> some View {
        let isTesting = state.isTestingGroup.contains(group.name)
        let members = filteredMembers(for: group)
        let isExpanded = isFiltering || state.expandedProxyGroups.contains(group.name)
        let chain = ProxyChainResolver.resolveSelectionChain(for: group.name, in: state.proxyNodes)
        let leafNode = ProxyChainResolver.resolveLeafNode(for: group.name, in: state.proxyNodes)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if state.expandedProxyGroups.contains(group.name) {
                            state.expandedProxyGroups.remove(group.name)
                        } else {
                            state.expandedProxyGroups.insert(group.name)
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
                        if !group.isSelectable {
                            SCBadgePill(text: "自动 · 只读", color: .orange)
                                .help("此分组由内核自动测速选择，不可手动切换")
                        } else if group.name == primarySelectableGroup && state.settings.autoFailoverEnabled {
                            SCBadgePill(text: "自动容灾", color: .green)
                                .help("当前节点连续无响应时自动切换到同地区最快节点")
                        }
                        let testedMembers = members.filter { name in
                            let n = state.proxyNodes[name]
                            let l = n?.isGroup == true ? ProxyChainResolver.resolveLeafNode(for: name, in: state.proxyNodes) : n
                            return l?.latestDelay != nil || l?.alive == false
                        }
                        if !testedMembers.isEmpty {
                            let aliveCount = testedMembers.filter { name in
                                let n = state.proxyNodes[name]
                                let l = n?.isGroup == true ? ProxyChainResolver.resolveLeafNode(for: name, in: state.proxyNodes) : n
                                return (l?.latestDelay ?? 0) > 0
                            }.count
                            Text("\(aliveCount)/\(members.count) 可用")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        } else {
                            Text("\(members.count) 节点")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        if !chain.isEmpty {
                            Text(chain.joined(separator: " → "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let leafNode, leafNode.name != group.name {
                    if state.isTestingNodes.contains(leafNode.name) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button {
                            Task { await state.testSingleProxyDelay(name: leafNode.name) }
                        } label: {
                            DelayBadge(delay: leafNode.latestDelay, alive: leafNode.alive)
                        }
                        .buttonStyle(.plain)
                        .help("点击立即重测当前节点（\(leafNode.name)）")
                    }
                }

                if group.isSelectable {
                    let activeRegion = ProxyRegionClassifier.classify(leafNode?.name ?? group.now ?? "")
                    Menu {
                        Button {
                            Task { await state.selectFastestProxy(in: group.name, region: nil) }
                        } label: {
                            Label("全局最快", systemImage: "globe")
                        }
                        if activeRegion != .other {
                            Button {
                                Task { await state.selectFastestProxy(in: group.name, region: activeRegion) }
                            } label: {
                                Label("同区最快（\(activeRegion.flag) \(activeRegion.displayName)）", systemImage: "location")
                            }
                        }
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                    } primaryAction: {
                        Task { await state.selectFastestProxy(in: group.name, region: nil) }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("点击选择全局最快；下拉箭头可选同地区最快")
                }

                if let now = group.now {
                    Button {
                        state.expandedProxyGroups.insert(group.name)
                        let targetKey = "\(group.name)::\(now)"
                        highlightedNodeKey = targetKey
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                scrollProxy.scrollTo(targetKey, anchor: .center)
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            if highlightedNodeKey == targetKey {
                                highlightedNodeKey = nil
                            }
                        }
                    } label: {
                        Image(systemName: "scope")
                    }
                    .buttonStyle(.borderless)
                    .help("定位当前选中节点")
                }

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
                if members.isEmpty {
                    Text("当前筛选条件下无匹配节点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(14)
                } else {
                    let isCompact = state.settings.proxyViewStyle == .compact
                    LazyVGrid(columns: isCompact ? compactColumns : gridColumns, spacing: isCompact ? 6 : 10) {
                        ForEach(members, id: \.self) { memberName in
                            let cardKey = "\(group.name)::\(memberName)"
                            let node = state.proxyNodes[memberName]
                            let leaf = node?.isGroup == true
                                ? ProxyChainResolver.resolveLeafNode(for: memberName, in: state.proxyNodes)
                                : node
                            if isCompact {
                                ProxyCompactRow(
                                    name: memberName,
                                    type: node?.type ?? "",
                                    nestedLeafName: (node?.isGroup == true && leaf?.name != memberName) ? leaf?.name : nil,
                                    delay: leaf?.latestDelay,
                                    alive: leaf?.alive,
                                    isSelected: group.now == memberName,
                                    isHighlighted: highlightedNodeKey == cardKey,
                                    isTesting: state.isTestingNodes.contains(memberName),
                                    isFavorite: state.isFavoriteProxy(memberName),
                                    selectable: group.isSelectable,
                                    onSelect: {
                                        Task { await state.selectProxy(group: group.name, node: memberName) }
                                    },
                                    onSelectAndClose: {
                                        Task { await state.selectProxy(group: group.name, node: memberName, forceCloseConnections: true) }
                                    },
                                    onTestDelay: {
                                        Task { await state.testSingleProxyDelay(name: memberName) }
                                    },
                                    onToggleFavorite: {
                                        state.toggleFavoriteProxy(memberName)
                                    }
                                )
                                .id(cardKey)
                            } else {
                                ProxyNodeCard(
                                    name: memberName,
                                    type: node?.type ?? "",
                                    nestedLeafName: (node?.isGroup == true && leaf?.name != memberName) ? leaf?.name : nil,
                                    delay: leaf?.latestDelay,
                                    alive: leaf?.alive,
                                    isSelected: group.now == memberName,
                                    isHighlighted: highlightedNodeKey == cardKey,
                                    isTesting: state.isTestingNodes.contains(memberName),
                                    isFavorite: state.isFavoriteProxy(memberName),
                                    selectable: group.isSelectable,
                                    onSelect: {
                                        Task { await state.selectProxy(group: group.name, node: memberName) }
                                    },
                                    onSelectAndClose: {
                                        Task { await state.selectProxy(group: group.name, node: memberName, forceCloseConnections: true) }
                                    },
                                    onTestDelay: {
                                        Task { await state.testSingleProxyDelay(name: memberName) }
                                    },
                                    onToggleFavorite: {
                                        state.toggleFavoriteProxy(memberName)
                                    }
                                )
                                .id(cardKey)
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: SCTheme.cardRadius)
                .fill(SCTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SCTheme.cardRadius)
                .strokeBorder(SCTheme.hairline, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
    }

    private func filteredMembers(for group: MihomoProxyNode) -> [String] {
        var members = group.all ?? []
        if state.settings.hideInfoNodes {
            members = members.filter { !ProxyNodeClassifier.isInfoNode($0) }
        }
        let query = state.proxySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty && !(state.selectedProxyRegion == nil && group.name.lowercased().contains(query)) {
            members = members.filter { $0.lowercased().contains(query) }
        }
        if let region = state.selectedProxyRegion {
            members = members.filter { member in
                if let node = state.proxyNodes[member], node.isGroup {
                    if let leaf = ProxyChainResolver.resolveLeafNode(for: member, in: state.proxyNodes) {
                        return ProxyRegionClassifier.classify(leaf.name) == region
                    }
                    return false
                }
                return ProxyRegionClassifier.classify(member) == region
            }
        }
        if hideTimedOut {
            members = members.filter { member in
                let node = state.proxyNodes[member]
                let leaf = node?.isGroup == true
                    ? ProxyChainResolver.resolveLeafNode(for: member, in: state.proxyNodes)
                    : node
                return leaf?.alive != false
            }
        }
        if sortByDelay {
            members.sort { a, b in
                let nodeA = state.proxyNodes[a]
                let nodeB = state.proxyNodes[b]
                let leafA = nodeA?.isGroup == true ? ProxyChainResolver.resolveLeafNode(for: a, in: state.proxyNodes) : nodeA
                let leafB = nodeB?.isGroup == true ? ProxyChainResolver.resolveLeafNode(for: b, in: state.proxyNodes) : nodeB
                let da = leafA?.latestDelay ?? Int.max
                let db = leafB?.latestDelay ?? Int.max
                if da != db { return da < db }
                return a < b
            }
        }
        return members
    }
}

private struct ProxyNodeCard: View {
    let name: String
    let type: String
    let nestedLeafName: String?
    let delay: Int?
    let alive: Bool?
    let isSelected: Bool
    let isHighlighted: Bool
    let isTesting: Bool
    let isFavorite: Bool
    let selectable: Bool
    let onSelect: () -> Void
    let onSelectAndClose: () -> Void
    let onTestDelay: () -> Void
    let onToggleFavorite: () -> Void

    @State private var isHovered = false

    private var canTestDelay: Bool {
        name != "DIRECT" && name != "REJECT"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if selectable { onSelect() }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Text(ProxyRegionClassifier.displayNameWithFlag(name))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .font(.caption)
                        }
                        Spacer(minLength: 0)
                    }

                    if let nestedLeafName {
                        Text("→ \(nestedLeafName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(type)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canTestDelay && (isFavorite || isHovered) {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.caption2)
                        .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isFavorite ? "取消收藏" : "收藏此节点")
            }

            if isTesting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(minWidth: 36, alignment: .trailing)
            } else if canTestDelay {
                Button(action: onTestDelay) {
                    if delay != nil || alive == false {
                        DelayBadge(delay: delay, alive: alive)
                    } else if isHovered {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else {
                        Text("测速")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .frame(minWidth: 36, alignment: .trailing)
                .contentShape(Rectangle())
                .help("单独测速此节点")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: SCTheme.innerRadius)
                .fill(backgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SCTheme.innerRadius)
                .strokeBorder(borderColor, lineWidth: isHighlighted ? 2.0 : 0.9)
        )
        .opacity((selectable || isSelected) ? 1.0 : 0.78)
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if selectable {
                Button("切换到此节点", action: onSelect)
                Button("切换并断开该组旧连接", action: onSelectAndClose)
            }
            if canTestDelay {
                Button(isFavorite ? "取消收藏" : "收藏节点", action: onToggleFavorite)
                Button("单独测速", action: onTestDelay)
            }
            Divider()
            Button("复制节点名称") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }

    private var backgroundColor: Color {
        if isHighlighted {
            return Color.accentColor.opacity(0.24)
        }
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.19 : 0.14)
        }
        return isHovered ? SCTheme.elevatedSurface : SCTheme.subtleSurface
    }

    private var borderColor: Color {
        if isHighlighted {
            return Color.accentColor
        }
        if isSelected {
            return Color.accentColor.opacity(0.55)
        }
        return isHovered ? Color.secondary.opacity(0.28) : SCTheme.hairline
    }
}

private struct ProxyCompactRow: View {
    let name: String
    let type: String
    let nestedLeafName: String?
    let delay: Int?
    let alive: Bool?
    let isSelected: Bool
    let isHighlighted: Bool
    let isTesting: Bool
    let isFavorite: Bool
    let selectable: Bool
    let onSelect: () -> Void
    let onSelectAndClose: () -> Void
    let onTestDelay: () -> Void
    let onToggleFavorite: () -> Void

    @State private var isHovered = false

    private var canTestDelay: Bool {
        name != "DIRECT" && name != "REJECT"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if selectable { onSelect() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(selectable ? 0.35 : 0.18))
                    Text(ProxyRegionClassifier.displayNameWithFlag(name))
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let nestedLeafName {
                        Text("→ \(nestedLeafName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if !type.isEmpty && type.lowercased() != "selector" {
                        Text(type)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canTestDelay && (isFavorite || isHovered) {
                Button(action: onToggleFavorite) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.caption2)
                        .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isFavorite ? "取消收藏" : "收藏此节点")
            }

            if isTesting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(minWidth: 42, alignment: .trailing)
            } else if canTestDelay {
                Button(action: onTestDelay) {
                    if delay != nil || alive == false {
                        DelayBadge(delay: delay, alive: alive)
                    } else if isHovered {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    } else {
                        Text("—")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .frame(minWidth: 42, alignment: .trailing)
                .contentShape(Rectangle())
                .help("单独测速此节点")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: SCTheme.controlRadius)
                .fill(isHighlighted ? Color.accentColor.opacity(0.24) : (isSelected ? Color.accentColor.opacity(isHovered ? 0.18 : 0.12) : (isHovered ? SCTheme.elevatedSurface : SCTheme.subtleSurface)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: SCTheme.controlRadius)
                .strokeBorder(isHighlighted ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.5) : (isHovered ? Color.secondary.opacity(0.26) : SCTheme.hairline)), lineWidth: isHighlighted ? 1.8 : 0.75)
        )
        .opacity((selectable || isSelected) ? 1.0 : 0.78)
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            if selectable {
                Button("切换到此节点", action: onSelect)
                Button("切换并断开该组旧连接", action: onSelectAndClose)
            }
            if canTestDelay {
                Button(isFavorite ? "取消收藏" : "收藏节点", action: onToggleFavorite)
                Button("单独测速", action: onTestDelay)
            }
            Divider()
            Button("复制节点名称") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
        }
    }
}
