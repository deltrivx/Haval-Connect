import Foundation

struct InstallTaskItem: Identifiable {
    enum Kind { case onlineDownload, installFiles }
    let id = UUID()
    var kind: Kind
    var title: String
    var state: InstallTaskState = .queued
    var detail: String = ""
    var progress: Double?
    var fileURLs: [URL] = []
    var mode: LocalInstallMode = .splitGroup
    var sourceURLString: String?
    var sha256: String?
    var rawOutput: String?
    var cancelToken = InstallCancelToken()
}

@MainActor
final class InstallModel: ObservableObject {
    @Published var input: String = ""
    @Published private(set) var candidates: [InstallCandidate] = []
    @Published private(set) var candidateFilter: String = ""
    @Published private(set) var isResolving = false
    @Published private(set) var tasks: [InstallTaskItem] = []
    @Published private(set) var history = InstallHistory()
    @Published private(set) var downloadedFiles: [URL] = []
    @Published var options = InstallOptions()
    @Published var error: String?
    @Published var notice: String?

    private let resolver = GitHubResolver()
    private var downloader: APKDownloader?
    private var isProcessingQueue = false
    private weak var manager: DeviceManager?

    var visibleCandidates: [InstallCandidate] {
        let filtered = candidateFilter.isEmpty ? candidates
            : candidates.filter { $0.filename.localizedCaseInsensitiveContains(candidateFilter) }
        return Array(filtered.prefix(30))
    }

    func setCandidateFilter(_ value: String) { candidateFilter = value }

    func attach(manager: DeviceManager) {
        self.manager = manager
        loadHistory()
        refreshDownloads()
    }

    // MARK: History persistence (Application Support, sanitized)

