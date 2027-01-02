import AppKit
import SwiftClashCore
import SwiftUI

struct UsageView: View {
    @Bindable var state: AppState
    @State private var showClearConfirm = false
    @State private var hoveredDayKey: String?
    @State private var selectedDayKey: String?
    @State private var breakdownSearchText = ""
    @State private var breakdownRouteFilter = "all"

    private var summary: UsageSummary {
        if let selectedDayKey {
            return state.usageStore.summary(forDateKey: selectedDayKey)
        }
        return state.usageStore.summary(for: state.usageTimeRange)
    }

    private var activeRangeLabel: String {
        if let selectedDayKey {
            return shortDateLabel(selectedDayKey)
        }
        return state.usageTimeRange.displayName
    }

    private var trendSeries: [DailyUsageRecord] {
        switch state.usageTimeRange {
        case .today, .last7Days:
            return state.usageStore.summary(for: .last7Days).dailySeries
        case .last30Days:
            return state.usageStore.summary(for: .last30Days).dailySeries
        case .all:
            let all = state.usageStore.summary(for: .all).dailySeries
            return all.count <= 30 ? all : Array(all.suffix(30))
        }
    }

    private var activeBreakdownItems: [RankedTrafficItem] {
        let mode = state.usageBreakdownTabRaw
        var base: [RankedTrafficItem]
        switch mode {
        case "node": base = summary.topNodes
        case "host": base = summary.topHosts
        default: base = summary.topProcesses
        }

        if breakdownRouteFilter == "proxy" {
            if mode == "node" {
                base = base.filter { $0.name != "DIRECT" && $0.name != "REJECT" }
            } else {
                base = base.filter { $0.proxyBytes > 0 }.sorted { a, b in
                    a.proxyBytes != b.proxyBytes ? a.proxyBytes > b.proxyBytes : a.name < b.name
                }
            }
        } else if breakdownRouteFilter == "direct" {
            if mode == "node" {
                base = base.filter { $0.name == "DIRECT" }
            } else {
                base = base.filter { $0.directBytes > 0 }.sorted { a, b in
                    a.directBytes != b.directBytes ? a.directBytes > b.directBytes : a.name < b.name
                }
            }
        }

        let q = breakdownSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBar

                if let profile = state.activeProfile, let info = profile.subscriptionInfo, info.total > 0 {
                    subscriptionQuotaCard(profile: profile, info: info)
                }

                kpiGrid
                if summary.proxyBytes + summary.directBytes > 0 {
                    proxyDirectSplitBar
                }
                chartsRow
                breakdownCard
            }
            .padding(16)
        }
        .confirmationDialog(
            "确定要清空全部本地流量统计记录吗？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空统计", role: .destructive) {
                state.clearUsageStats()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会清除 SwiftClash 本地统计的每日/应用/节点/域名历史，不会影响订阅本身或当前连接。")
        }
        .onChange(of: state.usageTimeRange) { _, _ in
            selectedDayKey = nil
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text("流量与用量统计")
                .font(.title3.weight(.semibold))

            HStack(spacing: 5) {
                Circle()
                    .fill(state.isConnectionsStreamAlive ? Color.green : Color.orange)
                    .frame(width: 6.5, height: 6.5)
                Text(state.isConnectionsStreamAlive ? "实时统计中" : "等待连接...")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(SCTheme.subtleSurface))

            Spacer()

            if let selectedDayKey {
                Button {
                    self.selectedDayKey = nil
                } label: {
                    HStack(spacing: 4) {
                        Text("查看 \(shortDateLabel(selectedDayKey))")
                            .font(.caption2.weight(.medium))
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                    .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .help("点击取消单日筛选，返回时间范围汇总")
            }

            Picker("时间范围", selection: $state.usageTimeRange) {
                ForEach(UsageTimeRange.allCases) { range in
                    Text(range.displayName).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            Button {
                copyUsageSummary()
            } label: {
                Label("复制摘要", systemImage: "doc.on.doc")
            }
            .controlSize(.small)

            Button {
                exportUsageCSV()
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .controlSize(.small)
            .help("导出当前时间范围用量数据为 CSV")

            Button(role: .destructive) {
                showClearConfirm = true
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .help("清空本地流量统计")
        }
    }

    // MARK: - Subscription Quota Card

    private func subscriptionQuotaCard(profile: Profile, info: SubscriptionInfo) -> some View {
        let remainPct = Int((1.0 - info.usageRatio) * 100)
        let daysLeft = info.daysUntilExpire()
        let isRefreshing = state.refreshingProfileIds.contains(profile.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.33percent")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(profile.name)
                    .font(.headline)
                SCBadgePill(
                    text: "剩余 \(remainPct)%",
                    color: remainPct < 15 ? .red : (remainPct < 35 ? .orange : .green)
                )
                if let daysLeft {
                    if daysLeft <= 0 {
                        SCBadgePill(text: "已过期", color: .red)
                    } else {
                        SCBadgePill(text: "剩 \(daysLeft) 天", color: daysLeft <= 7 ? .orange : .secondary)
                        if info.remaining > 0 {
                            SCBadgePill(
                                text: "日均可用 \(ByteFormatter.formatBytes(info.remaining / Int64(daysLeft)))/天",
                                color: .blue
                            )
                        }
                    }
                }
                if info.remaining > 0, let burnEstimate = estimatedDaysRemaining(remaining: info.remaining) {
                    SCBadgePill(
                        text: burnEstimate > 365 ? "预计可用 >1 年" : "按近期用量预计 \(burnEstimate) 天",
                        color: burnEstimate < 7 ? .red : .secondary
                    )
                }

                Spacer()

                if profile.isRemote {
                    Text("更新于 \(profile.updatedAt.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help(profile.updatedAt.formatted(date: .abbreviated, time: .standard))

                    Button {
                        Task { await state.refreshProfile(profile) }
                    } label: {
                        if isRefreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("刷新订阅", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isRefreshing)
                }
            }

            ProgressView(value: info.usageRatio)
                .tint(info.usageRatio > 0.85 ? .red : (info.usageRatio > 0.65 ? .orange : .accentColor))

            HStack {
                Text("已用 \(ByteFormatter.formatBytes(info.used)) / 总量 \(ByteFormatter.formatBytes(info.total)) · 剩余 \(ByteFormatter.formatBytes(info.remaining))")
                Spacer()
                if let expire = info.expireDate {
                    Text("到期 \(expire.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    // MARK: - KPI Cards

    private var kpiGrid: some View {
        let attributed = summary.proxyBytes + summary.directBytes
        let proxyPct = attributed > 0 ? Int((summary.proxyRatio * 100).rounded()) : 0
        let directPct = attributed > 0 ? Int((summary.directRatio * 100).rounded()) : 0

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 165, maximum: 280), spacing: 10)],
            spacing: 10
        ) {
            kpiCard(
                title: "\(activeRangeLabel)总流量",
                value: ByteFormatter.formatBytes(summary.total),
                subtitle: "↑ \(ByteFormatter.formatBytes(summary.upload))  ↓ \(ByteFormatter.formatBytes(summary.download))",
                accent: .accentColor
            )
            kpiCard(
                title: "代理流量",
                value: ByteFormatter.formatBytes(summary.proxyBytes),
                subtitle: attributed > 0 ? "占已归因流量 \(proxyPct)%" : "暂无归因数据",
                accent: .blue
            )
            kpiCard(
                title: "直连流量",
                value: ByteFormatter.formatBytes(summary.directBytes),
                subtitle: attributed > 0 ? "占已归因流量 \(directPct)%" : "暂无归因数据",
                accent: .green
            )
            kpiCard(
                title: "实时速率 / 内核",
                value: "↓ \(ByteFormatter.formatCompactRate(state.traffic.down))/s",
                subtitle: "↑ \(ByteFormatter.formatCompactRate(state.traffic.up))/s · \(state.connections.count) 连接\(state.coreMemory > 0 ? " · \(ByteFormatter.formatBytes(state.coreMemory))" : "")",
                accent: .cyan
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 6, height: 6)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    private var proxyDirectSplitBar: some View {
        let total = max(1, summary.proxyBytes + summary.directBytes)
        let proxyRatio = Double(summary.proxyBytes) / Double(total)
        let proxyPct = Int((proxyRatio * 100).rounded())
        let directPct = 100 - proxyPct

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("代理 / 直连流量占比")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("代理 \(proxyPct)% (\(ByteFormatter.formatBytes(summary.proxyBytes)))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.blue)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("直连 \(directPct)% (\(ByteFormatter.formatBytes(summary.directBytes)))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.green)
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.blue.opacity(0.85))
                        .frame(width: max(0, geo.size.width * CGFloat(proxyRatio) - 1))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.green.opacity(0.80))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    // MARK: - Dual Charts Row

    private var chartsRow: some View {
        HStack(alignment: .top, spacing: 12) {
            dailyTrendCard
                .frame(maxWidth: .infinity)
            liveThroughputCard
                .frame(width: 240)
        }
    }

    private var dailyTrendCard: some View {
        let series = trendSeries
        let maxVal = max(1, series.map(\.total).max() ?? 1)
        let inspected = series.first(where: { $0.dateKey == hoveredDayKey })
            ?? series.first(where: { $0.dateKey == selectedDayKey })
            ?? series.last

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("每日流量趋势")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let inspected {
                    Text("\(shortDateLabel(inspected.dateKey))  ↑\(ByteFormatter.formatBytes(inspected.upload))  ↓\(ByteFormatter.formatBytes(inspected.download))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(alignment: .bottom, spacing: series.count > 14 ? 3 : 6) {
                ForEach(series) { day in
                    let upFrac = CGFloat(Double(day.upload) / Double(maxVal))
                    let downFrac = CGFloat(Double(day.download) / Double(maxVal))
                    let isSelected = inspected?.dateKey == day.dateKey
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(SCTheme.subtleSurface)
                                .frame(height: 82)
                            VStack(spacing: 0) {
                                if day.upload > 0 {
                                    Rectangle()
                                        .fill(SCTheme.uploadColor.opacity(isSelected ? 1.0 : 0.78))
                                        .frame(height: max(2, 82 * upFrac))
                                }
                                if day.download > 0 {
                                    Rectangle()
                                        .fill(SCTheme.downloadColor.opacity(isSelected ? 1.0 : 0.80))
                                        .frame(height: max(2, 82 * downFrac))
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        if series.count <= 10 || day.dateKey == series.first?.dateKey || day.dateKey == series.last?.dateKey || isSelected {
                            Text(shortDateLabel(day.dateKey))
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                .lineLimit(1)
                        } else {
                            Text(" ")
                                .font(.system(size: 8.5))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            hoveredDayKey = day.dateKey
                        } else if hoveredDayKey == day.dateKey {
                            hoveredDayKey = nil
                        }
                    }
                    .onTapGesture {
                        selectedDayKey = (selectedDayKey == day.dateKey) ? nil : day.dateKey
                    }
                }
            }
            .frame(height: 100)

            HStack(spacing: 12) {
                legendDot(color: SCTheme.downloadColor, label: "下载")
                legendDot(color: SCTheme.uploadColor, label: "上传")
                Spacer()
                Text("悬停或点击柱条查看当日明细")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    private var liveThroughputCard: some View {
        let samples = state.usageSampleHistory
        let peakRate = samples.map { max($0.up, $0.down) }.max() ?? 0

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 60 秒速率")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("峰值 \(ByteFormatter.formatCompactRate(peakRate))/s")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Canvas { context, size in
                guard samples.count >= 2 else { return }
                let maxVal = max(1024, samples.map { max($0.up, $0.down) }.max() ?? 1024)
                let stepX = size.width / CGFloat(max(1, samples.count - 1))

                func draw(_ values: [Int64], color: Color, fill: Bool) {
                    var path = Path()
                    for (idx, val) in values.enumerated() {
                        let x = CGFloat(idx) * stepX
                        let ratio = min(1.0, Double(max(0, val)) / Double(maxVal))
                        let y = size.height - CGFloat(ratio) * (size.height - 4) - 2
                        if idx == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    if fill {
                        var area = path
                        area.addLine(to: CGPoint(x: CGFloat(values.count - 1) * stepX, y: size.height))
                        area.addLine(to: CGPoint(x: 0, y: size.height))
                        area.closeSubpath()
                        context.fill(area, with: .color(color.opacity(0.16)))
                    }
                    context.stroke(path, with: .color(color.opacity(0.9)), lineWidth: 1.6)
                }

                draw(samples.map(\.down), color: SCTheme.downloadColor, fill: true)
                draw(samples.map(\.up), color: SCTheme.uploadColor, fill: false)
            }
            .frame(height: 100)
            .background(RoundedRectangle(cornerRadius: 8).fill(SCTheme.subtleSurface))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SCTheme.hairline, lineWidth: 0.6))

            HStack(spacing: 10) {
                legendDot(color: SCTheme.downloadColor, label: ByteFormatter.formatCompactRate(state.traffic.down))
                legendDot(color: SCTheme.uploadColor, label: ByteFormatter.formatCompactRate(state.traffic.up))
                Spacer()
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Ranked Breakdown Card

    private var breakdownCard: some View {
        let items = activeBreakdownItems
        let maxBytes = max(1, items.map(\.total).max() ?? 1)
        let mode = state.usageBreakdownTabRaw

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("流量明细排行")
                    .font(.subheadline.weight(.semibold))
                if let selectedDayKey {
                    SCBadgePill(text: shortDateLabel(selectedDayKey), color: .orange)
                }
                Spacer()
                SCSearchField(
                    placeholder: "搜索应用 / 节点 / 域名...",
                    text: $breakdownSearchText,
                    maxWidth: 185
                )
                Picker("流量", selection: $breakdownRouteFilter) {
                    Text("全部").tag("all")
                    Text("代理").tag("proxy")
                    Text("直连").tag("direct")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 132)
                Picker("维度", selection: $state.usageBreakdownTabRaw) {
                    Text("按应用").tag("process")
                    Text("按节点").tag("node")
                    Text("按域名").tag("host")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            if items.isEmpty {
                ContentUnavailableView(
                    "当前时间范围内暂无流量记录",
                    systemImage: "chart.bar",
                    description: Text("产生网络请求后，SwiftClash 会自动按应用、节点与域名实时累计（每 30 秒及退出时自动落盘）。")
                )
                .padding(.vertical, 20)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let ratio = Double(item.total) / Double(maxBytes)
                        let displayName = mode == "node" ? ProxyRegionClassifier.displayNameWithFlag(item.name) : item.name
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 20, alignment: .trailing)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(displayName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    if mode != "node" {
                                        let splitTotal = item.proxyBytes + item.directBytes
                                        if splitTotal > 0 {
                                            if item.proxyBytes == 0 {
                                                SCBadgePill(text: "直连", color: .green)
                                            } else {
                                                let pct = Int((Double(item.proxyBytes) / Double(splitTotal) * 100).rounded())
                                                SCBadgePill(text: "代理 \(pct)%", color: .blue)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Text("↑ \(ByteFormatter.formatBytes(item.upload))")
                                        .foregroundStyle(SCTheme.uploadColor)
                                    Text("↓ \(ByteFormatter.formatBytes(item.download))")
                                        .foregroundStyle(SCTheme.downloadColor)
                                    Text(ByteFormatter.formatBytes(item.total))
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.primary)
                                        .frame(minWidth: 74, alignment: .trailing)
                                }
                                .font(.system(size: 11, design: .monospaced))

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(SCTheme.subtleSurface)
                                        Capsule()
                                            .fill(barColor(for: mode, name: item.name))
                                            .frame(width: max(3, geo.size.width * CGFloat(ratio)))
                                    }
                                }
                                .frame(height: 5)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(SCTheme.subtleSurface.opacity(0.65)))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if mode == "process" && item.name != "-" {
                                state.connectionSearchText = item.name
                                state.connectionViewModeRaw = "detail"
                                state.selectedTab = .connections
                            }
                        }
                        .contextMenu {
                            if mode == "process" && item.name != "-" {
                                Button("在「连接」中查看此应用") {
                                    state.connectionSearchText = item.name
                                    state.connectionViewModeRaw = "detail"
                                    state.selectedTab = .connections
                                }
                                Button("用规则测试器诊断") {
                                    state.diagnoseInRuleTester(host: "", process: item.name)
                                }
                            } else if mode == "host" && item.name != "-" {
                                Button("用规则测试器诊断") {
                                    state.diagnoseInRuleTester(host: item.name)
                                }
                            }
                            Divider()
                            Button("复制名称") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.name, forType: .string)
                                state.showToast("已复制: \(item.name)")
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: SCTheme.cardRadius).fill(SCTheme.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: SCTheme.cardRadius).strokeBorder(SCTheme.hairline, lineWidth: 0.75))
    }

    private func barColor(for mode: String, name: String) -> Color {
        if mode == "node" {
            if name == "DIRECT" { return .green }
            if name == "REJECT" { return .red }
        }
        return .accentColor.opacity(0.85)
    }

    private func shortDateLabel(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3 else { return key }
        return "\(parts[1])/\(parts[2])"
    }

    private func estimatedDaysRemaining(remaining: Int64) -> Int? {
        guard remaining > 0 else { return nil }
        let recent = state.usageStore.summary(for: .last7Days).dailySeries.filter { $0.proxyBytes > 0 }
        guard !recent.isEmpty else { return nil }
        let totalProxy = recent.reduce(Int64(0)) { $0 + $1.proxyBytes }
        let avgPerDay = Double(totalProxy) / Double(recent.count)
        guard avgPerDay > 1024 * 1024 else { return nil } // Ignore <1MB/day noise
        return Int((Double(remaining) / avgPerDay).rounded(.down))
    }

    private func copyUsageSummary() {
        var lines: [String] = [
            "SwiftClash 用量摘要（\(state.usageTimeRange.displayName)）",
            "总流量: \(ByteFormatter.formatBytes(summary.total))（上传 \(ByteFormatter.formatBytes(summary.upload)) / 下载 \(ByteFormatter.formatBytes(summary.download))）",
            "代理: \(ByteFormatter.formatBytes(summary.proxyBytes)) | 直连: \(ByteFormatter.formatBytes(summary.directBytes))"
        ]
        if let profile = state.activeProfile, let info = profile.subscriptionInfo, info.total > 0 {
            lines.append("订阅「\(profile.name)」: 已用 \(ByteFormatter.formatBytes(info.used)) / \(ByteFormatter.formatBytes(info.total))（剩余 \(ByteFormatter.formatBytes(info.remaining))）")
        }
        if !summary.topProcesses.isEmpty {
            let top = summary.topProcesses.prefix(5).map { "\($0.name): \(ByteFormatter.formatBytes($0.total))" }.joined(separator: ", ")
            lines.append("Top 应用: \(top)")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        state.showToast("已复制用量摘要")
    }

    private func exportUsageCSV() {
        let panel = NSSavePanel()
        let rangeTag = selectedDayKey ?? state.usageTimeRange.rawValue
        panel.nameFieldStringValue = "swiftclash-usage-\(rangeTag).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        func csvEscape(_ value: String) -> String {
            if value.contains(",") || value.contains("\"") || value.contains("\n") {
                return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
            }
            return value
        }

        var rows: [String] = ["date,upload_bytes,download_bytes,total_bytes,proxy_bytes,direct_bytes"]
        for day in summary.dailySeries {
            let total = day.upload + day.download
            rows.append("\(day.dateKey),\(day.upload),\(day.download),\(total),\(day.proxyBytes),\(day.directBytes)")
        }

        if !activeBreakdownItems.isEmpty {
            rows.append("")
            rows.append("category,name,upload_bytes,download_bytes,total_bytes,proxy_bytes,direct_bytes")
            let mode = state.usageBreakdownTabRaw
            for item in activeBreakdownItems {
                rows.append("\(mode),\(csvEscape(item.name)),\(item.upload),\(item.download),\(item.total),\(item.proxyBytes),\(item.directBytes)")
            }
        }

        // Prefix UTF-8 BOM so Excel opens Chinese names cleanly.
        let content = "\u{FEFF}" + rows.joined(separator: "\n") + "\n"
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            state.showToast("已导出用量 CSV")
        } catch {
            state.errorBanner = "导出 CSV 失败: \(error.localizedDescription)"
        }
    }
}
