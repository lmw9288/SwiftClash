import Foundation

public struct TrafficTotals: Codable, Equatable, Sendable {
    public var upload: Int64
    public var download: Int64
    public var proxyBytes: Int64
    public var directBytes: Int64

    public init(upload: Int64 = 0, download: Int64 = 0, proxyBytes: Int64 = 0, directBytes: Int64 = 0) {
        self.upload = upload
        self.download = download
        self.proxyBytes = proxyBytes
        self.directBytes = directBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.upload = try c.decodeIfPresent(Int64.self, forKey: .upload) ?? 0
        self.download = try c.decodeIfPresent(Int64.self, forKey: .download) ?? 0
        self.proxyBytes = try c.decodeIfPresent(Int64.self, forKey: .proxyBytes) ?? 0
        self.directBytes = try c.decodeIfPresent(Int64.self, forKey: .directBytes) ?? 0
    }

    public var total: Int64 {
        upload + download
    }

    public mutating func add(
        upload dUp: Int64,
        download dDown: Int64,
        proxyBytes dProxy: Int64 = 0,
        directBytes dDirect: Int64 = 0
    ) {
        upload += max(0, dUp)
        download += max(0, dDown)
        proxyBytes += max(0, dProxy)
        directBytes += max(0, dDirect)
    }
}

public struct DailyUsageRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { dateKey }

    public var dateKey: String
    public var upload: Int64
    public var download: Int64
    public var proxyBytes: Int64
    public var directBytes: Int64
    public var byProcess: [String: TrafficTotals]
    public var byNode: [String: TrafficTotals]
    public var byHost: [String: TrafficTotals]

    public init(
        dateKey: String,
        upload: Int64 = 0,
        download: Int64 = 0,
        proxyBytes: Int64 = 0,
        directBytes: Int64 = 0,
        byProcess: [String: TrafficTotals] = [:],
        byNode: [String: TrafficTotals] = [:],
        byHost: [String: TrafficTotals] = [:]
    ) {
        self.dateKey = dateKey
        self.upload = upload
        self.download = download
        self.proxyBytes = proxyBytes
        self.directBytes = directBytes
        self.byProcess = byProcess
        self.byNode = byNode
        self.byHost = byHost
    }

    public var total: Int64 {
        upload + download
    }
}

public enum UsageTimeRange: String, CaseIterable, Identifiable, Sendable {
    case today
    case last7Days
    case last30Days
    case all

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: return "今日"
        case .last7Days: return "近 7 天"
        case .last30Days: return "近 30 天"
        case .all: return "累计"
        }
    }
}

public struct RankedTrafficItem: Identifiable, Equatable, Sendable {
    public var id: String { name }

    public let name: String
    public let upload: Int64
    public let download: Int64
    public let proxyBytes: Int64
    public let directBytes: Int64

    public init(name: String, upload: Int64, download: Int64, proxyBytes: Int64 = 0, directBytes: Int64 = 0) {
        self.name = name
        self.upload = upload
        self.download = download
        self.proxyBytes = proxyBytes
        self.directBytes = directBytes
    }

    public var total: Int64 {
        upload + download
    }
}

public struct UsageSummary: Equatable, Sendable {
    public let upload: Int64
    public let download: Int64
    public let proxyBytes: Int64
    public let directBytes: Int64
    public let dailySeries: [DailyUsageRecord]
    public let topProcesses: [RankedTrafficItem]
    public let topNodes: [RankedTrafficItem]
    public let topHosts: [RankedTrafficItem]

    public var total: Int64 {
        upload + download
    }

    public var proxyRatio: Double {
        let denom = proxyBytes + directBytes
        guard denom > 0 else { return 0 }
        return Double(proxyBytes) / Double(denom)
    }

    public var directRatio: Double {
        let denom = proxyBytes + directBytes
        guard denom > 0 else { return 0 }
        return Double(directBytes) / Double(denom)
    }
}

public struct UsageStore: Codable, Equatable, Sendable {
    public var days: [String: DailyUsageRecord]

    public init(days: [String: DailyUsageRecord] = [:]) {
        self.days = days
    }

