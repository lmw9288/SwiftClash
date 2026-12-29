import AppKit
import SwiftClashCore
import SwiftUI

struct PopoverView: View {
    @Bindable var state: AppState
    let openDashboard: (DashboardTab?) -> Void
    let quitApp: () -> Void

    @State private var expandedGroups: Set<String> = []
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            ScrollView {
                VStack(spacing: 10) {
                    if let error = state.errorBanner {
                        errorBannerView(error)
                    } else if state.coreStatus.isRunning && !state.settings.systemProxyEnabled && !state.settings.tunEnabled {
                        proxyNotEnabledBanner
                    }

                    modePickerSection
                    quickToggleCards
                    compactStatusStrip
                    if !favoriteEntries.isEmpty {
                        popoverFavoritesBar
                    }
                    popoverSearchBar
                    proxyGroupsSection
                }
                .padding(12)
            }

            if let toast = state.toastMessage {
                Text(toast)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.92)))
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }

            Divider()
            footerSection
        }
        .frame(width: 400, height: 600)
        .onAppear {
            if expandedGroups.isEmpty, let first = state.orderedGroupNames.first {
                expandedGroups.insert(first)
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 9) {
            AppBrandIconView(size: 26)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text("SwiftClash")
                        .font(.headline)
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                }
                Text(state.coreStatus.displayText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.coreStatus.isRunning {
                VStack(alignment: .trailing, spacing: 1) {
                    Text("↑ \(ByteFormatter.formatRate(state.traffic.up))")
                    Text("↓ \(ByteFormatter.formatRate(state.traffic.down))")
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
            }

            Button {
                openDashboard(.proxies)
            } label: {
                Image(systemName: "macwindow")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("打开主窗口")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch state.coreStatus {
        case .running: return .green
        case .starting: return .orange
        case .error, .missingBinary: return .red
        case .stopped: return .gray
        }
    }

    // MARK: - Error Banner

    private func errorBannerView(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
            Text(message)
                .font(.caption2)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                state.errorBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.12)))
    }

    private var proxyNotEnabledBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.blue)
                .font(.caption)
            Text("端口 \(state.settings.mixedPort) 已就绪，尚未开启代理")
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("开启") {
                Task { await state.toggleSystemProxy() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.blue.opacity(0.12)))
    }

    // MARK: - Mode Picker

    private var modePickerSection: some View {
        Picker("模式", selection: Binding(
            get: { state.settings.mode },
            set: { newMode in Task { await state.switchMode(newMode) } }
        )) {
            ForEach(ProxyMode.allCases) { mode in
                Label(mode.displayName, systemImage: mode.systemImage).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    // MARK: - Quick Toggle Cards

    private var quickToggleCards: some View {
        HStack(spacing: 10) {
            toggleCard(
                title: "系统代理",
                subtitle: state.isBusyProxy ? "切换中..." : "端口 \(state.settings.mixedPort)",
                icon: "network",
                isOn: state.settings.systemProxyEnabled,
                accent: .blue
            ) {
                guard !state.isBusyProxy else { return }
                Task { await state.toggleSystemProxy() }
            }

            toggleCard(
                title: "TUN 模式",
                subtitle: state.isManagingHelper ? "授权中..." : (state.settings.tunEnabled ? state.settings.tunStack.rawValue : "接管全局流量"),
                icon: "shield.lefthalf.filled",
                isOn: state.settings.tunEnabled,
                accent: .purple
            ) {
                guard !state.isManagingHelper else { return }
                Task { await state.toggleTun() }
            }
            .disabled(state.isManagingHelper)
        }
    }

    private func toggleCard(
        title: String,
        subtitle: String,
        icon: String,
        isOn: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isOn ? .white : accent)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(isOn ? accent : accent.opacity(0.14)))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isOn ? accent.opacity(0.15) : Color.secondary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isOn ? accent.opacity(0.45) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Compact Subscription & Exit IP Strip

    private var compactStatusStrip: some View {
        HStack(spacing: 8) {
            if state.profiles.isEmpty {
                Button("添加订阅...") { openDashboard(.profiles) }
                    .font(.caption)
                    .buttonStyle(.link)
            } else {
                Menu {
                    ForEach(state.profiles) { profile in
                        Button {
                            Task { await state.switchProfile(profile) }
                        } label: {
                            if profile.id == state.activeProfile?.id {
                                Label(profile.name, systemImage: "checkmark")
                            } else {
                                Text(profile.name)
                            }
                        }
                    }
                    Divider()
                    Button("管理订阅...") {
                        openDashboard(.profiles)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(state.activeProfile?.name ?? "订阅")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        if let info = state.activeProfile?.subscriptionInfo, info.total > 0 {
                            let pct = Int((1.0 - info.usageRatio) * 100)
                            Text("余\(pct)%")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(pct < 15 ? .red : .secondary)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
            }

            Spacer(minLength: 4)

            if let info = state.exitIP {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(info.ip, forType: .string)
                    state.showToast("已复制出口 IP: \(info.ip)")
                } label: {
                    Text("\(info.flagEmoji) \(info.ip)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("点击复制出口 IP（\(info.location)）")
            }

            Button {
                Task { await state.checkExitIP() }
            } label: {
                if state.isCheckingExitIP {
                    ProgressView().controlSize(.mini)
                } else if state.exitIP == nil {
                    Text("查 IP")
                        .font(.caption2)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(state.isCheckingExitIP || !state.coreStatus.isRunning)
            .help("查询当前代理出口 IP")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }

    private var primarySelectableGroup: String? {
        state.orderedGroupNames.first { $0 != "GLOBAL" && (state.proxyNodes[$0]?.isSelectable ?? false) }
    }

    private var favoriteEntries: [String] {
        state.settings.favoriteProxies.filter { state.proxyNodes[$0] != nil }
    }

    private var popoverFavoritesBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.yellow)
                ForEach(favoriteEntries, id: \.self) { name in
                    let node = state.proxyNodes[name]
                    let isSelected = primarySelectableGroup.flatMap { state.proxyNodes[$0]?.now } == name
                    let region = ProxyRegionClassifier.classify(name)
                    Button {
                        if let group = primarySelectableGroup {
                            Task { await state.selectProxy(group: group, node: name) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(region.flag) \(name)")
                                .font(.caption2.weight(isSelected ? .semibold : .regular))
                                .lineLimit(1)
                            if let delay = node?.latestDelay, delay > 0 {
                                Text("\(delay)ms")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(isSelected ? Color.accentColor : SCTheme.subtleSurface))
                        .overlay(Capsule().strokeBorder(isSelected ? Color.clear : SCTheme.hairline, lineWidth: 0.6))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var popoverSearchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("搜索策略组或节点...", text: $searchText)
                .textFieldStyle(.plain)
                .font(.caption)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.09)))
    }

    // MARK: - Active Profile Card

    private var activeProfileCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                    .foregroundStyle(.secondary)
                    .font(.caption)

                if state.profiles.isEmpty {
                    Text("尚未导入订阅")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("去添加") {
                        openDashboard(.profiles)
                    }
                    .font(.caption)
                    .buttonStyle(.link)
                } else {
                    Menu {
                        ForEach(state.profiles) { profile in
                            Button {
                                Task { await state.switchProfile(profile) }
                            } label: {
                                if profile.id == state.activeProfile?.id {
                                    Label(profile.name, systemImage: "checkmark")
                                } else {
                                    Text(profile.name)
                                }
                            }
                        }
                        Divider()
                        Button("管理订阅...") {
                            openDashboard(.profiles)
                        }
                    } label: {
                        Text(state.activeProfile?.name ?? "选择订阅")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)

                    Spacer()

                    if let profile = state.activeProfile, profile.isRemote {
                        Button {
                            Task { await state.refreshProfile(profile) }
                        } label: {
                            if state.isRefreshingProfile {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.caption)
                            }
                        }
                        .buttonStyle(.borderless)
                        .help("刷新当前订阅")
                    }
                }
            }

            if let info = state.activeProfile?.subscriptionInfo, info.total > 0 {
                VStack(spacing: 3) {
                    ProgressView(value: info.usageRatio)
                        .tint(info.usageRatio > 0.85 ? .red : .accentColor)
                    HStack {
                        Text("已用 \(ByteFormatter.formatBytes(info.used)) / \(ByteFormatter.formatBytes(info.total))")
                        Spacer()
                        if let expireDate = info.expireDate {
                            Text("到期 \(expireDate.formatted(date: .numeric, time: .omitted))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }

    // MARK: - Proxy Groups

    private var proxyGroupsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.coreStatus == .missingBinary {
                VStack(spacing: 8) {
                    Image(systemName: "shippingbox")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("尚未找到 mihomo 内核")
                        .font(.subheadline.weight(.medium))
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
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else if state.orderedGroupNames.isEmpty {
                Text("暂无策略组，请先导入订阅或启动内核")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let baseGroups = state.orderedGroupNames.filter { name in
                    !(name == "GLOBAL" && state.settings.mode != .global)
                }
                let visibleGroups = baseGroups.filter { groupName in
                    guard !query.isEmpty else { return true }
                    if groupName.lowercased().contains(query) { return true }
                    return (state.proxyNodes[groupName]?.all ?? []).contains { $0.lowercased().contains(query) }
                }
                if visibleGroups.isEmpty {
                    Text("没有匹配的节点或策略组")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                } else {
                    ForEach(visibleGroups, id: \.self) { groupName in
                        if let group = state.proxyNodes[groupName] {
                            popoverGroupCard(group, query: query)
                        }
                    }
                }
            }
        }
    }

    private func popoverGroupCard(_ group: MihomoProxyNode, query: String) -> some View {
        let isSearching = !query.isEmpty
        let isExpanded = isSearching || expandedGroups.contains(group.name)
        let isTesting = state.isTestingGroup.contains(group.name)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if isExpanded {
                        expandedGroups.remove(group.name)
                    } else {
                        expandedGroups.insert(group.name)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(group.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        let chain = ProxyChainResolver.resolveSelectionChain(for: group.name, in: state.proxyNodes)
                        if !chain.isEmpty {
                            Text(chain.joined(separator: " → "))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: 150, alignment: .trailing)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    Task { await state.testGroupDelay(group: group.name) }
                } label: {
                    if isTesting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "bolt.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                .buttonStyle(.borderless)
                .help("测速")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if isExpanded, let allChildren = group.all, !allChildren.isEmpty {
                let visibleChildren = state.settings.hideInfoNodes
                    ? allChildren.filter { !ProxyNodeClassifier.isInfoNode($0) }
                    : allChildren
                let children = (!query.isEmpty && !group.name.lowercased().contains(query))
                    ? visibleChildren.filter { $0.lowercased().contains(query) }
                    : visibleChildren
                Divider().padding(.horizontal, 8)
                LazyVStack(spacing: 2) {
                    ForEach(children, id: \.self) { childName in
                        let isSelected = group.now == childName
                        let childNode = state.proxyNodes[childName]
                        let isNodeTesting = state.isTestingNodes.contains(childName)
                        let leaf = childNode?.isGroup == true
                            ? ProxyChainResolver.resolveLeafNode(for: childName, in: state.proxyNodes)
                            : childNode
                        HStack(spacing: 6) {
                            Button {
                                guard group.isSelectable else { return }
                                Task { await state.selectProxy(group: group.name, node: childName) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.caption)
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.4))
                                    Text("\(ProxyRegionClassifier.classify(childName).flag) \(childName)")
                                        .font(.caption)
                                        .lineLimit(1)
                                    if state.isFavoriteProxy(childName) {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(.yellow)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isNodeTesting {
                                ProgressView().controlSize(.mini)
                            } else if childName != "DIRECT", childName != "REJECT" {
                                Button {
                                    Task { await state.testSingleProxyDelay(name: childName) }
                                } label: {
                                    if leaf?.latestDelay != nil || leaf?.alive == false {
                                        DelayBadge(delay: leaf?.latestDelay, alive: leaf?.alive)
                                    } else {
                                        Image(systemName: "bolt.fill")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("单独测速此节点")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
                        )
                    }
                }
                .padding(4)
            }
        }
        .background(RoundedRectangle(cornerRadius: SCTheme.innerRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.innerRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.7))
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 8) {
            Button {
                state.copyTerminalProxyCommand()
            } label: {
                Label("终端代理", systemImage: "terminal")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Menu {
                Button("重启内核") {
                    Task { await state.restartCore() }
                }
                Button("重启应用") {
                    state.relaunchApp()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20)
            .help("重启内核或应用")

            Button {
                openDashboard(.settings)
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("设置")

            Button(action: quitApp) {
                Image(systemName: "power")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("退出 SwiftClash")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct DelayBadge: View {
    let delay: Int?
    let alive: Bool?

    var body: some View {
        if let delay, delay > 0 {
            Text("\(delay) ms")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(color(for: delay))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(color(for: delay).opacity(0.12)))
        } else if alive == false {
            Text("超时")
                .font(.system(size: 10))
                .foregroundStyle(.red)
        }
    }

    private func color(for ms: Int) -> Color {
        if ms < 200 { return .green }
        if ms < 500 { return .orange }
        return .red
    }
}
