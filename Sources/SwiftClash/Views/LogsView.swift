import AppKit
import SwiftClashCore
import SwiftUI

private enum LogRouteFilter: String, CaseIterable, Identifiable {
    case all
    case proxy
    case direct
    case errors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .proxy: return "代理"
        case .direct: return "直连"
        case .errors: return "错误"
        }
    }
}

struct LogsView: View {
    @Bindable var state: AppState
    @FocusState private var isSearchFocused: Bool

    private var routeFilter: LogRouteFilter {
        LogRouteFilter(rawValue: state.logRouteFilterRaw) ?? .all
    }

    private var warningOrErrorCount: Int {
        state.logs.reduce(0) { count, entry in
            count + ((entry.level == .error || entry.level == .warning) ? 1 : 0)
        }
    }

    private var filteredLogs: [MihomoLogEntry] {
        let query = state.logSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.logs.reversed().filter { entry in
            switch routeFilter {
            case .all:
                if entry.level.rank < state.logMinLevel.rank { return false }
            case .proxy:
                if entry.level.rank < state.logMinLevel.rank { return false }
                guard entry.payload.contains(" using "),
                      !entry.payload.contains("using DIRECT"),
                      !entry.payload.contains("using REJECT") else { return false }
            case .direct:
                if entry.level.rank < state.logMinLevel.rank { return false }
                guard entry.payload.contains("using DIRECT") else { return false }
            case .errors:
                guard entry.level == .error || entry.level == .warning else { return false }
            }
            if query.isEmpty { return true }
            return entry.payload.lowercased().contains(query) || entry.type.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Picker("级别", selection: $state.logMinLevel) {
                        Text("Debug").tag(LogLevel.debug)
                        Text("Info").tag(LogLevel.info)
                        Text("Warn").tag(LogLevel.warning)
                        Text("Error").tag(LogLevel.error)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)

                    SCSearchField(
                        placeholder: "搜索日志...",
                        text: $state.logSearchText,
                        maxWidth: 240,
                        focus: $isSearchFocused
                    )

                    Spacer()

                    if state.isLogsPaused {
                        Text("已暂停")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }

                    Button {
                        state.isLogsPaused.toggle()
                    } label: {
                        Label(state.isLogsPaused ? "继续" : "暂停", systemImage: state.isLogsPaused ? "play.fill" : "pause.fill")
                    }
                    .controlSize(.small)

                    Button {
                        let text = filteredLogs.map { "[\($0.type.uppercased())] \($0.payload)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        state.showToast("已复制日志")
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .controlSize(.small)
                    .help("复制当前筛选日志")

                    Button {
                        exportFilteredLogs()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .controlSize(.small)
                    .disabled(filteredLogs.isEmpty)
                    .help("导出当前筛选日志到文件")

                    Button {
                        state.openKernelLogFile()
                    } label: {
                        Image(systemName: "doc.text")
                    }
                    .controlSize(.small)
                    .help("用默认应用打开完整内核日志文件")

                    Button {
                        state.clearLogs()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("清空日志")
                }

                HStack(spacing: 6) {
                    ForEach(LogRouteFilter.allCases) { item in
                        let isActive = routeFilter == item
                        let label: String = {
                            if item == .errors && warningOrErrorCount > 0 {
                                return "\(item.title) \(warningOrErrorCount)"
                            }
                            return item.title
                        }()
                        Button {
                            state.logRouteFilterRaw = item.rawValue
                        } label: {
                            Text(label)
                                .font(.caption2.weight(isActive ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(isActive ? (item == .errors ? Color.red : Color.accentColor) : Color.secondary.opacity(0.11)))
                                .foregroundStyle(isActive ? Color.white : (item == .errors && warningOrErrorCount > 0 ? Color.red : Color.primary))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Text("\(filteredLogs.count) 条")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(14)

            Divider()

            if filteredLogs.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "text.alignleft")
            } else {
                List(filteredLogs) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .frame(width: 68, alignment: .leading)

                        Text(entry.type.uppercased())
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(color(for: entry.level))
                            .frame(width: 54, alignment: .leading)

                        Text(entry.payload)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(payloadColor(for: entry))
                            .textSelection(.enabled)
                    }
                    .listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                    .contextMenu {
                        Button("复制此行") {
                            let ts = entry.timestamp.formatted(date: .omitted, time: .standard)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(ts) [\(entry.type.uppercased())] \(entry.payload)", forType: .string)
                            state.showToast("已复制日志行")
                        }
                        if let host = extractHost(from: entry.payload) {
                            Divider()
                            Button("用规则测试器诊断 (\(host))") {
                                state.diagnoseInRuleTester(host: host)
                            }
                            Button("仅看此主机日志") {
                                state.logSearchText = host
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .onChange(of: state.searchFocusTick) { _, _ in
            if state.selectedTab == .logs {
                isSearchFocused = true
            }
        }
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .debug: return .secondary
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        case .silent: return .secondary
        }
    }

    private func payloadColor(for entry: MihomoLogEntry) -> Color {
        if entry.level == .error { return .red }
        if entry.payload.contains("using REJECT") { return .red.opacity(0.85) }
        if entry.payload.contains("using DIRECT") { return .green }
        return .primary
    }

    private func extractHost(from payload: String) -> String? {
        guard let arrow = payload.range(of: " --> ") else { return nil }
        let rest = payload[arrow.upperBound...]
        let target = rest.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
        guard !target.isEmpty else { return nil }
        if target.filter({ $0 == ":" }).count == 1, let colon = target.firstIndex(of: ":") {
            let host = String(target[..<colon])
            return host.isEmpty ? nil : host
        }
        return target
    }

    private func exportFilteredLogs() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "swiftclash-logs.log"
        if panel.runModal() == .OK, let url = panel.url {
            let text = filteredLogs.map {
                let ts = $0.timestamp.formatted(date: .omitted, time: .standard)
                return "\(ts) [\($0.type.uppercased())] \($0.payload)"
            }.joined(separator: "\n")
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                state.showToast("已导出 \(filteredLogs.count) 条日志")
            } catch {
                state.errorBanner = "导出日志失败: \(error.localizedDescription)"
            }
        }
    }
}
