import AppKit
import SwiftClashCore
import SwiftUI

private enum ConnectionRouteFilter: String, CaseIterable, Identifiable {
    case all
    case proxy
    case direct

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .proxy: return "代理"
        case .direct: return "直连"
        }
    }
}

private enum ConnectionSortMode: String, CaseIterable, Identifiable {
    case newest
    case traffic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newest: return "最新"
        case .traffic: return "流量"
        }
    }
}

struct ConnectionsView: View {
    @Bindable var state: AppState
    @FocusState private var isSearchFocused: Bool
    @State private var selectedConnectionId: String?
    @State private var inspectedConnection: MihomoConnection?

    private var routeFilter: ConnectionRouteFilter {
        ConnectionRouteFilter(rawValue: state.connectionRouteFilterRaw) ?? .all
    }

    private var sortMode: ConnectionSortMode {
        ConnectionSortMode(rawValue: state.connectionSortModeRaw) ?? .newest
    }

    private var availableTargets: [String] {
        var targets = state.orderedGroupNames.filter { $0 != "GLOBAL" }
        for builtin in ["DIRECT", "REJECT"] where !targets.contains(builtin) {
            targets.append(builtin)
        }
        return targets
    }

    private var filteredConnections: [MihomoConnection] {
        let query = state.connectionSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list = state.connections.filter { conn in
            switch routeFilter {
            case .all:
                break
            case .proxy:
                if conn.chains.contains("DIRECT") || conn.chains.contains("REJECT") { return false }
            case .direct:
                if !conn.chains.contains("DIRECT") { return false }
            }

            if query.isEmpty { return true }
            return conn.displayHost.lowercased().contains(query)
                || conn.displayProcess.lowercased().contains(query)
                || conn.rule.lowercased().contains(query)
                || conn.rulePayload.lowercased().contains(query)
                || conn.chainSummary.lowercased().contains(query)
        }

        if sortMode == .traffic {
            list.sort { a, b in
                let ta = a.upload + a.download
                let tb = b.upload + b.download
                if ta != tb { return ta > tb }
                if a.start != b.start { return a.start > b.start }
                return a.id < b.id
            }
        } else {
            list.sort { a, b in
                if a.start != b.start { return a.start > b.start }
                return a.id < b.id
            }
        }
        return list
    }

    private var isInspectedConnectionAlive: Bool {
        guard let inspectedConnection else { return false }
        return state.connections.contains(where: { $0.id == inspectedConnection.id })
    }

    private var selectedConnection: MihomoConnection? {
        guard let selectedConnectionId else { return nil }
        return filteredConnections.first(where: { $0.id == selectedConnectionId })
    }

    private var primarySelectableGroup: String? {
        state.orderedGroupNames.first { $0 != "GLOBAL" && (state.proxyNodes[$0]?.isSelectable ?? false) }
    }

    private var filteredProcessGroups: [ProcessConnectionGroup] {
        ConnectionAggregator.groupByProcess(filteredConnections)
    }