    public static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public mutating func prune(keepDays: Int = 90, maxHostsPerDay: Int = 60, referenceDate: Date = Date()) {
        let calendar = Calendar.current
        if let cutoff = calendar.date(byAdding: .day, value: -(max(1, keepDays) - 1), to: referenceDate) {
            let cutoffKey = Self.dateKey(for: cutoff, calendar: calendar)
            days = days.filter { $0.key >= cutoffKey }
        }
        for key in days.keys {
            guard var rec = days[key] else { continue }
            if rec.byHost.count > maxHostsPerDay {
                let top = rec.byHost
                    .sorted { a, b in a.value.total != b.value.total ? a.value.total > b.value.total : a.key < b.key }
                    .prefix(maxHostsPerDay)
                rec.byHost = Dictionary(uniqueKeysWithValues: top.map { ($0.key, $0.value) })
                days[key] = rec
            }
        }
    }

    public func summary(for range: UsageTimeRange, referenceDate: Date = Date()) -> UsageSummary {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: referenceDate)
        let series: [DailyUsageRecord]

        switch range {
        case .today:
            let key = Self.dateKey(for: todayStart, calendar: calendar)
            series = [days[key] ?? DailyUsageRecord(dateKey: key)]
        case .last7Days:
            series = (0..<7).reversed().compactMap { offset -> DailyUsageRecord? in
                guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
                let key = Self.dateKey(for: day, calendar: calendar)
                return days[key] ?? DailyUsageRecord(dateKey: key)
            }
        case .last30Days:
            series = (0..<30).reversed().compactMap { offset -> DailyUsageRecord? in
                guard let day = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
                let key = Self.dateKey(for: day, calendar: calendar)
                return days[key] ?? DailyUsageRecord(dateKey: key)
            }
        case .all:
            let sortedKeys = days.keys.sorted()
            if sortedKeys.isEmpty {
                let key = Self.dateKey(for: todayStart, calendar: calendar)
                series = [DailyUsageRecord(dateKey: key)]
            } else {
                series = sortedKeys.compactMap { days[$0] }
            }
        }

        var upload: Int64 = 0
        var download: Int64 = 0
        var proxyBytes: Int64 = 0
        var directBytes: Int64 = 0
        var procMap: [String: TrafficTotals] = [:]
        var nodeMap: [String: TrafficTotals] = [:]
        var hostMap: [String: TrafficTotals] = [:]

        for rec in series {
            upload += rec.upload
            download += rec.download
            proxyBytes += rec.proxyBytes
            directBytes += rec.directBytes
            for (k, v) in rec.byProcess {
                var cur = procMap[k] ?? TrafficTotals()
                cur.add(upload: v.upload, download: v.download, proxyBytes: v.proxyBytes, directBytes: v.directBytes)
                procMap[k] = cur
            }
            for (k, v) in rec.byNode {
                var cur = nodeMap[k] ?? TrafficTotals()
                cur.add(upload: v.upload, download: v.download, proxyBytes: v.proxyBytes, directBytes: v.directBytes)
                nodeMap[k] = cur
            }
            for (k, v) in rec.byHost {
                var cur = hostMap[k] ?? TrafficTotals()
                cur.add(upload: v.upload, download: v.download, proxyBytes: v.proxyBytes, directBytes: v.directBytes)
                hostMap[k] = cur
            }
        }

        func rank(_ map: [String: TrafficTotals]) -> [RankedTrafficItem] {
            map.map {
                RankedTrafficItem(
                    name: $0.key,
                    upload: $0.value.upload,
                    download: $0.value.download,
                    proxyBytes: $0.value.proxyBytes,
                    directBytes: $0.value.directBytes
                )
            }
            .sorted { a, b in a.total != b.total ? a.total > b.total : a.name < b.name }
            .prefix(30)
            .map { $0 }
        }

