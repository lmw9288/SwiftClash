import AppKit
import Darwin
import SwiftClashCore
import SwiftUI

@main
struct SwiftClashMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let appState = AppState()
    private let hotkeyManager = GlobalHotkeyManager()
    private var statusItem: NSStatusItem!
    private var popover = NSPopover()
    private var mainWindow: NSWindow?
    private var popoverDismissMonitor: Any?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        setupSignalHandlers()
        setupMainMenu()
        setupStatusItem()
        setupPopover()

        appState.onStatusBarNeedsUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        appState.onOpenMainWindow = { [weak self] tab in
            self?.openMainWindow(tab: tab)
        }
        appState.onActivationPolicyNeedsUpdate = { [weak self] in
            self?.syncActivationPolicy()
        }
        appState.onGlobalHotkeysNeedsUpdate = { [weak self] in
            self?.syncGlobalHotkeys()
        }
        syncGlobalHotkeys()

        if !appState.settings.silentLaunch {
            openMainWindow(tab: .proxies)
        } else {
            syncActivationPolicy()
        }

        Task {
            await appState.bootstrap()
            updateStatusItemAppearance()
        }
    }

    private func syncActivationPolicy() {
        let shouldBeRegular = appState.settings.showInDock || (mainWindow?.isVisible == true)
        NSApp.setActivationPolicy(shouldBeRegular ? .regular : .accessory)
    }

    private func syncGlobalHotkeys() {
        if appState.settings.globalHotkeysEnabled {
            hotkeyManager.register(
                onToggleSystemProxy: { [weak self] in
                    guard let self else { return }
                    Task { await self.appState.toggleSystemProxy() }
                },
                onCycleMode: { [weak self] in
                    guard let self else { return }
                    Task { await self.appState.cycleMode() }
                },
                onToggleWindow: { [weak self] in
                    self?.toggleMainWindowFromHotkey()
                }
            )
        } else {
            hotkeyManager.unregisterAll()
        }
    }

    private func toggleMainWindowFromHotkey() {
        if let window = mainWindow, window.isVisible, NSApp.isActive, window.isKeyWindow {
            window.orderOut(nil)
            syncActivationPolicy()
        } else {
            openMainWindow(tab: nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow(tab: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyManager.unregisterAll()
        appState.shutdownCleanly()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Signal Handlers (Clean Proxy Exit)

    private func setupSignalHandlers() {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.appState.shutdownCleanly()
                NSApplication.shared.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Main Menu (Enables Cmd+V/C/X/A/Z, Cmd+W, Cmd+Q, Cmd+,)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "SwiftClash")
        let settingsItem = NSMenuItem(title: "设置...", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        let restartCoreItem = NSMenuItem(title: "重启内核", action: #selector(restartCoreFromMenu), keyEquivalent: "r")
        restartCoreItem.keyEquivalentModifierMask = [.command, .shift]
        restartCoreItem.target = self
        appMenu.addItem(restartCoreItem)
        let restartAppItem = NSMenuItem(title: "重启 SwiftClash", action: #selector(relaunchAppFromMenu), keyEquivalent: "")
        restartAppItem.target = self
        appMenu.addItem(restartAppItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "隐藏 SwiftClash", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(NSMenuItem(title: "退出 SwiftClash", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit Menu (required for Cmd+V/C/X/A/Z in TextField & TextEditor)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(.separator())
        let findItem = NSMenuItem(title: "查找...", action: #selector(focusSearchFromMenu), keyEquivalent: "f")
        findItem.target = self
        editMenu.addItem(findItem)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(NSMenuItem(title: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        // Navigate Menu (Cmd+1~7 tab switching + quick actions)
        let navMenuItem = NSMenuItem()
        let navMenu = NSMenu(title: "前往")
        let tabs: [(DashboardTab, String)] = [
            (.proxies, "1"),
            (.usage, "2"),
            (.connections, "3"),
            (.rules, "4"),
            (.profiles, "5"),
            (.logs, "6"),
            (.settings, "7")
        ]
        for (tab, key) in tabs {
            let item = NSMenuItem(title: tab.title, action: #selector(switchTabFromMenu(_:)), keyEquivalent: key)
            item.target = self
            item.representedObject = tab.rawValue
            navMenu.addItem(item)
        }
        navMenu.addItem(.separator())
        let toggleProxyItem = NSMenuItem(title: "切换系统代理", action: #selector(toggleSystemProxyFromMenu), keyEquivalent: "p")
        toggleProxyItem.keyEquivalentModifierMask = [.command, .shift]
        toggleProxyItem.target = self
        navMenu.addItem(toggleProxyItem)
        let testAllItem = NSMenuItem(title: "全部节点测速", action: #selector(testAllDelaysFromMenu), keyEquivalent: "t")
        testAllItem.keyEquivalentModifierMask = [.command, .shift]
        testAllItem.target = self
        navMenu.addItem(testAllItem)
        let exitIPItem = NSMenuItem(title: "查询当前出口 IP", action: #selector(checkExitIPFromMenu), keyEquivalent: "i")
        exitIPItem.keyEquivalentModifierMask = [.command, .shift]
        exitIPItem.target = self
        navMenu.addItem(exitIPItem)
        navMenuItem.submenu = navMenu
        mainMenu.addItem(navMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsFromMenu() {
        openMainWindow(tab: .settings)
    }

    @objc private func focusSearchFromMenu() {
        if mainWindow?.isVisible != true {
            openMainWindow(tab: nil)
        }
        appState.focusActiveSearch()
    }

    // MARK: - Status Bar & Popover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusItemAppearance()
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 420, height: 640)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: PopoverView(
                state: appState,
                openDashboard: { [weak self] tab in
                    self?.popover.performClose(nil)
                    self?.openMainWindow(tab: tab)
                },
                quitApp: {
                    NSApplication.shared.terminate(nil)
                }
            )
        )
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if !appState.coreStatus.isRunning {
            symbolName = "network.slash"
        } else if appState.settings.tunEnabled {
            symbolName = "shield.lefthalf.filled"
        } else if appState.settings.systemProxyEnabled {
            symbolName = "network"
        } else {
            symbolName = "circle.dotted.circle"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SwiftClash")
        image?.isTemplate = true
        button.image = image

        if let speedText = appState.menuBarSpeedText {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            statusItem.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: " \(speedText)",
                attributes: [.font: font]
            )
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem.length = NSStatusItem.squareLength
        }

        let activeNode = primarySelectableGroupName()
            .flatMap { appState.proxyNodes[$0]?.now } ?? "-"
        let proxyState = appState.settings.systemProxyEnabled ? "系统代理已开" : "系统代理已关"
        let tunState = appState.settings.tunEnabled ? " · TUN 已开" : ""
        button.toolTip = "SwiftClash · \(appState.settings.mode.displayName)模式 · \(activeNode)\n端口 \(appState.settings.mixedPort) · \(proxyState)\(tunState)\n⌥+左键切换系统代理 · 右键快捷菜单"
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp {
            showQuickContextMenu(sender)
        } else if event.type == .leftMouseUp && event.modifierFlags.contains(.option) {
            Task { await appState.toggleSystemProxy() }
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        } else {
            // Avoid activating the whole app when the main window is already visible
            // so opening the menu bar popover won't yank the main window or switch Spaces.
            if mainWindow?.isVisible != true {
                NSApp.activate(ignoringOtherApps: true)
            }
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            popoverDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in
                    self?.closePopover()
                }
            }
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        removePopoverDismissMonitor()
    }

    private func removePopoverDismissMonitor() {
        if let monitor = popoverDismissMonitor {
            NSEvent.removeMonitor(monitor)
            popoverDismissMonitor = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removePopoverDismissMonitor()
    }

    private func primarySelectableGroupName() -> String? {
        appState.orderedGroupNames.first { $0 != "GLOBAL" && (appState.proxyNodes[$0]?.isSelectable ?? false) }
    }

    private func showQuickContextMenu(_ sender: NSStatusBarButton) {
        let menu = NSMenu()

        let statusLine = NSMenuItem(title: "SwiftClash — \(appState.coreStatus.displayText)", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        if let groupName = primarySelectableGroupName(),
           let group = appState.proxyNodes[groupName],
           let members = group.all, !members.isEmpty {
            let nodeMenu = NSMenu()
            let favorites = appState.settings.favoriteProxies.filter { members.contains($0) }
            if !favorites.isEmpty {
                for name in favorites {
                    let display = ProxyRegionClassifier.displayNameWithFlag(name)
                    let delay = appState.proxyNodes[name]?.latestDelay.map { "  \($0)ms" } ?? ""
                    let item = NSMenuItem(title: "★ \(display)\(delay)", action: #selector(selectQuickNodeFromMenu(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = [groupName, name]
                    item.state = group.now == name ? .on : .off
                    nodeMenu.addItem(item)
                }
                nodeMenu.addItem(.separator())
            }

            let recents = appState.settings.recentProxies.filter { members.contains($0) && !favorites.contains($0) }
            if !recents.isEmpty {
                let header = NSMenuItem(title: "最近使用", action: nil, keyEquivalent: "")
                header.isEnabled = false
                nodeMenu.addItem(header)
                for name in recents {
                    let display = ProxyRegionClassifier.displayNameWithFlag(name)
                    let delay = appState.proxyNodes[name]?.latestDelay.map { "  \($0)ms" } ?? ""
                    let item = NSMenuItem(title: "\(display)\(delay)", action: #selector(selectQuickNodeFromMenu(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = [groupName, name]
                    item.state = group.now == name ? .on : .off
                    nodeMenu.addItem(item)
                }
                nodeMenu.addItem(.separator())
            }

            let visibleMembers = members.filter { name in
                if appState.settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(name) { return false }
                return true
            }
            for name in visibleMembers.prefix(40) {
                let display = ProxyRegionClassifier.displayNameWithFlag(name)
                let delay = appState.proxyNodes[name]?.latestDelay.map { "  \($0)ms" } ?? ""
                let item = NSMenuItem(title: "\(display)\(delay)", action: #selector(selectQuickNodeFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = [groupName, name]
                item.state = group.now == name ? .on : .off
                nodeMenu.addItem(item)
            }
            let nodeParent = NSMenuItem(title: "切换节点（\(groupName)）", action: nil, keyEquivalent: "")
            nodeParent.submenu = nodeMenu
            menu.addItem(nodeParent)

            let fastestItem = NSMenuItem(title: "一键选最快节点", action: #selector(selectFastestFromMenu(_:)), keyEquivalent: "")
            fastestItem.target = self
            fastestItem.representedObject = groupName
            menu.addItem(fastestItem)
            menu.addItem(.separator())
        }

        let modeMenu = NSMenu()
        for mode in ProxyMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectModeFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = appState.settings.mode == mode ? .on : .off
            modeMenu.addItem(item)
        }
        let modeParent = NSMenuItem(title: "出站模式", action: nil, keyEquivalent: "")
        modeParent.submenu = modeMenu
        menu.addItem(modeParent)

        let proxyItem = NSMenuItem(title: "系统代理", action: #selector(toggleSystemProxyFromMenu), keyEquivalent: "")
        proxyItem.target = self
        proxyItem.state = appState.settings.systemProxyEnabled ? .on : .off
        menu.addItem(proxyItem)

        let speedItem = NSMenuItem(title: "顶栏显示实时流量", action: #selector(toggleMenuBarSpeedFromMenu), keyEquivalent: "")
        speedItem.target = self
        speedItem.state = appState.settings.showSpeedInMenuBar ? .on : .off
        menu.addItem(speedItem)

        let copyItem = NSMenuItem(title: "复制终端代理命令", action: #selector(copyTerminalProxyFromMenu), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主窗口...", action: #selector(openDashboardFromMenu), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let restartCoreItem = NSMenuItem(title: "重启内核", action: #selector(restartCoreFromMenu), keyEquivalent: "")
        restartCoreItem.target = self
        menu.addItem(restartCoreItem)

        let restartAppItem = NSMenuItem(title: "重启 SwiftClash", action: #selector(relaunchAppFromMenu), keyEquivalent: "")
        restartAppItem.target = self
        menu.addItem(restartAppItem)

        let quitItem = NSMenuItem(title: "退出 SwiftClash", action: #selector(quitFromMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        sender.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func selectQuickNodeFromMenu(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        Task { await appState.selectProxy(group: pair[0], node: pair[1]) }
    }

    @objc private func selectFastestFromMenu(_ sender: NSMenuItem) {
        guard let groupName = sender.representedObject as? String else { return }
        Task { await appState.selectFastestProxy(in: groupName) }
    }

    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ProxyMode(rawValue: raw) else { return }
        Task { await appState.switchMode(mode) }
    }

    @objc private func toggleSystemProxyFromMenu() {
        Task { await appState.toggleSystemProxy() }
    }

    @objc private func toggleMenuBarSpeedFromMenu() {
        appState.setShowSpeedInMenuBar(!appState.settings.showSpeedInMenuBar)
    }

    @objc private func switchTabFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let tab = DashboardTab(rawValue: raw) else { return }
        openMainWindow(tab: tab)
    }

    @objc private func testAllDelaysFromMenu() {
        Task { await appState.testAllGroupsDelay() }
    }

    @objc private func checkExitIPFromMenu() {
        Task { await appState.checkExitIP() }
    }

    @objc private func copyTerminalProxyFromMenu() {
        appState.copyTerminalProxyCommand()
    }

    @objc private func openDashboardFromMenu() {
        openMainWindow(tab: .proxies)
    }

    @objc private func restartCoreFromMenu() {
        Task { await appState.restartCore() }
    }

    @objc private func relaunchAppFromMenu() {
        appState.relaunchApp()
    }

    @objc private func quitFromMenu() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Main Window Management

    private func openMainWindow(tab: DashboardTab? = nil) {
        if let tab {
            appState.selectedTab = tab
        }

        if let window = mainWindow {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = MainWindowView(state: appState)
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "SwiftClash"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 980, height: 640))
        window.minSize = NSSize(width: 780, height: 500)
        window.center()
        window.setFrameAutosaveName("SwiftClashMainWindow")
        window.delegate = self
        window.isReleasedWhenClosed = false

        self.mainWindow = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow {
            DispatchQueue.main.async { [weak self] in
                self?.syncActivationPolicy()
            }
        }
    }
}