    private var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("install_history.json")
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? JSONDecoder().decode(InstallHistory.self, from: data) else { return }
        history = decoded
    }

    private func saveHistory() {
        let dir = historyURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? data.write(to: historyURL, options: [.atomic])
    }

    func deleteHistory(id: UUID) {
        history.remove(id: id)
        saveHistory()
    }

    func clearHistory() {
        history.clear()
        saveHistory()
    }

    func useHistoryItem(_ item: InstallHistoryItem) {
        input = item.urlString
    }

    // MARK: Downloads folder

    var downloadsDirectory: URL { LocalFiles.directory("Downloads") }

    func refreshDownloads() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: downloadsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        downloadedFiles = files.filter { $0.pathExtension.lowercased() == "apk" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func deleteDownload(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        refreshDownloads()
    }

    // MARK: Resolve

    func resolve() async {
        let raw = input
        isResolving = true
        defer { isResolving = false }
        do {
            let parsed = try InstallInputParser.parse(raw)
            let isGitHub: Bool
            switch parsed {
            case .directAPK(let url):
                isGitHub = false
                candidates = [InstallCandidate(
                    filename: APKValidator.sanitizedFilename(url.lastPathComponent),
                    size: nil, sourceLabel: url.host ?? "", downloadURL: url)]
            case .github(let owner, let repo, let tag, let branch):
                isGitHub = true
                candidates = try await resolver.resolve(owner: owner, repo: repo, tag: tag, branch: branch)
            }
            history.record(rawURL: raw, isGitHub: isGitHub,
                           title: InstallInputParser.title(for: parsed, raw: raw), result: nil)
            saveHistory()
            if candidates.isEmpty { throw InstallCoreError.noCandidates }
        } catch {
            recordFailure(rawURL: raw)
            self.error = error.localizedDescription
        }
    }

    private func recordFailure(rawURL: String) {
        guard let parsed = try? InstallInputParser.parse(rawURL) else { return }
        let isGitHub: Bool
        if case .github = parsed { isGitHub = true } else { isGitHub = false }
        history.record(rawURL: rawURL, isGitHub: isGitHub,
                       title: InstallInputParser.title(for: parsed, raw: rawURL), result: .failure)
        saveHistory()
    }

    // MARK: Enqueue

    func downloadAndInstall(_ candidate: InstallCandidate) {
        var task = InstallTaskItem(kind: .onlineDownload, title: candidate.filename)
        task.sourceURLString = candidate.downloadURL.absoluteString
        task.detail = candidate.sourceLabel
        tasks.insert(task, at: 0)
        processQueue()
    }

    func installLocal(files: [URL], mode: LocalInstallMode) {
        guard !files.isEmpty else { return }
        var task = InstallTaskItem(kind: .installFiles,
                                   title: files.map(\.lastPathComponent).joined(separator: ", "))
        task.fileURLs = files
        task.mode = mode
        tasks.insert(task, at: 0)
        processQueue()
    }

    func installDownloaded(_ url: URL) {
        installLocal(files: [url], mode: .splitGroup)
    }

    func cancelTask(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[index].cancelToken.cancel()
        if tasks[index].state == .downloading { downloader?.cancel() }
        if tasks[index].state == .queued {
            tasks[index].state = .cancelled
            tasks[index].detail = String(localized: "Cancelled.")
        }
    }

    func clearFinishedTasks() {
        tasks.removeAll { $0.state.isTerminal }
    }

    // MARK: Queue

    private func processQueue() {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        Task { @MainActor in
            while let next = tasks.last(where: { $0.state == .queued }) {
                await perform(taskID: next.id)
            }
            isProcessingQueue = false
        }
    }

    private func update(_ id: UUID, _ mutate: (inout InstallTaskItem) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[index])
    }

    private func perform(taskID: UUID) async {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return }
        do {
            switch task.kind {
            case .onlineDownload:
                try await performOnline(taskID: taskID)
            case .installFiles:
                try await performInstall(taskID: taskID, files: task.fileURLs, mode: task.mode)
            }
        } catch let error as InstallCoreError where error == .cancelled {
            update(taskID) { $0.state = .cancelled; $0.detail = String(localized: "Cancelled."); $0.progress = nil }
        } catch {
            update(taskID) {
                $0.state = .failure
                $0.detail = error.localizedDescription
                $0.rawOutput = error.localizedDescription
                $0.progress = nil
            }
            if let source = task.sourceURLString {
                history.updateResult(rawURL: source, result: .failure)
                saveHistory()
            }
        }
    }

    private func performOnline(taskID: UUID) async throws {
        guard let task = tasks.first(where: { $0.id == taskID }),
              let source = task.sourceURLString, let url = URL(string: source) else {
            throw InstallCoreError.invalidURL
        }
        // Free-space precheck (best effort).
        if let values = try? downloadsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage, available < 100 * 1024 * 1024 {
            throw AdbError.invalidArgument(String(localized: "Not enough free space on this device to download."))
        }
        update(taskID) { $0.state = .downloading; $0.progress = 0 }
        let downloader = APKDownloader()
        self.downloader = downloader
        let file = try await downloader.download(url: url, to: downloadsDirectory) { [weak self] sent, total in
            Task { @MainActor in
                self?.update(taskID) {
                    $0.progress = total > 0 ? Double(sent) / Double(total) : nil
                    $0.detail = "\(sent.byteString) / \(total > 0 ? total.byteString : "—")"
                }
            }
        }
        self.downloader = nil
        refreshDownloads()
        update(taskID) { $0.state = .verifying; $0.progress = nil; $0.fileURLs = [file] }
        try APKValidator.validate(fileURL: file)
        let hash = try APKValidator.sha256Hex(fileURL: file)
        update(taskID) { $0.sha256 = hash }
        history.updateResult(rawURL: source, result: .downloadedOnly)
        saveHistory()
        guard let manager, manager.connection != nil else {
            update(taskID) {
                $0.state = .downloadedOnly
                $0.detail = String(localized: "Downloaded. Connect the head unit to install.")
            }
            return
        }
        try await performInstall(taskID: taskID, files: [file], mode: .splitGroup)
        history.updateResult(rawURL: source, result: .success)
        saveHistory()
    }

    private func performInstall(taskID: UUID, files: [URL], mode: LocalInstallMode) async throws {
        guard let manager else { throw AdbError.notConnected }
        guard manager.connection != nil else {
            throw AdbError.invalidArgument(String(localized: "No device connected. Connect the head unit first."))
        }
        for file in files { try APKValidator.validate(fileURL: file) }
        guard let token = tasks.first(where: { $0.id == taskID })?.cancelToken else { return }
        let flags = options.flags
        var outputs: [String] = []
        update(taskID) { $0.state = .pushing; $0.progress = 0 }
        let groups: [[URL]] = mode == .splitGroup ? [files] : files.map { [$0] }
        for group in groups {
            let output = try await manager.installStructured(files: group, flags: flags, cancelToken: token) { [weak self] progress in
                Task { @MainActor in
                    self?.update(taskID) {
                        $0.state = progress.phase == .pushing ? .pushing : .installing
                        $0.progress = progress.fraction
                        $0.detail = progress.label
                    }
                }
            }
            outputs.append(output)
        }
        update(taskID) {
            $0.state = .success
            $0.progress = nil
            $0.detail = String(localized: "Success")
            $0.rawOutput = outputs.joined(separator: "\n")
        }
    }
}
