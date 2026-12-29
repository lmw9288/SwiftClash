import AppKit
import SwiftClashCore
import SwiftUI

struct LogsView: View {
    @Bindable var state: AppState
    @State private var searchText = ""
    @State private var minLevel: LogLevel = .debug

    private var filteredLogs: [MihomoLogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.logs.reversed().filter { entry in
            guard entry.level.rank >= minLevel.rank else { return false }
            if query.isEmpty { return true }
            return entry.payload.lowercased().contains(query) || entry.type.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("级别", selection: $minLevel) {
                    Text("Debug").tag(LogLevel.debug)
                    Text("Info").tag(LogLevel.info)
                    Text("Warning").tag(LogLevel.warning)
                    Text("Error").tag(LogLevel.error)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("搜索日志...", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.10)))
                .frame(maxWidth: 240)

                Spacer()

                Button {
                    state.isLogsPaused.toggle()
                } label: {
                    Label(state.isLogsPaused ? "继续" : "暂停", systemImage: state.isLogsPaused ? "play.fill" : "pause.fill")
                }

                Button {
                    let text = filteredLogs.map { "[\($0.type.uppercased())] \($0.payload)" }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    state.showToast("已复制日志")
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }

                Button {
                    state.clearLogs()
                } label: {
                    Label("清空", systemImage: "trash")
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
                            .frame(width: 58, alignment: .leading)

                        Text(entry.payload)
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .listRowInsets(EdgeInsets(top: 3, leading: 10, bottom: 3, trailing: 10))
                }
                .listStyle(.plain)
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
}
