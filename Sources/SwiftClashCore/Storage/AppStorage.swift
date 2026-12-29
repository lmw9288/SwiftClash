import Foundation

public struct AppStorage: Sendable {
    public let baseDirectory: URL

    public var profilesDirectory: URL {
        baseDirectory.appendingPathComponent("profiles", isDirectory: true)
    }

    public var binDirectory: URL {
        baseDirectory.appendingPathComponent("bin", isDirectory: true)
    }

    public var stateFileURL: URL {
        baseDirectory.appendingPathComponent("app-state.json", isDirectory: false)
    }

    public var runtimeConfigURL: URL {
        baseDirectory.appendingPathComponent("runtime.yaml", isDirectory: false)
    }

    public var validationConfigURL: URL {
        baseDirectory.appendingPathComponent("runtime.validate.yaml", isDirectory: false)
    }

    public var pidFileURL: URL {
        baseDirectory.appendingPathComponent("mihomo.pid", isDirectory: false)
    }

    public var mihomoLogURL: URL {
        baseDirectory.appendingPathComponent("mihomo.log", isDirectory: false)
    }

    public var usageFileURL: URL {
        baseDirectory.appendingPathComponent("usage-stats.json", isDirectory: false)
    }

    public var installedMihomoURL: URL {
        binDirectory.appendingPathComponent("mihomo", isDirectory: false)
    }

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("SwiftClash", isDirectory: true)
        }
    }

    public func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: profilesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDirectory, withIntermediateDirectories: true)
    }

    public func loadState() -> AppPersistedState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stateFileURL.path) else {
            return AppPersistedState()
        }
        do {
            let data = try Data(contentsOf: stateFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AppPersistedState.self, from: data)
        } catch {
            return AppPersistedState()
        }
    }

    public func saveState(_ state: AppPersistedState) throws {
        try ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: stateFileURL, options: .atomic)
    }

    public func loadUsageStore() -> UsageStore {
        let fm = FileManager.default
        guard fm.fileExists(atPath: usageFileURL.path) else {
            return UsageStore()
        }
        do {
            let data = try Data(contentsOf: usageFileURL)
            return try JSONDecoder().decode(UsageStore.self, from: data)
        } catch {
            return UsageStore()
        }
    }

    public func saveUsageStore(_ store: UsageStore) throws {
        try ensureDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(store)
        try data.write(to: usageFileURL, options: .atomic)
    }

    public func profileFileURL(for profile: Profile) -> URL {
        profilesDirectory.appendingPathComponent(profile.localFileName, isDirectory: false)
    }

    public func saveProfileYAML(_ yaml: String, for profile: Profile) throws {
        try ensureDirectories()
        try yaml.write(to: profileFileURL(for: profile), atomically: true, encoding: .utf8)
    }

    public func loadProfileYAML(for profile: Profile) -> String? {
        let url = profileFileURL(for: profile)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public func deleteProfileYAML(for profile: Profile) {
        try? FileManager.default.removeItem(at: profileFileURL(for: profile))
    }

    public func writeRuntimeConfig(_ yaml: String) throws {
        try ensureDirectories()
        try yaml.write(to: runtimeConfigURL, atomically: true, encoding: .utf8)
    }

    public func writeValidationConfig(_ yaml: String) throws -> URL {
        try ensureDirectories()
        try yaml.write(to: validationConfigURL, atomically: true, encoding: .utf8)
        return validationConfigURL
    }

    public func readRuntimeConfig() -> String? {
        try? String(contentsOf: runtimeConfigURL, encoding: .utf8)
    }

    /// Locates the `mihomo` binary in priority order:
    /// 1. Custom setting path
    /// 2. App Bundle `Contents/Resources/mihomo`
    /// 3. `~/Library/Application Support/SwiftClash/bin/mihomo`
    /// 4. `/opt/homebrew/bin/mihomo`
    /// 5. `/usr/local/bin/mihomo`
    public func locateMihomoBinary(customPath: String = "") -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []

        let trimmedCustom = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            candidates.append((trimmedCustom as NSString).expandingTildeInPath)
        }

        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("mihomo").path {
            candidates.append(bundled)
        }

        candidates.append(installedMihomoURL.path)
        candidates.append("/opt/homebrew/bin/mihomo")
        candidates.append("/usr/local/bin/mihomo")
        candidates.append("/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo")
        candidates.append("/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo-alpha")

        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Seeds GeoIP/GeoSite databases into `baseDirectory` from bundled resources or
    /// an existing Clash Verge installation when missing (never overwrites existing files).
    public func seedGeoDatabasesIfMissing() {
        let fm = FileManager.default
        try? ensureDirectories()

        let fileNames = ["Country.mmdb", "geoip.dat", "geosite.dat", "ASN.mmdb"]
        var sourceDirs: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            sourceDirs.append(resourceURL)
        }
        sourceDirs.append(URL(fileURLWithPath: "/Applications/Clash Verge.app/Contents/Resources/resources", isDirectory: true))

        for name in fileNames {
            let dest = baseDirectory.appendingPathComponent(name, isDirectory: false)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            for dir in sourceDirs {
                let candidate = dir.appendingPathComponent(name, isDirectory: false)
                if fm.fileExists(atPath: candidate.path) {
                    try? fm.copyItem(at: candidate, to: dest)
                    break
                }
            }
        }
    }
}
