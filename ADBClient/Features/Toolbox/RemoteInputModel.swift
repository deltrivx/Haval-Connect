import Foundation

/// Remote input state machine: detect ADBKeyBoard on the head unit, install +
/// enable + switch to it on demand (remembering the original IME), restore the
/// original IME afterwards, and deliver text / editing keys as broadcasts.
@MainActor
final class RemoteInputModel: ObservableObject {
    @Published private(set) var status = RemoteInputCore.IMEStatus()
    @Published private(set) var statusLoaded = false
    @Published private(set) var isBusy = false
    /// Human-readable current step while preparing (downloading/installing/…).
    @Published private(set) var stepLabel: String?
    @Published private(set) var downloadFraction: Double?
    @Published var error: String?
    @Published var notice: String?

    /// The head unit's IME before we switched, persisted so restore works
    /// across app relaunches. Empty means nothing recorded yet.
    @Published private(set) var originalIME: String {
        didSet { UserDefaults.standard.set(originalIME, forKey: Self.originalIMEKey) }
    }
    private static let originalIMEKey = "remoteInputOriginalIME"

    private weak var manager: DeviceManager?
    private let downloader = APKDownloader()

    init() {
        originalIME = UserDefaults.standard.string(forKey: Self.originalIMEKey) ?? ""
    }

    func attach(manager: DeviceManager) {
        self.manager = manager
    }

    var isReady: Bool { status.installed && status.isActive }

    // MARK: Status

    func refresh() async {
        guard let manager, manager.connection != nil else {
            statusLoaded = false
            return
        }
        if let output = try? await manager.shell(RemoteInputCore.statusCommand) {
            status = RemoteInputCore.parseStatus(output)
            statusLoaded = true
            rememberOriginalIfNeeded()
        }
    }

    /// Record the current IME as the restore target whenever it is a real,
    /// non-ADBKeyBoard input method and we have nothing recorded yet (or the
    /// recorded one is stale because the user changed IME on the head unit).
    private func rememberOriginalIfNeeded() {
        let current = status.currentIME
        guard !current.isEmpty, current != RemoteInputCore.imeComponent,
              RemoteInputCore.isPlausibleIMEComponent(current) else { return }
        if originalIME.isEmpty || originalIME == RemoteInputCore.imeComponent {
            originalIME = current
        }
    }

    // MARK: Prepare (install + enable + switch)

    func prepare() async {
        guard let manager, manager.connection != nil, !isBusy else { return }
        isBusy = true
        defer { isBusy = false; stepLabel = nil; downloadFraction = nil }
        do {
            await refresh()
            rememberOriginalIfNeeded()
            if !status.installed {
                try await downloadAndInstall(manager: manager)
                await refresh()
                guard status.installed else {
                    throw RemoteInputError.message(String(localized:
                        "ADBKeyBoard still not detected after install. Check the head unit and retry."))
                }
            }
            stepLabel = String(localized: "Switching input method…")
            _ = try await manager.shell(RemoteInputCore.enableIMECommand)
            _ = try await manager.shell(RemoteInputCore.setIMECommand(RemoteInputCore.imeComponent))
            await refresh()
            guard status.isActive else {
                throw RemoteInputError.message(String(localized:
                    "Switching to ADBKeyBoard did not take effect. Enable it in the head unit's input method settings, then retry."))
            }
            notice = String(localized: "Remote input is ready. Tap a text field on the head unit, then type here.")
        } catch {
            self.error = error.localizedDescription
            await refresh()
        }
    }

    private func downloadAndInstall(manager: DeviceManager) async throws {
        stepLabel = String(localized: "Downloading ADBKeyBoard…")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-input", isDirectory: true)
        let file = try await downloader.download(url: RemoteInputCore.apkURL, to: directory) { [weak self] written, expected in
            Task { @MainActor in
                self?.downloadFraction = expected > 0 ? Double(written) / Double(expected) : nil
            }
        }
        defer { try? FileManager.default.removeItem(at: file) }
        stepLabel = String(localized: "Verifying download…")
        try APKValidator.validate(fileURL: file)
        let digest = try APKValidator.sha256Hex(fileURL: file)
        guard digest == RemoteInputCore.apkSHA256 else {
            throw RemoteInputError.message(String(localized:
                "Downloaded ADBKeyBoard failed SHA-256 verification and was not installed."))
        }
        stepLabel = String(localized: "Installing ADBKeyBoard on the head unit…")
        downloadFraction = nil
        _ = try await manager.install(files: [file], flags: "-r") { _ in }
    }

    func cancelDownload() {
        downloader.cancel()
    }

    // MARK: Restore original IME

    /// Restores the recorded original IME. Returns false when nothing usable
    /// is recorded, so the view can offer the enabled-IME list instead.
    func restoreOriginal() async -> Bool {
        guard RemoteInputCore.isPlausibleIMEComponent(originalIME),
              originalIME != RemoteInputCore.imeComponent else { return false }
        return await setIME(originalIME)
    }

    func setIME(_ component: String) async -> Bool {
        guard let manager, manager.connection != nil, !isBusy,
              RemoteInputCore.isPlausibleIMEComponent(component) else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await manager.shell("ime enable \(RemoteInputCore.shellQuoted(component))")
            _ = try await manager.shell(RemoteInputCore.setIMECommand(component))
            await refresh()
            if status.currentIME == component {
                notice = String(localized: "Input method restored.")
                return true
            }
            error = String(localized: "Switching the input method did not take effect.")
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    // MARK: Sending

    /// Sends text to the focused field. Caller must ensure `isReady` first
    /// (the view prompts to prepare instead of failing silently).
    func send(_ text: String) async -> Bool {
        guard !text.isEmpty else { return false }
        return await run(RemoteInputCore.sendTextCommand(text))
    }

    func sendKey(_ code: Int) async -> Bool {
        await run(RemoteInputCore.keyCodeCommand(code))
    }

    func clearField() async -> Bool {
        await run(RemoteInputCore.clearTextCommand)
    }

    private func run(_ command: String) async -> Bool {
        guard let manager, manager.connection != nil else {
            error = AdbError.notConnected.localizedDescription
            return false
        }
        do {
            _ = try await manager.shell(command)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

enum RemoteInputError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}
