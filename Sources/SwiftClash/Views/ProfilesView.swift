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
            AddProfileSheet { name, url in
                Task { await state.addProfileFromURL(name: name, url: url) }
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
    }

    private func profileCard(_ profile: Profile) -> some View {
        let isActive = state.activeProfile?.id == profile.id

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
                        if let info = profile.subscriptionInfo, info.total > 0 {
                            let pct = Int((1.0 - info.usageRatio) * 100)
                            SCBadgePill(text: "剩余 \(pct)%", color: pct < 15 ? .red : .green)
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
                        if state.isRefreshingProfile {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("更新", systemImage: "arrow.clockwise")
                        }
                    }
                    .controlSize(.small)

                    Button {
                        if let url = profile.url {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url, forType: .string)
                            state.showToast("已复制订阅链接")
                        }
                    } label: {
                        Image(systemName: "link")
                    }
                    .buttonStyle(.borderless)
                    .help("复制订阅链接")
                }

                Button {
                    editingProfile = profile
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help("编辑名称或订阅链接")

                Button {
                    yamlDraft = state.loadProfileYAML(for: profile)
                    yamlEditingProfile = profile
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("查看 / 编辑原始 YAML")

                Button(role: .destructive) {
                    Task { await state.deleteProfile(profile) }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("删除订阅")
            }

            if let info = profile.subscriptionInfo, info.total > 0 {
                VStack(spacing: 4) {
                    ProgressView(value: info.usageRatio)
                        .tint(info.usageRatio > 0.85 ? .red : .accentColor)
                    HStack {
                        Text("已用 \(ByteFormatter.formatBytes(info.used)) / 总量 \(ByteFormatter.formatBytes(info.total))（剩余 \(ByteFormatter.formatBytes(info.remaining))）")
                        Spacer()
                        if let expire = info.expireDate {
                            Text("到期: \(expire.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            Text("更新于: \(profile.updatedAt.formatted(date: .abbreviated, time: .shortened))")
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
    let onAdd: (String, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""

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
                            onAdd(name, url)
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
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("下载并添加") {
                    onAdd(name, url)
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
