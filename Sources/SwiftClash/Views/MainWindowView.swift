import SwiftClashCore
import SwiftUI

public enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
    case proxies
    case usage
    case connections
    case rules
    case profiles
    case logs
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .proxies: return "节点"
        case .usage: return "用量"
        case .connections: return "连接"
        case .rules: return "规则"
        case .profiles: return "订阅"
        case .logs: return "日志"
        case .settings: return "设置"
        }
    }

    public var icon: String {
        switch self {
        case .proxies: return "globe.asia.australia"
        case .usage: return "chart.bar.xaxis"
        case .connections: return "arrow.left.arrow.right.circle"
        case .rules: return "line.3.horizontal.decrease.circle"
        case .profiles: return "doc.text"
        case .logs: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }
}

struct MainWindowView: View {
    @Bindable var state: AppState

    init(state: AppState) {
        self.state = state
    }

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: $state.selectedTab) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.icon)
                    Spacer()
                    if tab == .connections && !state.connections.isEmpty {
                        SCBadgePill(text: "\(state.connections.count)")
                    } else if tab == .rules && !state.customRules.isEmpty {
                        SCBadgePill(text: "\(state.customRules.count)", color: .accentColor)
                    } else if tab == .usage {
                        let todayTotal = state.usageStore.summary(for: .today).total
                        if todayTotal > 0 {
                            SCBadgePill(text: ByteFormatter.formatCompactRate(todayTotal), color: .green)
                        }
                    }
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 200, max: 235)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    sidebarBrandHeader
                    Divider().padding(.horizontal, 12)
                }
            }
            .safeAreaInset(edge: .bottom) {
                sidebarStatusFooter
            }
        } detail: {
            VStack(spacing: 0) {
                if let error = state.errorBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.callout)
                            .lineLimit(2)
                        Spacer()
                        Button("关闭") { state.errorBanner = nil }
                            .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.12))
                } else if state.coreStatus.isRunning && !state.settings.systemProxyEnabled && !state.settings.tunEnabled {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.blue)
                        Text("内核已在端口 \(state.settings.mixedPort) 就绪，但尚未接管系统流量。开启系统代理或 TUN 后流量才会走 SwiftClash。")
                            .font(.callout)
                            .lineLimit(1)
                        Spacer()
                        Button("开启系统代理") {
                            Task { await state.toggleSystemProxy() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(0.10))
                }

                Group {
                    switch state.selectedTab {
                    case .proxies: ProxiesView(state: state)
                    case .usage: UsageView(state: state)
                    case .connections: ConnectionsView(state: state)
                    case .rules: RulesView(state: state)
                    case .profiles: ProfilesView(state: state)
                    case .logs: LogsView(state: state)
                    case .settings: SettingsView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: state.selectedTab) { _, _ in
                    state.syncVisibleTabState()
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = state.toastMessage {
                    Text(toast)
                        .font(.callout)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.accentColor.opacity(0.92)))
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Picker("模式", selection: Binding(
                    get: { state.settings.mode },
                    set: { newMode in Task { await state.switchMode(newMode) } }
                )) {
                    ForEach(ProxyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 168)

                Button {
                    Task { await state.toggleSystemProxy() }
                } label: {
                    HStack(spacing: 5) {
                        if state.isBusyProxy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle()
                                .fill(state.settings.systemProxyEnabled ? Color.white : Color.secondary)
                                .frame(width: 6, height: 6)
                        }
                        Text(state.settings.systemProxyEnabled ? "系统代理已开" : "系统代理已关")
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(state.settings.systemProxyEnabled ? Color.accentColor : Color.secondary.opacity(0.16))
                    )
                    .foregroundStyle(state.settings.systemProxyEnabled ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(state.isBusyProxy)
                .help("开启或关闭 macOS 系统代理 (⌘⇧P)")

                Button {
                    Task { await state.toggleTun() }
                } label: {
                    HStack(spacing: 4) {
                        if state.isManagingHelper {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle()
                                .fill(state.settings.tunEnabled ? Color.white : Color.purple.opacity(0.7))
                                .frame(width: 6, height: 6)
                        }
                        Text("TUN")
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(state.settings.tunEnabled ? Color.purple : Color.secondary.opacity(0.16))
                    )
                    .foregroundStyle(state.settings.tunEnabled ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .disabled(state.isManagingHelper)
                .help("开启或关闭 TUN 全局流量接管")

                Menu {
                    Button {
                        Task { await state.runNetworkDiagnostics() }
                    } label: {
                        Label("一键网络诊断", systemImage: "stethoscope")
                    }
                    Divider()
                    Button {
                        Task { await state.testProxyConnectivity() }
                    } label: {
                        Label("测试代理连通", systemImage: "bolt.horizontal")
                    }
                    Button {
                        Task { await state.checkExitIP() }
                    } label: {
                        Label("查询出口 IP", systemImage: "location.circle")
                    }
                    if let profile = state.activeProfile, profile.isRemote {
                        Button {
                            Task { await state.refreshProfile(profile) }
                        } label: {
                            Label("刷新当前订阅", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    Button {
                        state.copyTerminalProxyCommand()
                    } label: {
                        Label("复制终端代理命令", systemImage: "terminal")
                    }
                    Divider()
                    Button {
                        Task { await state.restartCore() }
                    } label: {
                        Label("重启内核", systemImage: "cpu")
                    }
                    Button {
                        state.relaunchApp()
                    } label: {
                        Label("重启 SwiftClash", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Label("工具", systemImage: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .help("连通测试、出口 IP、终端代理与重启")
            }
        }
        .sheet(isPresented: $state.showDiagnosticsSheet) {
            NetworkDiagnosticsSheet(state: state)
        }
    }

    private var sidebarBrandHeader: some View {
        HStack(spacing: 9) {
            AppBrandIconView(size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("SwiftClash")
                    .font(.system(size: 13.5, weight: .semibold))
                Button {
                    let addr = "127.0.0.1:\(state.settings.mixedPort)"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(addr, forType: .string)
                    state.showToast("已复制代理地址 \(addr)")
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(state.coreStatus.isRunning ? Color.green : Color.gray)
                            .frame(width: 6, height: 6)
                        Text(state.usingPrivilegedCore ? "特权 · \(state.settings.mixedPort)" : "端口 · \(state.settings.mixedPort)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .help("点击复制本地代理地址 127.0.0.1:\(state.settings.mixedPort)")
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    private var sidebarStatusFooter: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            if state.coreStatus.isRunning {
                if let primaryGroup = state.orderedGroupNames.first(where: { $0 != "GLOBAL" && (state.proxyNodes[$0]?.isSelectable ?? false) }),
                   let activeName = state.proxyNodes[primaryGroup]?.now {
                    let leaf = ProxyChainResolver.resolveLeafNode(for: activeName, in: state.proxyNodes)
                    let displayName = leaf?.name ?? activeName
                    Button {
                        state.selectedTab = .proxies
                    } label: {
                        HStack(spacing: 5) {
                            Text(ProxyRegionClassifier.displayNameWithFlag(displayName))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let leaf, (leaf.latestDelay != nil || leaf.alive == false) {
                                DelayBadge(delay: leaf.latestDelay, alive: leaf.alive)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(SCTheme.subtleSurface))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SCTheme.hairline, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .help("当前节点：\(displayName)（点击前往节点页）")
                }

                TrafficSparklineView(samples: state.trafficHistory)

                HStack(spacing: 6) {
                    Text("↑\(ByteFormatter.formatCompactRate(state.traffic.up))")
                        .foregroundStyle(SCTheme.uploadColor)
                    Text("↓\(ByteFormatter.formatCompactRate(state.traffic.down))")
                        .foregroundStyle(SCTheme.downloadColor)
                    Spacer()
                    if state.coreMemory > 0 {
                        Text(ByteFormatter.formatBytes(state.coreMemory))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 10, design: .monospaced))

                HStack(spacing: 5) {
                    if let ip = state.exitIP {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ip.ip, forType: .string)
                            state.showToast("已复制出口 IP: \(ip.ip)")
                        } label: {
                            Text(ip.displaySummary)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("点击复制出口 IP（\(ip.location)）")
                    } else {
                        Text("出口 IP 未查询")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task { await state.checkExitIP() }
                    } label: {
                        if state.isCheckingExitIP {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "location.circle")
                                .font(.caption2)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(state.isCheckingExitIP)
                    .help("查询当前代理出口 IP (⌘⇧I)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(SCTheme.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(SCTheme.hairline, lineWidth: 0.6))
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.gray)
                        .frame(width: 7, height: 7)
                    Text(state.coreStatus.displayText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

private struct NetworkDiagnosticsSheet: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss

    private var passedCount: Int {
        state.diagnosticResults.filter(\.passed).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "stethoscope")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键网络诊断")
                        .font(.headline)
                    Text(state.isRunningDiagnostics
                         ? "正在逐项检测内核、系统代理、节点延迟与出口连通..."
                         : "通过 \(passedCount) / \(state.diagnosticResults.count) 项检测")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if state.isRunningDiagnostics {
                    ProgressView().controlSize(.small)
                }
            }

            Divider()

            if state.diagnosticResults.isEmpty && state.isRunningDiagnostics {
                HStack {
                    Spacer()
                    ProgressView("检测中...")
                    Spacer()
                }
                .padding(.vertical, 32)
            } else {
                VStack(spacing: 8) {
                    ForEach(state.diagnosticResults) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(item.passed ? Color.green : Color.red)
                                .font(.body)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill((item.passed ? Color.green : Color.red).opacity(0.08))
                        )
                    }
                }
            }

            HStack {
                Button {
                    let report = state.diagnosticResults.map {
                        "[\($0.passed ? "PASS" : "FAIL")] \($0.title): \($0.detail)"
                    }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    state.showToast("已复制诊断报告")
                } label: {
                    Label("复制报告", systemImage: "doc.on.doc")
                }
                .disabled(state.diagnosticResults.isEmpty)

                Spacer()

                Button("重新诊断") {
                    Task { await state.runNetworkDiagnostics() }
                }
                .disabled(state.isRunningDiagnostics)

                Button("关闭") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
