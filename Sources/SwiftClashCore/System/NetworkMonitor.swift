import AppKit
import Foundation
import Network

/// Watches real network interface changes (Wi-Fi <-> Ethernet) and macOS sleep/wake cycles.
/// Filters out proxy-only `SystemConfiguration` updates to prevent feedback loops.
public final class NetworkMonitor: @unchecked Sendable {
    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.swiftclash.network-monitor")
    private var wakeObserver: NSObjectProtocol?
    private var lastSignature: (status: NWPath.Status, primaryInterface: String?)?
    private var debounceWorkItem: DispatchWorkItem?

    public init() {}

    public func start(
        onPathChange: @escaping @Sendable (Bool) -> Void,
        onWake: @escaping @Sendable () -> Void
    ) {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let signature = (status: path.status, primaryInterface: path.availableInterfaces.first?.name)
            guard let previous = self.lastSignature else {
                self.lastSignature = signature
                return
            }
            // Ignore proxy-only SystemConfiguration mutations where status and interface are unchanged.
            guard previous.status != signature.status || previous.primaryInterface != signature.primaryInterface else {
                return
            }
            self.lastSignature = signature

            let satisfied = (path.status == .satisfied)
            self.debounceWorkItem?.cancel()
            let work = DispatchWorkItem {
                onPathChange(satisfied)
            }
            self.debounceWorkItem = work
            self.queue.asyncAfter(deadline: .now() + 1.5, execute: work)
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
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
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