        return UsageSummary(
            upload: upload,
            download: download,
            proxyBytes: proxyBytes,
            directBytes: directBytes,
            dailySeries: series,
            topProcesses: rank(procMap),
            topNodes: rank(nodeMap),
            topHosts: rank(hostMap)
        )
    }

    public func summary(forDateKey dateKey: String) -> UsageSummary {
        let rec = days[dateKey] ?? DailyUsageRecord(dateKey: dateKey)
        func rank(_ map: [String: TrafficTotals]) -> [RankedTrafficItem] {
            map.map {
                RankedTrafficItem(
                    name: $0.key,
                    upload: $0.value.upload,
                    download: $0.value.download,
                    proxyBytes: $0.value.proxyBytes,
                    directBytes: $0.value.directBytes
                )
            }
            .sorted { a, b in a.total != b.total ? a.total > b.total : a.name < b.name }
            .prefix(30)
            .map { $0 }
        }
        return UsageSummary(
            upload: rec.upload,
            download: rec.download,
            proxyBytes: rec.proxyBytes,
            directBytes: rec.directBytes,
            dailySeries: [rec],
            topProcesses: rank(rec.byProcess),
            topNodes: rank(rec.byNode),
            topHosts: rank(rec.byHost)
        )
    }
}

public struct UsageTracker: Sendable {
    public private(set) var store: UsageStore
    private var lastConnTotals: [String: (up: Int64, down: Int64)] = [:]
    private var lastGlobalUpload: Int64?
    private var lastGlobalDownload: Int64?

    public init(store: UsageStore = UsageStore()) {
        self.store = store
    }

    @discardableResult
    public mutating func ingest(snapshot: MihomoConnectionsSnapshot, now: Date = Date()) -> Bool {
        let key = UsageStore.dateKey(for: now)
        var record = store.days[key] ?? DailyUsageRecord(dateKey: key)
        var recordedAny = false

        var connUpSum: Int64 = 0
        var connDownSum: Int64 = 0
        var newConnTotals: [String: (up: Int64, down: Int64)] = [:]

        for conn in snapshot.connections ?? [] {
            let prev = lastConnTotals[conn.id]
            let dUp = max(0, conn.upload - (prev?.up ?? 0))
            let dDown = max(0, conn.download - (prev?.down ?? 0))
            newConnTotals[conn.id] = (conn.upload, conn.download)

            guard dUp > 0 || dDown > 0 else { continue }
            recordedAny = true
            connUpSum += dUp
            connDownSum += dDown

            record.upload += dUp
            record.download += dDown

            let leafNode = conn.chains.first ?? "DIRECT"
            let dTotal = dUp + dDown
            let dProxy: Int64
            let dDirect: Int64
            if leafNode == "DIRECT" {
                dProxy = 0
                dDirect = dTotal
                record.directBytes += dTotal
            } else if leafNode != "REJECT" {
                dProxy = dTotal
                dDirect = 0
                record.proxyBytes += dTotal
            } else {
                dProxy = 0
                dDirect = 0
            }

            let proc = conn.displayProcess
            var pTot = record.byProcess[proc] ?? TrafficTotals()
            pTot.add(upload: dUp, download: dDown, proxyBytes: dProxy, directBytes: dDirect)
            record.byProcess[proc] = pTot

            var nTot = record.byNode[leafNode] ?? TrafficTotals()
            nTot.add(upload: dUp, download: dDown, proxyBytes: dProxy, directBytes: dDirect)
            record.byNode[leafNode] = nTot

            let host = conn.displayHost
            if host != "-" {
                var hTot = record.byHost[host] ?? TrafficTotals()
                hTot.add(upload: dUp, download: dDown, proxyBytes: dProxy, directBytes: dDirect)
                record.byHost[host] = hTot
            }
        }
        lastConnTotals = newConnTotals

        if let gUp = snapshot.uploadTotal {
            if let prevGUp = lastGlobalUpload, gUp >= prevGUp {
                let residualUp = max(0, (gUp - prevGUp) - connUpSum)
                if residualUp > 0 {
                    record.upload += residualUp
                    recordedAny = true
                }
            }
            lastGlobalUpload = gUp
        }

        if let gDown = snapshot.downloadTotal {
            if let prevGDown = lastGlobalDownload, gDown >= prevGDown {
                let residualDown = max(0, (gDown - prevGDown) - connDownSum)
                if residualDown > 0 {
                    record.download += residualDown
                    recordedAny = true
                }
            }
            lastGlobalDownload = gDown
        }

        if recordedAny {
            store.days[key] = record
        }
        return recordedAny
    }

    public mutating func reset() {
        store.days.removeAll()
    }
}
