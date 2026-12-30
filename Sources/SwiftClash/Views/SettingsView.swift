import AppKit
import SwiftClashCore
import SwiftUI

struct SettingsView: View {
    @Bindable var state: AppState
    @State private var bypassText = ""
    @State private var portText = ""
    @State private var delayTestURLText = ""
    @State private var delayTimeoutMs = 5000

    var body: some View {
        Form {
            coreSection
            networkSection
            tunSection
            generalSection
            delayAndBackupSection
            shortcutsSection
        }
        .formStyle(.grouped)
        .onAppear {
            bypassText = state.settings.bypassDomains.joined(separator: "\n")
            portText = String(state.settings.mixedPort)
            delayTestURLText = state.settings.delayTestURL
            delayTimeoutMs = state.settings.delayTestTimeoutMs
        }
        .onChange(of: state.settings.mixedPort) { _, newValue in
            portText = String(newValue)
        }
        .onChange(of: state.settings.bypassDomains) { _, newDomains in
            bypassText = newDomains.joined(separator: "\n")
        }
    }

    // MARK: - Core Binary

    private var coreSection: some View {
        Section("Mihomo 内核") {
            LabeledContent("状态") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(state.coreStatus.isRunning ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(state.coreStatus.displayText)
                    if !state.coreVersion.isEmpty {
                        Text("(\(state.coreVersion))")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            LabeledContent("内核路径") {
                Text(state.binaryPath ?? "未找到")
                    .font(.caption.monospaced())
                    .foregroundStyle(state.binaryPath == nil ? .red : .secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Button {
                    Task { await state.installMihomoFromGitHub() }
                } label: {
                    if state.isDownloadingCore {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("从 GitHub 下载最新版", systemImage: "arrow.down.circle")
                    }
                }
                .disabled(state.isDownloadingCore)

                Button("选择本地二进制...") {
                    pickBinaryFile()
                }

                Spacer()

                if state.coreStatus.isRunning {
                    Button("重启内核") {
                        Task { await state.restartCore() }
                    }
                    Button("停止") {
                        Task { await state.stopCore() }
                    }
                } else {
                    Button("启动内核") {
                        Task { await state.startCore() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.binaryPath == nil)
                }
            }
        }
    }

    // MARK: - Network & Proxy

    private var networkSection: some View {
        Section("代理端口与网络") {
            LabeledContent("混合端口 (HTTP/SOCKS5)") {
                HStack {
                    TextField("7890", text: $portText)
                        .frame(width: 90)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            guard !state.isBusyCore, !state.isBusyProxy, let port = Int(portText) else { return }
                            Task { await state.updateMixedPort(port) }
                        }
                    Button {
                        if let port = Int(portText) {
                            Task { await state.updateMixedPort(port) }
                        }
                    } label: {
                        if state.isBusyCore {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("应用")
                        }
                    }
                    .controlSize(.small)
                    .disabled(state.isBusyCore || state.isBusyProxy)

                    Button {
                        Task { await state.testProxyConnectivity() }
                    } label: {
                        if state.isTestingConnectivity {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("测试代理连通")
                        }
                    }
                    .controlSize(.small)
                    .disabled(state.isTestingConnectivity)
                }
            }

            Toggle("允许局域网连接 (allow-lan)", isOn: Binding(
                get: { state.settings.allowLan },
                set: { newVal in
                    state.settings.allowLan = newVal
                    Task { await state.applyConfigAndReload() }
                }
            ))

            Toggle("启用 IPv6", isOn: Binding(
                get: { state.settings.ipv6 },
                set: { newVal in
                    state.settings.ipv6 = newVal
                    Task { await state.applyConfigAndReload() }
                }
            ))

            Toggle("系统代理守护（防止其他软件误关系统代理）", isOn: Binding(
                get: { state.settings.proxyGuardEnabled },
                set: { newVal in
                    state.settings.proxyGuardEnabled = newVal
                    state.persistState()
                }
            ))

            Picker("内核日志级别", selection: Binding(
                get: { state.settings.logLevel },
                set: { newVal in
                    state.settings.logLevel = newVal
                    Task { await state.applyConfigAndReload() }
                }
            )) {
                ForEach(LogLevel.allCases) { level in
                    Text(level.rawValue).tag(level)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("系统代理绕过域名（每行一个）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $bypassText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
                HStack {
                    Button("从系统导入") {
                        Task { await state.importSystemBypassDomains() }
                    }
                    .controlSize(.small)
                    Spacer()
                    Button("恢复默认") {
                        bypassText = AppSettings.defaultBypassDomains.joined(separator: "\n")
                    }
                    .controlSize(.small)
                    Button("保存绕过列表") {
                        state.settings.bypassDomains = bypassText
                            .split(separator: "\n")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        Task { await state.applyConfigAndReload() }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Privileged Core & TUN Helper

    private var tunSection: some View {
        Section("特权核心服务与 TUN（支持进程规则）") {
            LabeledContent("服务状态") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.usingPrivilegedCore ? Color.green : (state.tunHelperStatus == .installedRunning ? Color.orange : Color.secondary))
                        .frame(width: 8, height: 8)
                    Text(state.tunHelperStatus.displayName)
                        .foregroundStyle(state.usingPrivilegedCore ? .green : .secondary)
                    if state.usingPrivilegedCore {
                        Text("· 进程匹配已启用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle("启用 TUN 模式（接管全局流量）", isOn: Binding(
                get: { state.settings.tunEnabled },
                set: { _ in Task { await state.toggleTun() } }
            ))
            .disabled(state.isManagingHelper)

            Picker("TUN 协议栈", selection: Binding(
                get: { state.settings.tunStack },
                set: { newVal in
                    state.settings.tunStack = newVal
                    state.persistState()
                    if state.settings.tunEnabled {
                        Task { await state.applyConfigAndReload() }
                    }
                }
            )) {
                ForEach(TunStack.allCases) { stack in
                    Text(stack.displayName).tag(stack)
                }
            }

            Picker("DNS 模式", selection: Binding(
                get: { state.settings.dnsMode },
                set: { newVal in
                    state.settings.dnsMode = newVal
                    state.persistState()
                    if state.settings.tunEnabled {
                        Task { await state.applyConfigAndReload() }
                    }
                }
            )) {
                ForEach(DnsMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            HStack {
                if state.usingPrivilegedCore {
                    Button {
                        Task { await state.installAndEnablePrivilegedCore(enableTun: nil) }
                    } label: {
                        if state.isManagingHelper {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("更新特权内核")
                        }
                    }
                    .disabled(state.isManagingHelper)
                } else {
                    Button {
                        Task { await state.installAndEnablePrivilegedCore(enableTun: nil) }
                    } label: {
                        if state.isManagingHelper {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("安装并启用特权服务", systemImage: "lock.shield")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isManagingHelper || state.binaryPath == nil)
                }

                if state.tunHelperStatus != .notInstalled {
                    Button("卸载特权服务", role: .destructive) {
                        Task { await state.uninstallTunHelper() }
                    }
                    .disabled(state.isManagingHelper)
                }
            }

            Text("仅首次安装需要输入一次系统密码 / Touch ID。启用后重启、换端口、热重载与开关 TUN 均无需再输密码，并完整恢复 macOS 27+ 的 PROCESS-NAME（如 Antigravity / language_server）进程分流规则。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Section("通用") {
            Toggle("开机自动启动", isOn: Binding(
                get: { state.launchAtLogin },
                set: { state.toggleLaunchAtLogin($0) }
            ))

            Toggle("启动时静默驻留顶栏（不弹出主窗口）", isOn: Binding(
                get: { state.settings.silentLaunch },
                set: { state.setSilentLaunch($0) }
            ))

            Toggle("常驻 Dock 图标（关闭窗口后保留在 ⌘Tab）", isOn: Binding(
                get: { state.settings.showInDock },
                set: { state.setShowInDock($0) }
            ))

            Toggle("隐藏机场流量/到期/公告伪节点", isOn: Binding(
                get: { state.settings.hideInfoNodes },
                set: { state.setHideInfoNodes($0) }
            ))

            Toggle("顶栏显示实时流量", isOn: Binding(
                get: { state.settings.showSpeedInMenuBar },
                set: { state.setShowSpeedInMenuBar($0) }
            ))

            Toggle("节点无响应时自动故障切换（优先同地区）", isOn: Binding(
                get: { state.settings.autoFailoverEnabled },
                set: { state.setAutoFailoverEnabled($0) }
            ))

            Toggle("启用全局快捷键（⌃⌥P 代理 / ⌃⌥M 模式 / ⌃⌥S 窗口）", isOn: Binding(
                get: { state.settings.globalHotkeysEnabled },
                set: { state.setGlobalHotkeysEnabled($0) }
            ))

            Toggle("休眠唤醒后自动刷新代理状态", isOn: Binding(
                get: { state.settings.autoRefreshOnWake },
                set: { newVal in
                    state.settings.autoRefreshOnWake = newVal
                    state.persistState()
                }
            ))

            Picker("订阅定时自动更新", selection: Binding(
                get: { ProfileAutoUpdateInterval(rawValue: state.settings.profileAutoUpdateHours) ?? .disabled },
                set: { state.setProfileAutoUpdateHours($0.rawValue) }
            )) {
                ForEach(ProfileAutoUpdateInterval.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }

            HStack {
                Button("在 Finder 中打开数据目录") {
                    state.revealDataDirectoryInFinder()
                }
                Button("复制终端代理命令") {
                    state.copyTerminalProxyCommand()
                }
                Spacer()
                Button("重启 SwiftClash") {
                    state.relaunchApp()
                }
            }
        }
    }

    private var delayAndBackupSection: some View {
        Section("测速与备份") {
            LabeledContent("测速地址") {
                HStack(spacing: 6) {
                    TextField("https://www.gstatic.com/generate_204", text: $delayTestURLText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            state.updateDelayTestConfig(url: delayTestURLText, timeoutMs: delayTimeoutMs)
                        }
                    Menu("预设") {
                        Button("Google gstatic (推荐)") {
                            delayTestURLText = "https://www.gstatic.com/generate_204"
                        }
                        Button("Cloudflare cp") {
                            delayTestURLText = "https://cp.cloudflare.com/generate_204"
                        }
                        Button("Apple Captive") {
                            delayTestURLText = "https://captive.apple.com/hotspot-detect.html"
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            LabeledContent("测速超时") {
                HStack(spacing: 8) {
                    Stepper("\(delayTimeoutMs) ms", value: $delayTimeoutMs, in: 500...15000, step: 500)
                    Spacer()
                    Button("保存测速配置") {
                        state.updateDelayTestConfig(url: delayTestURLText, timeoutMs: delayTimeoutMs)
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                Button("导出配置备份...") {
                    exportBackup()
                }
                Button("恢复配置备份...") {
                    importBackup()
                }
                Spacer()
                Text("含规则、策略组与偏好设置")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SwiftClash-Backup.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try state.exportStateBackup(to: url)
            } catch {
                state.errorBanner = "导出备份失败: \(error.localizedDescription)"
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    try await state.importStateBackup(from: url)
                    delayTestURLText = state.settings.delayTestURL
                    delayTimeoutMs = state.settings.delayTestTimeoutMs
                    portText = String(state.settings.mixedPort)
                    bypassText = state.settings.bypassDomains.joined(separator: "\n")
                } catch {
                    state.errorBanner = "恢复备份失败: \(error.localizedDescription)"
                }
            }
        }
    }

    private var shortcutsSection: some View {
        Section("快捷键一览") {
            shortcutRow("⌃⌥P", desc: "全局开关系统代理")
            shortcutRow("⌃⌥M", desc: "全局循环切换模式（规则 / 全局 / 直连）")
            shortcutRow("⌃⌥S", desc: "全局唤起或隐藏主窗口")
            shortcutRow("⌥ + 左键顶栏图标", desc: "直接切换系统代理（不打开弹窗）")
            shortcutRow("⌘1 ~ ⌘7", desc: "切换侧边栏页面")
            shortcutRow("⌘F", desc: "聚焦当前页面搜索框")
            shortcutRow("⌘⇧P / ⌘⇧T / ⌘⇧I", desc: "切换系统代理 / 全部测速 / 查询出口 IP")
        }
    }

    private func shortcutRow(_ keys: String, desc: String) -> some View {
        LabeledContent(desc) {
            Text(keys)
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(SCTheme.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(SCTheme.hairline, lineWidth: 0.6))
        }
    }

    private func pickBinaryFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "选择 mihomo 可执行文件"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await state.setCustomMihomoPath(url.path) }
        }
    }
}
