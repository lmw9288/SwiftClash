import AppKit
import Foundation
import Network

/// Watches network interface changes (Wi-Fi <-> Ethernet) and macOS sleep/wake cycles.
public final class NetworkMonitor: @unchecked Sendable {
    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.swiftclash.network-monitor")
    private var wakeObserver: NSObjectProtocol?
    private var lastStatus: NWPath.Status?

    public init() {}

    public func start(
        onPathChange: @escaping @Sendable (Bool) -> Void,
        onWake: @escaping @Sendable () -> Void
    ) {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let previous = self.lastStatus
            self.lastStatus = path.status
            guard previous != nil else { return }
            onPathChange(path.status == .satisfied)
        }
        pathMonitor.start(queue: queue)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { _ in
            onWake()
        }
    }

    public func stop() {
        pathMonitor.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    deinit {
        stop()
    }
}
