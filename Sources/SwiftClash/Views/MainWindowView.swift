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
                Label(tab.title, systemImage: tab.icon)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 160, ideal: 185, max: 220)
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
                .frame(width: 180)

                Button {
                    Task { await state.toggleSystemProxy() }
                } label: {
                    if state.isBusyProxy {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            state.settings.systemProxyEnabled ? "系统代理开" : "系统代理关",
                            systemImage: state.settings.systemProxyEnabled ? "network" : "network.slash"
                        )
                    }
                }
                .tint(state.settings.systemProxyEnabled ? .blue : .secondary)
                .disabled(state.isBusyProxy)

                Button {
                    Task { await state.testProxyConnectivity() }
                } label: {
                    if state.isTestingConnectivity {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("测连通", systemImage: "bolt.horizontal")
                    }
                }
                .disabled(state.isTestingConnectivity)
                .help("通过 SwiftClash 代理端口测试外网连通性")

                Button {
                    state.copyTerminalProxyCommand()
                } label: {
                    Label("复制代理", systemImage: "terminal")
                }
                .help("复制终端 export 代理命令")

                Menu {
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
                    Label("重启", systemImage: "arrow.clockwise")
                }
                .help("重启 Mihomo 内核或重启整个 SwiftClash")
            }
        }
    }

    private var sidebarStatusFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                Circle()
                    .fill(state.coreStatus.isRunning ? Color.green : Color.gray)
                    .frame(width: 7, height: 7)
                Text(state.coreStatus.displayText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if state.coreStatus.isRunning {
                HStack {
                    Text("↑ \(ByteFormatter.formatCompactRate(state.traffic.up))")
                    Text("↓ \(ByteFormatter.formatCompactRate(state.traffic.down))")
                    Spacer()
                    if state.coreMemory > 0 {
                        Text(ByteFormatter.formatBytes(state.coreMemory))
                    }
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)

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
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
