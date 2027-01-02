import AppKit
import SwiftClashCore
import SwiftUI
import UniformTypeIdentifiers

struct ProfilesView: View {
    @Bindable var state: AppState
    @State private var showAddURLSheet = false
    @State private var editingProfile: Profile?
    @State private var yamlEditingProfile: Profile?
    @State private var yamlDraft = ""
    @State private var showRuntimePreview = false
    @State private var runtimePreviewText = ""
    @State private var profilePendingDelete: Profile?

    private var hasRemoteProfiles: Bool {
        state.profiles.contains(where: \.isRemote)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    showAddURLSheet = true
                } label: {
                    Label("添加订阅链接", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    importSubscriptionFromClipboard()
                } label: {
                    Label("粘贴订阅", systemImage: "doc.on.clipboard")
                }
                .help("直接从剪贴板读取 http/https 订阅链接并添加")

                Button {
                    importLocalYAML()
                } label: {
                    Label("导入本地 YAML", systemImage: "square.and.arrow.down")
                }

                if hasRemoteProfiles {
                    Button {
                        Task { await state.refreshAllProfiles() }
                    } label: {
                        if state.isRefreshingProfile {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("全部更新", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(state.isRefreshingProfile)
                    .help("依次更新所有远程订阅")
                }

                Spacer()

                Picker("自动更新", selection: Binding(
                    get: { ProfileAutoUpdateInterval(rawValue: state.settings.profileAutoUpdateHours) ?? .disabled },
                    set: { state.setProfileAutoUpdateHours($0.rawValue) }
                )) {
                    ForEach(ProfileAutoUpdateInterval.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .frame(width: 155)
                .help("定时在后台自动更新所有远程订阅")

                Button {
                    runtimePreviewText = state.compileCurrentConfig()
                    showRuntimePreview = true
                } label: {
                    Label("查看编译结果", systemImage: "doc.plaintext")
                }
            }
            .padding(14)

            Divider()

            if state.profiles.isEmpty {
                ContentUnavailableView(
                    "尚未添加订阅",
                    systemImage: "doc.badge.plus",
                    description: Text("支持远程 Clash / Mihomo 订阅链接或本地 YAML 文件。")
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(state.profiles) { profile in
                            profileCard(profile)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .sheet(isPresented: $showAddURLSheet) {
            AddProfileSheet { name, url, viaProxy in
                Task { await state.addProfileFromURL(name: name, url: url, viaProxy: viaProxy) }
            }
        }
        .sheet(item: $editingProfile) { profile in
            EditProfileSheet(profile: profile) { newName, newURL, refreshAfter in
                Task {
                    await state.updateProfile(
                        id: profile.id,
                        name: newName,
                        url: newURL,
                        refreshAfter: refreshAfter
                    )
                }
            }
        }
        .sheet(item: $yamlEditingProfile) { profile in
            EditProfileYAMLSheet(profileName: profile.name, yaml: $yamlDraft) { content in
                await state.saveProfileYAMLContent(profileId: profile.id, yaml: content)
            }
        }
        .sheet(isPresented: $showRuntimePreview) {
            RuntimePreviewSheet(yaml: runtimePreviewText)
        }
        .confirmationDialog(
            "确定删除订阅「\(profilePendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { profilePendingDelete != nil },
                set: { if !$0 { profilePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除订阅", role: .destructive) {
                if let profile = profilePendingDelete {
                    profilePendingDelete = nil
                    Task { await state.deleteProfile(profile) }
                }
            }
            Button("取消", role: .cancel) {
                profilePendingDelete = nil
            }
        } message: {
            Text("会同时移除本地保存的 YAML 配置文件，此操作不可撤销。")
        }
    }

    private func profileCard(_ profile: Profile) -> some View {
        let isActive = state.activeProfile?.id == profile.id
        let isRefreshing = state.refreshingProfileIds.contains(profile.id)
        let lastError = state.profileErrors[profile.id]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.headline)
                        if isActive {
                            SCBadgePill(text: "使用中", color: .accentColor)
                        }
                        if let nodeCount = profile.nodeCount, nodeCount > 0 {
                            SCBadgePill(text: "\(nodeCount) 节点", color: .secondary)
                        }
                        if let info = profile.subscriptionInfo, info.total > 0 {
                            let pct = Int((1.0 - info.usageRatio) * 100)
                            SCBadgePill(text: "剩余 \(pct)%", color: pct < 15 ? .red : .green)
                        }
                        if let days = profile.subscriptionInfo?.daysUntilExpire() {
                            if days <= 0 {
                                SCBadgePill(text: "已过期", color: .red)
                            } else if days <= 7 {
                                SCBadgePill(text: "剩 \(days) 天", color: .orange)
                            }
                        }
                    }
                    Text(profile.url ?? "本地 YAML 文件")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if !isActive {
                    Button("启用") {
                        Task { await state.switchProfile(profile) }
                    }
                    .controlSize(.small)
                }

                if profile.isRemote {
                    Button {
                        Task { await state.refreshProfile(profile) }
                    } label: {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("更新", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)
                    .disabled(isRefreshing)
                }

                Menu {
                    if profile.isRemote {
                        Button {
                            Task { await state.refreshProfile(profile, viaProxy: true) }
                        } label: {
                            Label("通过本地代理更新", systemImage: "network")
                        }
                        .disabled(isRefreshing || !state.coreStatus.isRunning)

                        Button {
                            if let url = profile.url {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url, forType: .string)
                                state.showToast("已复制订阅链接")
                            }
                        } label: {
                            Label("复制订阅链接", systemImage: "link")
                        }

                        Divider()
                    }

                    Button {
                        editingProfile = profile
                    } label: {
                        Label("编辑名称 / 链接", systemImage: "pencil")
                    }

                    Button {
                        yamlDraft = state.loadProfileYAML(for: profile)
                        yamlEditingProfile = profile
                    } label: {
                        Label("查看 / 编辑原始 YAML", systemImage: "doc.text.magnifyingglass")
                    }

                    Button {
                        state.revealProfileInFinder(profile)
                    } label: {
                        Label("在 Finder 中显示", systemImage: "folder")
                    }

                    Divider()

                    Button(role: .destructive) {
                        profilePendingDelete = profile
                    } label: {
                        Label("删除订阅", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("更多操作")
            }

            if let lastError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(lastError)
                        .lineLimit(2)
                        .foregroundStyle(.red)
                    Spacer()
                    if profile.isRemote {
                        Button("重试") {
                            Task { await state.refreshProfile(profile) }
                        }
                        .controlSize(.mini)
                        if state.coreStatus.isRunning {
                            Button("走代理重试") {
                                Task { await state.refreshProfile(profile, viaProxy: true) }
                            }
                            .controlSize(.mini)
                        }
                    }
                }
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.08)))
            }

            if let info = profile.subscriptionInfo, info.total > 0 {
                VStack(spacing: 4) {
                    ProgressView(value: info.usageRatio)
                        .tint(info.usageRatio > 0.85 ? .red : .accentColor)
                    HStack {
                        Text("已用 \(ByteFormatter.formatBytes(info.used)) / 总量 \(ByteFormatter.formatBytes(info.total))（剩余 \(ByteFormatter.formatBytes(info.remaining))）")
                        Spacer()
                        if let expire = info.expireDate {
                            let suffix = info.daysUntilExpire().map { $0 > 0 ? "（剩 \($0) 天）" : "（已过期）" } ?? ""
                            Text("到期: \(expire.formatted(date: .abbreviated, time: .omitted))\(suffix)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Text("更新于 \(profile.updatedAt.formatted(.relative(presentation: .named)))")
                    .help(profile.updatedAt.formatted(date: .abbreviated, time: .standard))
                if let groupCount = profile.groupCount, groupCount > 0 {
                    Text("· \(groupCount) 策略组")
                }
                if let ruleCount = profile.ruleCount, ruleCount > 0 {
                    Text("· \(ruleCount) 规则")
                }
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: SCTheme.cardRadius)
                .fill(isActive ? SCTheme.accentTint.opacity(0.65) : SCTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SCTheme.cardRadius)
                .strokeBorder(isActive ? SCTheme.accentHairline : SCTheme.hairline, lineWidth: isActive ? 1.1 : 0.75)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 4, y: 1)
        .contentShape(Rectangle())
        .onTapGesture {
            if !isActive {
                Task { await state.switchProfile(profile) }
            }
        }
    }

    private func importSubscriptionFromClipboard() {
        let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = raw.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else {
            state.showToast("剪贴板中没有有效的 http/https 订阅链接")
            return
        }
        Task { await state.addProfileFromURL(name: "", url: raw) }
    }

    private func importLocalYAML() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "yaml") ?? .plainText,
            UTType(filenameExtension: "yml") ?? .plainText,
            .plainText
        ]
        if panel.runModal() == .OK, let url = panel.url {
            Task { await state.importLocalProfile(from: url) }
        }
    }
}

private struct AddProfileSheet: View {
    let onAdd: (String, String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var viaProxy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加远程订阅")
                .font(.headline)

            Form {
                TextField("名称（可留空自动识别）", text: $name)
                HStack(spacing: 8) {
                    TextField("订阅链接 (https://...)", text: $url)
                        .onSubmit {
                            guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            onAdd(name, url, viaProxy)
                            dismiss()
                        }
                    Button("粘贴") {
                        if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !text.isEmpty {
                            url = text
                        }
                    }
                    .controlSize(.small)
                }
                Toggle("通过本地代理拉取订阅", isOn: $viaProxy)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("下载并添加") {
                    onAdd(name, url, viaProxy)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

private struct EditProfileSheet: View {
    let profile: Profile
    let onSave: (String, String?, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var refreshAfter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑订阅信息")
                .font(.headline)

            Form {
                TextField("名称", text: $name)
                HStack(spacing: 8) {
                    TextField("订阅链接（留空则为本地配置）", text: $url)
                    Button("粘贴") {
                        if let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !text.isEmpty {
                            url = text
                        }
                    }
                    .controlSize(.small)
                }
                if !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Toggle("保存后立即重新拉取订阅", isOn: $refreshAfter)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(name, trimmedURL.isEmpty ? nil : trimmedURL, refreshAfter)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear {
            name = profile.name
            url = profile.url ?? ""
        }
    }
}

private struct EditProfileYAMLSheet: View {
    let profileName: String
    @Binding var yaml: String
    let onSave: (String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("编辑配置 YAML — \(profileName)")
                    .font(.headline)
                Spacer()
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(yaml, forType: .string)
                }
                Button("取消") { dismiss() }
                Button {
                    isSaving = true
                    Task {
                        let ok = await onSave(yaml)
                        isSaving = false
                        if ok { dismiss() }
                    }
                } label: {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("校验并保存")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
            }

            TextEditor(text: $yaml)
                .font(.system(.caption, design: .monospaced))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
        }
        .padding(16)
        .frame(width: 720, height: 540)
    }
}

private struct RuntimePreviewSheet: View {
    let yaml: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("编译后的 runtime.yaml 预览")
                    .font(.headline)
                Spacer()
                Button("导出 YAML...") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "swiftclash-runtime.yaml"
                    if panel.runModal() == .OK, let url = panel.url {
                        try? yaml.write(to: url, atomically: true, encoding: .utf8)
                    }
                }
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(yaml, forType: .string)
                }
                Button("关闭") { dismiss() }
            }

            ScrollView {
                Text(yaml)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
        .padding(16)
        .frame(width: 680, height: 520)
    }
}
