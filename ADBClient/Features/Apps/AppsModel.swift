import Foundation

struct AppPackage: Identifiable, Hashable {
    let id: String
    var apkPath: String
    var isSystem: Bool
    var isEnabled: Bool
    var isInstalled: Bool
    /// Application label from the APK, filled in progressively (nil until read).
    var label: String?
    var versionName: String?
    var versionCode: Int?
    /// Size of the base APK in bytes.
    var apkSize: Int64?
    /// Launcher icon image data (PNG/WebP) from the APK, when readable.
    var iconData: Data?

    /// What the user recognizes the app by; package name until the label loads.
    var displayName: String {
        if let label, !label.isEmpty { return label }
        return id
    }
}

enum AppFilter: String, CaseIterable, Identifiable {
    case user = "User"
    case system = "System"
    case disabled = "Disabled"
    case uninstalled = "Removed"
    case all = "All"

    var id: String { rawValue }
    // Own table: "Disabled"/"Removed" are plural here but singular on the app tags.
    var title: String { NSLocalizedString(rawValue, tableName: "Filters", comment: "") }

    func matches(_ app: AppPackage) -> Bool {
        switch self {
        case .user: return app.isInstalled && !app.isSystem
        case .system: return app.isInstalled && app.isSystem
        case .disabled: return app.isInstalled && !app.isEnabled
        case .uninstalled: return !app.isInstalled
        case .all: return true
        }
    }
}

enum AppAction: String, Identifiable {
    case launch, forceStop, disable, enable, clearData, clearCache
    case uninstall, uninstallForUser, reinstallExisting, suspend, unsuspend

    var id: String { rawValue }

    var title: String {
        switch self {
        case .launch: return String(localized: "Launch")
        case .forceStop: return String(localized: "Force stop")
        case .disable: return String(localized: "Disable")
        case .enable: return String(localized: "Enable")
        case .clearData: return String(localized: "Clear data")
        case .clearCache: return String(localized: "Clear cache")
        case .uninstall: return String(localized: "Uninstall")
        case .uninstallForUser: return String(localized: "Uninstall for user (keep APK)")
        case .reinstallExisting: return String(localized: "Restore app")
        case .suspend: return String(localized: "Suspend")
        case .unsuspend: return String(localized: "Unsuspend")
        }
    }

    var icon: String {
        switch self {
        case .launch: return "play.fill"
        case .forceStop: return "stop.fill"
        case .disable: return "nosign"
        case .enable: return "checkmark.circle"
        case .clearData: return "trash"
        case .clearCache: return "sparkles"
        case .uninstall, .uninstallForUser: return "xmark.bin"
        case .reinstallExisting: return "arrow.uturn.backward"
        case .suspend: return "pause.circle"
        case .unsuspend: return "playpause"
        }
    }

    var isDestructive: Bool {
        [.clearData, .uninstall, .uninstallForUser, .disable].contains(self)
    }

    func command(for package: String) -> String {
        let p = package.shellQuoted
        switch self {
        case .launch: return "monkey -p \(p) -c android.intent.category.LAUNCHER 1"
        case .forceStop: return "am force-stop \(p)"
        case .disable: return "pm disable-user --user 0 \(p)"
        case .enable: return "pm enable \(p)"
        case .clearData: return "pm clear \(p)"
        case .clearCache: return "pm clear --cache-only \(p)"
        case .uninstall: return "pm uninstall \(p)"
        case .uninstallForUser: return "pm uninstall -k --user 0 \(p)"
        case .reinstallExisting: return "cmd package install-existing \(p)"
        case .suspend: return "pm suspend \(p)"
        case .unsuspend: return "pm unsuspend \(p)"
        }
    }

    static func available(for app: AppPackage) -> [AppAction] {
        guard app.isInstalled else { return [.reinstallExisting] }
        var actions: [AppAction] = [.launch, .forceStop, app.isEnabled ? .disable : .enable,
                                    .clearCache, .clearData, .suspend, .unsuspend]
        actions.append(contentsOf: app.isSystem ? [.uninstallForUser] : [.uninstall, .uninstallForUser])
        return actions
    }
}

struct AppDetails {
    struct Permission: Identifiable, Hashable {
        var id: String { name }
        let name: String
        var granted: Bool
    }