    private var liveConnectionStats: (proxyCount: Int, directCount: Int, upload: Int64, download: Int64) {
        var proxy = 0
        var direct = 0
        var up: Int64 = 0
        var down: Int64 = 0
        for conn in filteredConnections {
            if conn.chains.contains("DIRECT") {
                direct += 1
            } else if !conn.chains.contains("REJECT") {
                proxy += 1
            }
            up += conn.upload
            down += conn.download
        }
        return (proxy, direct, up, down)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SCSearchField(
                    placeholder: "搜索域名 / 进程 / 规则...",
                    text: $state.connectionSearchText,
                    maxWidth: 200,
                    focus: $isSearchFocused
                )

                Picker("视图", selection: $state.connectionViewModeRaw) {
                    Text("明细").tag("detail")
                    Text("按应用").tag("byApp")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 104)

                Picker("筛选", selection: Binding(
                    get: { routeFilter },
                    set: { state.connectionRouteFilterRaw = $0.rawValue }
                )) {
                    ForEach(ConnectionRouteFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 128)

                Picker("排序", selection: Binding(
                    get: { sortMode },
                    set: { state.connectionSortModeRaw = $0.rawValue }
                )) {
                    ForEach(ConnectionSortMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 72)

                Spacer(minLength: 4)

                Button {
                    Task { await state.runNetworkDiagnostics() }
                } label: {
                    Image(systemName: "stethoscope")
                }
                .controlSize(.small)
                .help("一键网络诊断")

                Button {
                    state.isConnectionsPaused.toggle()
                } label: {
                    Image(systemName: state.isConnectionsPaused ? "play.fill" : "pause.fill")
                }
                .controlSize(.small)
                .help(state.isConnectionsPaused ? "继续刷新连接列表" : "暂停刷新连接列表")

                Button(role: .destructive) {
                    Task { await state.closeAllConnections() }
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .controlSize(.small)
                .disabled(state.connections.isEmpty)
                .help("断开全部活跃连接")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            // Live summary strip
            HStack(spacing: 12) {
                let stats = liveConnectionStats
                Text("活跃 \(filteredConnections.count) 条")
                    .fontWeight(.medium)
                Text("代理 \(stats.proxyCount)")
                    .foregroundStyle(Color.accentColor)
                Text("直连 \(stats.directCount)")
                    .foregroundStyle(.green)
                Spacer()
                Text("↑ \(ByteFormatter.formatBytes(stats.upload))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("↓ \(ByteFormatter.formatBytes(stats.download))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .font(.caption2)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(SCTheme.subtleSurface.opacity(0.6))

            Divider()

            if filteredConnections.isEmpty {
                ContentUnavailableView(
                    "暂无匹配连接",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("产生网络请求后，右键任意连接即可一键指定策略组或直连。")
                )
            } else if state.connectionViewModeRaw == "byApp" {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredProcessGroups) { group in
                            processGroupCard(group)
                        }
                    }
                    .padding(14)
                }
            } else {
                Table(filteredConnections, selection: $selectedConnectionId) {
                    TableColumn("目标主机") { conn in
                        Text(conn.displayHost)
                            .lineLimit(1)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 180, ideal: 240)

                    TableColumn("进程") { conn in
                        Text(conn.displayProcess)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 80, ideal: 110)

                    TableColumn("规则") { conn in
                        Text(conn.rulePayload.isEmpty ? conn.rule : "\(conn.rule)(\(conn.rulePayload))")
                            .lineLimit(1)
                            .font(.caption)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 110, ideal: 160)

                    TableColumn("代理链") { conn in
                        SCBadgePill(
                            text: conn.chainSummary,
                            color: chainBadgeColor(conn.chains)
                        )
                        .lineLimit(1)
                        .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 120, ideal: 180)

                    TableColumn("上传") { conn in
                        Text(ByteFormatter.formatBytes(conn.upload))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(75)

                    TableColumn("下载") { conn in
                        Text(ByteFormatter.formatBytes(conn.download))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(75)

                    TableColumn("操作") { conn in
                        Button {
                            Task { await state.closeConnection(id: conn.id) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("断开此连接")
                    }
                    .width(44)
                }
            }

            if state.connectionViewModeRaw == "detail", let conn = inspectedConnection {
                Divider()
                connectionInspector(conn, isAlive: isInspectedConnectionAlive)
            }

            Divider()
            HStack(spacing: 12) {
                Text("活跃连接: \(filteredConnections.count)")
                Text("总上传: \(ByteFormatter.formatBytes(state.totalUpload))")
                Text("总下载: \(ByteFormatter.formatBytes(state.totalDownload))")
                if state.isConnectionsPaused {
                    Text("已暂停刷新")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
                Spacer()
                Text("右键任意行可按域名或进程快速加规则")
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .onChange(of: state.searchFocusTick) { _, _ in
            if state.selectedTab == .connections {
                isSearchFocused = true
            }
        }
        .onChange(of: selectedConnectionId) { _, newId in
            if let newId, let match = state.connections.first(where: { $0.id == newId }) {
                inspectedConnection = match
            }
        }
        .onChange(of: state.connections) { _, newList in
            if let currentId = inspectedConnection?.id,
               let updated = newList.first(where: { $0.id == currentId }) {
                inspectedConnection = updated
            }
        }
    }

    private func connectionInspector(_ conn: MihomoConnection, isAlive: Bool) -> some View {
        let host = conn.displayHost
        let proc = conn.displayProcess
        let net = (conn.metadata.network ?? "TCP").uppercased()
        let src = [conn.metadata.sourceIP, conn.metadata.sourcePort].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":")
        let dst = [conn.metadata.destinationIP, conn.metadata.destinationPort].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":")
        let routeRule = conn.rulePayload.isEmpty ? conn.rule : "\(conn.rule)(\(conn.rulePayload))"
        let procPath = (conn.metadata.processPath?.isEmpty == false) ? conn.metadata.processPath! : proc

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SCBadgePill(text: net, color: .secondary)
                Text(host)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .textSelection(.enabled)
                SCBadgePill(text: conn.chainSummary, color: chainBadgeColor(conn.chains))
                    .lineLimit(1)
                if !isAlive {
                    SCBadgePill(text: "已关闭", color: .orange)
                }
                Spacer()
                Button {
                    selectedConnectionId = nil
                    inspectedConnection = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help("关闭详情栏")
            }

            HStack(spacing: 12) {
                if !src.isEmpty || !dst.isEmpty {
                    Text("\(src.isEmpty ? "-" : src) → \(dst.isEmpty ? "-" : dst)")
                }
                Text("规则: \(routeRule)")
                Text("进程: \(procPath)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)

            HStack(spacing: 6) {
                if host != "-" {
                    Button("域名直连") {
                        Task { await state.addQuickRuleFromConnection(host: host, target: "DIRECT", type: .domainSuffix) }
                    }
                    if let group = primarySelectableGroup {
                        Button("域名走 \(group)") {
                            Task { await state.addQuickRuleFromConnection(host: host, target: group, type: .domainSuffix) }
                        }
                    }
                }
                if proc != "-" {
                    Button("进程直连") {
                        Task { await state.addQuickRuleFromConnection(host: proc, target: "DIRECT", type: .processName) }
                    }
                    if let group = primarySelectableGroup {
                        Button("进程走 \(group)") {
                            Task { await state.addQuickRuleFromConnection(host: proc, target: group, type: .processName) }
                        }
                    }
                }
                Spacer()
                Button("规则诊断") {
                    state.diagnoseInRuleTester(host: host, process: proc)
                }
                Button("断开", role: .destructive) {
                    Task {
                        await state.closeConnection(id: conn.id)
                        selectedConnectionId = nil
                        inspectedConnection = nil
                    }
                }
                .disabled(!isAlive)
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(SCTheme.subtleSurface)
    }

    private func chainBadgeColor(_ chains: [String]) -> Color {
        if chains.contains("REJECT") { return .red }
        if chains.contains("DIRECT") { return .green }
        return .accentColor
    }

    private func processGroupCard(_ group: ProcessConnectionGroup) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Button {
                    state.connectionSearchText = group.process
                    state.connectionViewModeRaw = "detail"
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "app.dashed")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(group.process)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        SCBadgePill(text: "\(group.connectionCount) 连接")
                    }
                }
                .buttonStyle(.plain)
                .help("点击查看「\(group.process)」的连接明细")

                Spacer()

                HStack(spacing: 10) {
                    Text("↑ \(ByteFormatter.formatBytes(group.totalUpload))")
                        .foregroundStyle(SCTheme.uploadColor)
                    Text("↓ \(ByteFormatter.formatBytes(group.totalDownload))")
                        .foregroundStyle(SCTheme.downloadColor)
                }
                .font(.system(size: 11, design: .monospaced))

                if group.process != "-" {
                    Menu("分流此应用") {
                        ForEach(availableTargets, id: \.self) { target in
                            Button(target) {
                                Task { await state.addQuickRuleFromConnection(host: group.process, target: target, type: .processName) }
                            }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }

                Button("查看明细") {
                    state.connectionSearchText = group.process
                    state.connectionViewModeRaw = "detail"
                }
                .controlSize(.small)

                Button("断开全部", role: .destructive) {
                    let ids = group.connectionIds
                    Task {
                        for id in ids {
                            await state.closeConnection(id: id)
                        }
                        state.showToast("已断开 \(group.process) 的 \(ids.count) 条连接")
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                ForEach(group.chains.prefix(3), id: \.self) { chain in
                    SCBadgePill(
                        text: chain,
                        color: chain.contains("REJECT") ? .red : (chain.contains("DIRECT") ? .green : .accentColor)
                    )
                }
                if !group.topHosts.isEmpty {
                    Text(group.topHosts.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    @ViewBuilder
    private func connectionContextMenu(_ conn: MihomoConnection) -> some View {
        let host = conn.displayHost
        let proc = conn.displayProcess
        if host != "-" || proc != "-" {
            Button("用规则测试器诊断") {
                state.diagnoseInRuleTester(host: host, process: proc)
            }
            Divider()
        }
        if host != "-" {
            Menu("域名走指定策略组") {
                ForEach(availableTargets, id: \.self) { target in
                    Button(target) {
                        Task { await state.addQuickRuleFromConnection(host: host, target: target, type: .domainSuffix) }
                    }
                }
            }
            Button("复制主机名") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(host, forType: .string)
                state.showToast("已复制: \(host)")
            }
        }

        if proc != "-" {
            Divider()
            Menu("进程 (\(proc)) 走指定策略组") {
                ForEach(availableTargets, id: \.self) { target in
                    Button(target) {
                        Task { await state.addQuickRuleFromConnection(host: proc, target: target, type: .processName) }
                    }
                }
            }
            Button("复制进程名") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(proc, forType: .string)
                state.showToast("已复制: \(proc)")
            }
        }

        Divider()
        Button("断开连接", role: .destructive) {
            Task { await state.closeConnection(id: conn.id) }
        }
    }
}
