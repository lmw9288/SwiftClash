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
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let appState = AppState()
    private var statusItem: NSStatusItem!
    private var popover = NSPopover()
    private var mainWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupSignalHandlers()
        setupStatusItem()
        setupPopover()

        appState.onStatusBarNeedsUpdate = { [weak self] in
            self?.updateStatusItemAppearance()
        }
        appState.onOpenMainWindow = { [weak self] tab in
            self?.openMainWindow(tab: tab)
        }

        openMainWindow(tab: .proxies)

        Task {
            await appState.bootstrap()
            updateStatusItemAppearance()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow(tab: nil)
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        popover.contentSize = NSSize(width: 380, height: 560)
        popover.behavior = .transient
        popover.animates = true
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
        button.imagePosition = .imageLeading

        if let speedText = appState.menuBarSpeedText {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            button.attributedTitle = NSAttributedString(
                string: " \(speedText)",
                attributes: [.font: font]
            )
        } else {
            button.title = ""
        }
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp {
            showQuickContextMenu(sender)
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showQuickContextMenu(_ sender: NSStatusBarButton) {
        let menu = NSMenu()

        let statusLine = NSMenuItem(title: "SwiftClash — \(appState.coreStatus.displayText)", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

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

        let copyItem = NSMenuItem(title: "复制终端代理命令", action: #selector(copyTerminalProxyFromMenu), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开主窗口...", action: #selector(openDashboardFromMenu), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "退出 SwiftClash", action: #selector(quitFromMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        sender.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func selectModeFromMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = ProxyMode(rawValue: raw) else { return }
        Task { await appState.switchMode(mode) }
    }

    @objc private func toggleSystemProxyFromMenu() {
        Task { await appState.toggleSystemProxy() }
    }

    @objc private func copyTerminalProxyFromMenu() {
        appState.copyTerminalProxyCommand()
    }

    @objc private func openDashboardFromMenu() {
        openMainWindow(tab: .proxies)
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
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 980, height: 640))
        window.minSize = NSSize(width: 780, height: 500)
        window.center()
        window.delegate = self
        window.isReleasedWhenClosed = false

        self.mainWindow = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
