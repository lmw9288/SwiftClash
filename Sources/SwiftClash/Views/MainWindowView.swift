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
    @State private var selectedTab: DashboardTab

    init(state: AppState, initialTab: DashboardTab = .proxies) {
        self.state = state
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: $selectedTab) { tab in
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
                }

                Group {
                    switch selectedTab {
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
                    Label(
                        state.settings.systemProxyEnabled ? "系统代理开" : "系统代理关",
                        systemImage: state.settings.systemProxyEnabled ? "network" : "network.slash"
                    )
                }
                .tint(state.settings.systemProxyEnabled ? .blue : .secondary)

                Button {
                    state.copyTerminalProxyCommand()
                } label: {
                    Label("复制代理", systemImage: "terminal")
                }
                .help("复制终端 export 代理命令")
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
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