    struct Field: Identifiable, Hashable {
        var id: String { label }
        let label: String
        let value: String
    }

    var fields: [Field] = []
    var permissions: [Permission] = []

    static func parse(_ dump: String) -> AppDetails {
        let wanted: [(key: String, label: String)] = [
            ("versionName=", "Version"), ("versionCode=", "Version code"), ("minSdk=", "Min SDK"),
            ("targetSdk=", "Target SDK"), ("firstInstallTime=", "First installed"),
            ("lastUpdateTime=", "Last updated"), ("installerPackageName=", "Installed by"),
            ("dataDir=", "Data folder"), ("codePath=", "APK path"),
        ]
        var values: [String: String] = [:]
        var permissions: [Permission] = []
        var inRuntimePermissions = false

        for rawLine in dump.components(separatedBy: "\n") {
            let line = rawLine.trimmed
            if line == "runtime permissions:" {
                inRuntimePermissions = true
                continue
            }
            if inRuntimePermissions {
                if let range = line.range(of: ": granted=") {
                    let name = String(line[..<range.lowerBound])
                    let granted = line[range.upperBound...].hasPrefix("true")
                    if !permissions.contains(where: { $0.name == name }) {
                        permissions.append(Permission(name: name, granted: granted))
                    }
                    continue
                }
                inRuntimePermissions = false
            }
            for (key, _) in wanted where values[key] == nil {
                if line.hasPrefix(key) && (key.hasSuffix("Time=") || key.hasSuffix("Path=") || key == "dataDir=") {
                    values[key] = String(line.dropFirst(key.count))
                } else if let range = line.range(of: key), range.lowerBound == line.startIndex || line[line.index(before: range.lowerBound)] == " " {
                    values[key] = String(line[range.upperBound...].prefix { $0 != " " })
                }
            }
        }

        var details = AppDetails()
        details.fields = wanted.compactMap { item in values[item.key].map { Field(label: NSLocalizedString(item.label, comment: ""), value: $0) } }
        details.permissions = permissions.sorted { $0.name < $1.name }
        return details
    }
}

@MainActor
final class AppsModel: ObservableObject {
    struct EnrichProgress: Equatable {
        var done: Int
        var total: Int
    }

    @Published var packages: [AppPackage] = []
    @Published var isLoading = false
    @Published var error: String?
    @Published var notice: String?
    /// Label/icon backfill progress; nil when idle.
    @Published private(set) var enrichProgress: EnrichProgress?
    private var loadedFor: String?
    private var enrichTask: Task<Void, Never>?
    private var enrichGeneration = 0
    /// Apps waiting for label/icon backfill, in request order.
    private var enrichQueue: [AppPackage] = []
    /// Cache keys already queued or finished this load (no duplicates).
    private var enrichRequested: Set<String> = []
    /// Probe result for `unzip -p | base64` partial entry fetch, per endpoint.
    private var entryFetchProbe: (endpoint: String, available: Bool)?

    /// APKs larger than this are not pulled just for a label/icon.
    private static let maxMetadataAPKBytes: Int64 = 300 * 1024 * 1024

    func loadIfNeeded(_ manager: DeviceManager) async {
        guard loadedFor != manager.endpoint else { return }
        await load(manager)
    }

    func load(_ manager: DeviceManager) async {
        cancelEnrichment()
        isLoading = true
        defer { isLoading = false }
        do {
            let output = try await manager.shell(AppListCore.listCommand)
            packages = Self.parse(output)
            loadedFor = manager.endpoint
            applyCache()
            await fetchSizes(manager)
            // On-demand backfill: user apps first; other categories are
            // queued only when the user opens that filter or searches.
            requestEnrichment(for: packages.filter { AppFilter.user.matches($0) },
                              manager: manager)
        } catch {
            self.error = error.localizedDescription
        }
    }

    static func parse(_ output: String) -> [AppPackage] {
        AppListCore.parsePackages(output).map { entry in
            AppPackage(id: entry.packageName, apkPath: entry.apkPath,
                       isSystem: entry.isSystem, isEnabled: entry.isEnabled,
                       isInstalled: entry.isInstalled,
                       versionCode: entry.versionCode)
        }
    }

