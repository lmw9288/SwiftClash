import SwiftClashCore
import SwiftUI

public enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
    case proxies
    case connections
    case rules
    case profiles
    case logs
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .proxies: return "节点"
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
                    case .connections: ConnectionsView(state: state)
                    case .rules: RulesView(state: state)
                    case .profiles: ProfilesView(state: state)
                    case .logs: LogsView(state: state)
                    case .settings: SettingsView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

                Menu {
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
    }

    private var sidebarBrandHeader: some View {
        HStack(spacing: 9) {
            AppBrandIconView(size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("SwiftClash")
                    .font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 4) {
                    Circle()
                        .fill(state.coreStatus.isRunning ? Color.green : Color.gray)
                        .frame(width: 6, height: 6)
                    Text(state.usingPrivilegedCore ? "特权 · \(state.settings.mixedPort)" : "端口 · \(state.settings.mixedPort)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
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
                        Text(ip.displaySummary)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
