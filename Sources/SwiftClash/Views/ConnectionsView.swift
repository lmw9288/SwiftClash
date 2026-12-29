import SwiftClashCore
import SwiftUI

struct ConnectionsView: View {
    @Bindable var state: AppState
    @State private var searchText = ""

    private var filteredConnections: [MihomoConnection] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return state.connections }
        return state.connections.filter { conn in
            conn.displayHost.lowercased().contains(query)
                || conn.displayProcess.lowercased().contains(query)
                || conn.rule.lowercased().contains(query)
                || conn.rulePayload.lowercased().contains(query)
                || conn.chainSummary.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("搜索域名 / 进程 / 规则...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)

                Text("活跃: \(filteredConnections.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("总上传: \(ByteFormatter.formatBytes(state.totalUpload))")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("总下载: \(ByteFormatter.formatBytes(state.totalDownload))")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button(role: .destructive) {
                    Task { await state.closeAllConnections() }
                } label: {
                    Label("全部断开", systemImage: "xmark.circle")
                }
                .disabled(state.connections.isEmpty)
            }
            .padding(14)

            Divider()

            if filteredConnections.isEmpty {
                ContentUnavailableView(
                    "暂无活跃连接",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("产生网络请求后，右键任意连接即可一键添加代理 / 直连 / 拒绝规则。")
                )
            } else {
                Table(filteredConnections) {
                    TableColumn("目标主机") { conn in
                        Text(conn.displayHost)
                            .lineLimit(1)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 180, ideal: 240)

                    TableColumn("进程") { conn in
                        Text(conn.displayProcess)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 80, ideal: 110)

                    TableColumn("规则") { conn in
                        Text(conn.rulePayload.isEmpty ? conn.rule : "\(conn.rule)(\(conn.rulePayload))")
                            .lineLimit(1)
                            .font(.caption)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 110, ideal: 160)

                    TableColumn("代理链") { conn in
                        Text(conn.chainSummary)
                            .lineLimit(1)
                            .font(.caption)
                            .contextMenu { connectionContextMenu(conn) }
                    }
                    .width(min: 120, ideal: 180)

                    TableColumn("上传") { conn in
                        Text(ByteFormatter.formatBytes(conn.upload))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(75)

                    TableColumn("下载") { conn in
                        Text(ByteFormatter.formatBytes(conn.download))
                            .font(.system(.caption, design: .monospaced))
                    }
                    .width(75)

                    TableColumn("操作") { conn in
                        Button {
                            Task { await state.closeConnection(id: conn.id) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("断开此连接")
                    }
                    .width(44)
                }
            }
        }
    }

    @ViewBuilder
    private func connectionContextMenu(_ conn: MihomoConnection) -> some View {
        let host = conn.displayHost
        if host != "-" {
            let preferredTarget = state.orderedGroupNames.first ?? "PROXY"
            Button("域名始终代理 (\(preferredTarget))") {
                Task { await state.addQuickRuleFromConnection(host: host, target: preferredTarget, type: .domainSuffix) }
            }
            Button("域名始终直连 (DIRECT)") {
                Task { await state.addQuickRuleFromConnection(host: host, target: "DIRECT", type: .domainSuffix) }
            }
            Button("拒绝该域名 (REJECT)") {
                Task { await state.addQuickRuleFromConnection(host: host, target: "REJECT", type: .domainSuffix) }
            }
        }

        let proc = conn.displayProcess
        if proc != "-" {
            Divider()
            let preferredTarget = state.orderedGroupNames.first ?? "PROXY"
            Button("进程始终代理 (\(proc))") {
                Task { await state.addQuickRuleFromConnection(host: proc, target: preferredTarget, type: .processName) }
            }
            Button("进程始终直连 (\(proc))") {
                Task { await state.addQuickRuleFromConnection(host: proc, target: "DIRECT", type: .processName) }
            }
        }

        Divider()
        Button("断开连接", role: .destructive) {
            Task { await state.closeConnection(id: conn.id) }
        }
    }
}