    // MARK: APK sizes

    /// Batched `stat` (50 paths per command) for base APK sizes.
    private func fetchSizes(_ manager: DeviceManager) async {
        let paths = packages.filter { $0.isInstalled && !$0.apkPath.isEmpty && $0.apkSize == nil }
            .map(\.apkPath)
        guard !paths.isEmpty else { return }
        var sizes: [String: Int64] = [:]
        for batchStart in stride(from: 0, to: paths.count, by: 50) {
            let batch = Array(paths[batchStart..<min(batchStart + 50, paths.count)])
            guard let output = try? await manager.shell(AppListCore.statCommand(paths: batch))
            else { continue }
            sizes.merge(AppListCore.parseStatOutput(output)) { _, new in new }
        }
        guard !sizes.isEmpty else { return }
        for index in packages.indices {
            if let size = sizes[packages[index].apkPath] {
                packages[index].apkSize = size
            }
        }
    }

    // MARK: Label / icon backfill

    /// Queues label/icon/versionName backfill for the given apps (the
    /// visible filter/search results). Cache hits never refetch. Up to
    /// three apps are read in parallel — each on its own ADB stream
    /// (AdbConnection serializes writes and guards its stream table).
    /// Progress counts only the current queue, not every package.
    func requestEnrichment(for apps: [AppPackage], manager: DeviceManager) {
        let fresh = apps.filter { app in
            app.isInstalled && !app.apkPath.isEmpty
                && (app.apkSize ?? 0) <= Self.maxMetadataAPKBytes
                && !enrichRequested.contains(cacheKey(for: app))
                && !isCacheFresh(for: app)
        }
        guard !fresh.isEmpty else { return }
        for app in fresh { enrichRequested.insert(cacheKey(for: app)) }
        enrichQueue.append(contentsOf: fresh)
        if enrichProgress == nil {
            enrichProgress = EnrichProgress(done: 0, total: fresh.count)
        } else {
            enrichProgress?.total += fresh.count
        }
        guard enrichTask == nil else { return }
        let endpoint = manager.endpoint
        let generation = enrichGeneration
        enrichTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<3 {
                    group.addTask { [weak self] in
                        while let self, !Task.isCancelled,
                              let next = await self.nextEnrichment(
                                  generation: generation, endpoint: endpoint, manager: manager) {
                            await self.enrich(next, manager: manager, generation: generation)
                            await self.enrichmentFinished(generation: generation)
                        }
                    }
                }
            }
            if let self, self.enrichGeneration == generation {
                self.enrichProgress = nil
                self.enrichTask = nil
            }
        }
    }

    private func nextEnrichment(generation: Int, endpoint: String,
                                manager: DeviceManager) -> AppPackage? {
        guard enrichGeneration == generation,
              manager.connection != nil, manager.endpoint == endpoint else { return nil }
        return enrichQueue.isEmpty ? nil : enrichQueue.removeFirst()
    }

    private func enrichmentFinished(generation: Int) {
        guard enrichGeneration == generation else { return }
        enrichProgress?.done += 1
    }

    private func cancelEnrichment() {
        enrichGeneration += 1
        enrichTask?.cancel()
        enrichTask = nil
        enrichProgress = nil
        enrichQueue = []
        enrichRequested = []
    }

    /// A cache entry counts as fresh only once versionName was checked
    /// (0.3.3 entries predate it and are refreshed once, via partial fetch).
    private func isCacheFresh(for app: AppPackage) -> Bool {
        cacheEntry(for: app)?.versionNameChecked == true
    }

    private func enrich(_ app: AppPackage, manager: DeviceManager, generation: Int) async {
        // Fast path: fetch only AndroidManifest.xml (+ resources.arsc when
        // references need it, + the icon entry) via `unzip -p | base64`.
        if await entryFetchAvailable(manager),
           let metadata = await partialMetadata(for: app, manager: manager) {
            guard enrichGeneration == generation else { return }
            apply(metadata, to: app)
            return
        }
        guard enrichGeneration == generation else { return }
        // Fallback: pull the whole APK once and parse it locally.
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("havalconnect-meta-\(UUID().uuidString).apk")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let apkPath = app.apkPath
        do {
            try await manager.sync { client in
                try client.pull(apkPath, to: temporary)
            }
        } catch {
            return  // transient pull failure: do not cache, retry next load
        }
        guard enrichGeneration == generation else { return }
        let metadata = await Task.detached(priority: .utility) {
            APKMetadataParser.parse(fileURL: temporary)
        }.value
        guard enrichGeneration == generation else { return }
        apply(metadata, to: app)
    }

    private func apply(_ metadata: APKMetadata, to app: AppPackage) {
        storeCache(metadata, for: app)
        if let index = packages.firstIndex(where: { $0.id == app.id }),
           packages[index].apkPath == app.apkPath,
           packages[index].versionCode == app.versionCode {
            packages[index].label = metadata.label
            packages[index].versionName = metadata.versionName
            packages[index].iconData = metadata.iconData
        }
    }

    private func entryFetchAvailable(_ manager: DeviceManager) async -> Bool {
        if let probe = entryFetchProbe, probe.endpoint == manager.endpoint {
            return probe.available
        }
        let output = (try? await manager.shell(AppListCore.entryFetchProbeCommand)) ?? ""
        let available = AppListCore.entryFetchAvailable(probeOutput: output)
        entryFetchProbe = (manager.endpoint, available)
        return available
    }

    /// Manifest-first partial fetch. Nil (→ whole-APK fallback) when the
    /// manifest cannot be fetched/parsed or yields no label. A missing
    /// icon alone does not fall back; the initial avatar covers it.
    private func partialMetadata(for app: AppPackage,
                                 manager: DeviceManager) async -> APKMetadata? {
        guard let manifestData = await fetchEntry("AndroidManifest.xml", of: app,
                                                  manager: manager, maxBytes: 4 << 20)
        else { return nil }
        var info = APKMetadataParser.parseManifest(manifestData: manifestData,
                                                   resourcesData: nil)
        var resourcesData: Data?
        if info.label == nil || info.versionName == nil || info.iconPath == nil {
            resourcesData = await fetchEntry("resources.arsc", of: app,
                                             manager: manager, maxBytes: 32 << 20)
            if let resourcesData {
                info = APKMetadataParser.parseManifest(manifestData: manifestData,
                                                       resourcesData: resourcesData)
            }
        }
        guard info.label != nil else { return nil }
        var metadata = APKMetadata(label: info.label, versionName: info.versionName,
                                   iconData: nil)
        if var path = info.iconPath {
            for _ in 0..<4 {
                let lower = path.lowercased()
                if lower.hasSuffix(".png") || lower.hasSuffix(".webp")
                    || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
                    metadata.iconData = await fetchEntry(path, of: app, manager: manager,
                                                         maxBytes: 8 << 20)
                    break
                }
                guard lower.hasSuffix(".xml"),
                      let xmlData = await fetchEntry(path, of: app, manager: manager,
                                                     maxBytes: 1 << 20)
                else { break }
                if resourcesData == nil {
                    resourcesData = await fetchEntry("resources.arsc", of: app,
                                                     manager: manager, maxBytes: 32 << 20)
                }
                guard let next = APKMetadataParser.adaptiveIconPath(
                    xmlData: xmlData, resourcesData: resourcesData) else { break }
                path = next
            }
        }
        return metadata
    }

    private func fetchEntry(_ entry: String, of app: AppPackage,
                            manager: DeviceManager, maxBytes: Int) async -> Data? {
        guard let output = try? await manager.shell(
            AppListCore.entryExtractCommand(apkPath: app.apkPath, entry: entry))
        else { return nil }
        return AppListCore.decodeBase64Output(output, maxBytes: maxBytes)
    }

    // MARK: Metadata cache (Application Support)

    private struct CachedMetadata: Codable {
        var label: String?
        var versionName: String?
        /// False/nil in pre-0.3.4 caches: refreshed once for versionName.
        var versionNameChecked: Bool?
        var iconFilename: String?
    }

    private var cache: [String: CachedMetadata]?
    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        return base.appendingPathComponent("app-metadata", isDirectory: true)
    }

    private func loadCacheIfNeeded() {
        guard cache == nil else { return }
        let file = cacheDirectory.appendingPathComponent("metadata.json")
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([String: CachedMetadata].self, from: data) {
            cache = decoded
        } else {
            cache = [:]
        }
    }

    private func cacheKey(for app: AppPackage) -> String {
        AppListCore.cacheKey(packageName: app.id, versionCode: app.versionCode,
                             apkPath: app.apkPath)
    }

    private func cacheEntry(for app: AppPackage) -> CachedMetadata? {
        loadCacheIfNeeded()
        return cache?[cacheKey(for: app)]
    }

    private func applyCache() {
        loadCacheIfNeeded()
        for index in packages.indices {
            guard let entry = cache?[cacheKey(for: packages[index])] else { continue }
            packages[index].label = entry.label
            packages[index].versionName = entry.versionName
            if let filename = entry.iconFilename {
                packages[index].iconData = try? Data(
                    contentsOf: cacheDirectory.appendingPathComponent(filename))
            }
        }
    }

    private func storeCache(_ metadata: APKMetadata, for app: AppPackage) {
        loadCacheIfNeeded()
        let key = cacheKey(for: app)
        var entry = CachedMetadata(label: metadata.label,
                                   versionName: metadata.versionName,
                                   versionNameChecked: true, iconFilename: nil)
        try? FileManager.default.createDirectory(at: cacheDirectory,
                                                 withIntermediateDirectories: true)
        if let iconData = metadata.iconData {
            let filename = Self.stableHash(key) + ".img"
            if (try? iconData.write(to: cacheDirectory.appendingPathComponent(filename))) != nil {
                entry.iconFilename = filename
            }
        }
        cache?[key] = entry
        if let data = try? JSONEncoder().encode(cache ?? [:]) {
            try? data.write(to: cacheDirectory.appendingPathComponent("metadata.json"),
                            options: [.atomic])
        }
    }

    /// FNV-1a hex digest, only used to name icon cache files.
    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// Runs an action and returns the command output to show to the user.
    func perform(_ action: AppAction, on app: AppPackage, manager: DeviceManager) async -> String {
        do {
            let output = try await manager.shell(action.command(for: app.id)).trimmed
            if action == .clearCache && !output.contains("Success") {
                return String(localized:
                    "This device does not support clearing the cache of a single app (requires Android 14+).\nUse \"Trim cache of all apps\" from the menu instead.\n\n\(output)")
            }
            if [.disable, .enable, .uninstall, .uninstallForUser, .reinstallExisting].contains(action) {
                await load(manager)
            }
            return output.isEmpty ? String(localized: "Done.") : output
        } catch {
            return error.localizedDescription
        }
    }

    func trimAllCaches(manager: DeviceManager) async {
        do {
            let output = try await manager.shell("pm trim-caches 999G").trimmed
            notice = output.isEmpty ? String(localized: "Cache of all apps trimmed.") : output
        } catch {
            self.error = error.localizedDescription
        }
    }

    func details(for app: AppPackage, manager: DeviceManager) async throws -> AppDetails {
        AppDetails.parse(try await manager.shell("dumpsys package \(app.id.shellQuoted)"))
    }

    func setPermission(_ permission: String, granted: Bool, app: AppPackage, manager: DeviceManager) async throws -> String {
        let verb = granted ? "grant" : "revoke"
        return try await manager.shell("pm \(verb) \(app.id.shellQuoted) \(permission.shellQuoted)").trimmed
    }

    /// Pulls base and split APKs into Documents/APK/<package>.
    func extractAPKs(of app: AppPackage, manager: DeviceManager) async throws -> [URL] {
        let output = try await manager.shell("pm path \(app.id.shellQuoted)")
        let paths = output.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let text = String(line).trimmed
            return text.hasPrefix("package:") ? String(text.dropFirst("package:".count)) : nil
        }
        guard !paths.isEmpty else { throw AdbError.commandFailed(String(localized: "APK path not found.")) }
        let folder = LocalFiles.directory("APK").appendingPathComponent(app.id, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let single = paths.count == 1
        let packageName = app.id
        return try await manager.sync { client in
            try paths.map { remote in
                let name = single ? "\(packageName).apk" : (remote as NSString).lastPathComponent
                let destination = folder.appendingPathComponent(name)
                try client.pull(remote, to: destination)
                return destination
            }
        }
    }
}
