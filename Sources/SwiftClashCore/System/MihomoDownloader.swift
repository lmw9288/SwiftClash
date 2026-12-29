import Foundation

public enum MihomoDownloaderError: LocalizedError, Sendable {
    case releaseNotFound
    case assetNotFound(String)
    case downloadFailed(Int)
    case decompressFailed(String)

    public var errorDescription: String? {
        switch self {
        case .releaseNotFound:
            return "无法获取 MetaCubeX/mihomo 最新版本信息"
        case .assetNotFound(let arch):
            return "未找到匹配架构 (\(arch)) 的 macOS mihomo 安装包"
        case .downloadFailed(let code):
            return "下载 mihomo 失败 (HTTP \(code))"
        case .decompressFailed(let msg):
            return "解压 mihomo 失败: \(msg)"
        }
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let assets: [GitHubAsset]

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String

    private enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}

public enum MihomoDownloader {
    public static var currentArchToken: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    /// Downloads the latest `mihomo` binary from GitHub Releases into `destinationURL`.
    public static func downloadLatest(to destinationURL: URL) async throws -> String {
        let releaseURL = URL(string: "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")!
        var req = URLRequest(url: releaseURL)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("SwiftClash/0.1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw MihomoDownloaderError.releaseNotFound
        }

        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        let arch = currentArchToken
        let prefix = "mihomo-darwin-\(arch)-"

        // Prefer standard non-compatible gz build.
        let matching = release.assets.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".gz") }
        let asset = matching.first(where: { !$0.name.contains("compatible") && !$0.name.contains("go1") })
            ?? matching.first

        guard let asset, let downloadURL = URL(string: asset.browserDownloadURL) else {
            throw MihomoDownloaderError.assetNotFound(arch)
        }

        var dlReq = URLRequest(url: downloadURL)
        dlReq.timeoutInterval = 120
        dlReq.setValue("SwiftClash/0.1.0", forHTTPHeaderField: "User-Agent")
        let (gzData, dlResp) = try await URLSession.shared.data(for: dlReq)
        guard let dlHTTP = dlResp as? HTTPURLResponse, (200..<300).contains(dlHTTP.statusCode) else {
            let code = (dlResp as? HTTPURLResponse)?.statusCode ?? -1
            throw MihomoDownloaderError.downloadFailed(code)
        }

        let fm = FileManager.default
        let dir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let tmpGZ = dir.appendingPathComponent("mihomo-download-\(UUID().uuidString).gz")
        let tmpBin = dir.appendingPathComponent("mihomo-download-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: tmpGZ)
            try? fm.removeItem(at: tmpBin)
        }

        try gzData.write(to: tmpGZ)

        let gunzip = Process()
        gunzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        gunzip.arguments = ["-c", tmpGZ.path]

        fm.createFile(atPath: tmpBin.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: tmpBin)
        let errPipe = Pipe()
        gunzip.standardOutput = outHandle
        gunzip.standardError = errPipe

        try gunzip.run()
        gunzip.waitUntilExit()
        try outHandle.close()

        guard gunzip.terminationStatus == 0 else {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw MihomoDownloaderError.decompressFailed(err)
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmpBin.path)

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tmpBin, to: destinationURL)

        return release.tagName
    }
}
