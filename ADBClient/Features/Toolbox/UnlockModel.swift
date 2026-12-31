import Foundation

/// One-tap unlock gate.
///
/// Wireless `root:` / `disable-verity:` / `remount:` have NOT been verified on a
/// real head unit yet (only the USB path was verified from a computer), so the
/// execution path stays disabled until that verification happens. Precheck,
/// read-only detection and backup are available; `execute()` and `rollback()`
/// refuse to run while the gate is closed.
enum UnlockGate {
    static let wirelessRootVerified = false
    static let supportedDevice = "mek_8q"
    static let supportedSDK = "28"
}

struct UnlockProgress: Codable {
    enum Step: String, Codable {
        case idle, backedUp, rootRequested, verityDisabled, remounted
        case filesWritten, verifying, done, failed
    }
    var step: Step = .idle
    var deviceSerial: String = ""
    var backupDirectory: String = ""
    var log: [String] = []
    var updatedAt: Date = Date()
}

struct UnlockPrecheck {
    var connected = false
    var device = ""
    var androidVersion = ""
    var sdk = ""
    var buildType = ""
    var uid = ""
    var adbTcpPort = ""
    var needFilter = ""

    var isSupportedProfile: Bool {
        device == UnlockGate.supportedDevice && sdk == UnlockGate.supportedSDK
            && buildType == "userdebug"
    }
}

@MainActor
final class UnlockModel: ObservableObject {
    @Published private(set) var precheck = UnlockPrecheck()
    @Published private(set) var progress = UnlockProgress()
    @Published private(set) var isBusy = false
    @Published var error: String?

    private weak var manager: DeviceManager?

    func attach(manager: DeviceManager) {
        self.manager = manager
        loadProgress()
    }

    // MARK: Persistence

    private var progressURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("unlock_progress.json")
    }

    private func loadProgress() {
        guard let data = try? Data(contentsOf: progressURL),
              let decoded = try? JSONDecoder().decode(UnlockProgress.self, from: data) else { return }
        progress = decoded
    }

    private func saveProgress() {
        progress.updatedAt = Date()
        let dir = progressURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(progress) {
            try? data.write(to: progressURL, options: [.atomic])
        }
    }

    private func log(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        progress.log.append("[\(stamp)] \(line)")
        saveProgress()
    }

    var logText: String { progress.log.joined(separator: "\n") }

    // MARK: Precheck (read-only)

    func runPrecheck() async {
        guard let manager else { return }
        isBusy = true
        defer { isBusy = false }
        var result = UnlockPrecheck()
        result.connected = manager.connection != nil
        result.device = manager.info.device
        result.androidVersion = manager.info.androidVersion
        result.sdk = manager.info.sdk
        if result.connected,
           let output = try? await manager.shell(
               "getprop ro.build.type; id -u; getprop service.adb.tcp.port; " +
               "grep -o '\"NeedFilter\"[^,}]*' /system/etc/adayo/pm/FilterAppConfig.txt 2>/dev/null") {
            let lines = output.components(separatedBy: "\n").map(\.trimmed)
            func line(_ i: Int) -> String { i < lines.count ? lines[i] : "" }
            result.buildType = line(0)
            result.uid = line(1)
            result.adbTcpPort = line(2)
            result.needFilter = line(3)
        }
        precheck = result
        log("precheck device=\(result.device) sdk=\(result.sdk) type=\(result.buildType) uid=\(result.uid)")
    }

    // MARK: Backup (safe: pulls two files into the sandbox)

    func backup() async {
        guard let manager, manager.connection != nil else {
            error = String(localized: "No device connected. Connect the head unit first.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let stamp = Self.timestamp()
            let dir = LocalFiles.directory("Backups").appendingPathComponent(stamp, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let buildProp = dir.appendingPathComponent("build.prop")
            let filter = dir.appendingPathComponent("FilterAppConfig.txt")
            try await manager.sync { client in
                try client.pull("/system/build.prop", to: buildProp)
                try client.pull("/system/etc/adayo/pm/FilterAppConfig.txt", to: filter)
            }
            progress.step = .backedUp
            progress.deviceSerial = manager.info.serial
            progress.backupDirectory = dir.path
            log("backup saved to Backups/\(stamp)")
            saveProgress()
        } catch {
            self.error = error.localizedDescription
            log("backup failed: \(error.localizedDescription)")
        }
    }

    // MARK: Execution (gated)

    /// Full unlock flow. Refuses to run while `UnlockGate.wirelessRootVerified` is false.
    func execute() async {
        guard UnlockGate.wirelessRootVerified else {
            error = String(localized: "One-tap unlock is disabled: wireless root/remount has not been verified on a real head unit yet. Precheck and backup are available.")
            return
        }
        guard precheck.isSupportedProfile else {
            error = String(localized: "Unsupported device profile. One-tap unlock only supports the verified mek_8q / Android 9 / userdebug profile.")
            return
        }
        guard let manager, let connection = manager.connection else {
            error = String(localized: "No device connected. Connect the head unit first.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        let host = connection.host
        let port = connection.port
        do {
            if progress.step == .idle { await backup() }
            log("requesting root")
            _ = try? await manager.service("root:")
            progress.step = .rootRequested
            saveProgress()
            try await waitForReconnect(manager: manager, host: host, port: port)
            let uid = try await manager.shell("id -u").trimmed
            guard uid == "0" else {
                throw AdbError.commandFailed(String(localized: "root was not granted (uid=\(uid)). Wireless root may be unavailable on this head unit."))
            }
            log("uid=0 confirmed; disabling verity")
            _ = try? await manager.service("disable-verity:")
            progress.step = .verityDisabled
            saveProgress()
            _ = try? await manager.service("reboot:")
            try await waitForReconnect(manager: manager, host: host, port: port)
            _ = try? await manager.service("root:")
            try await waitForReconnect(manager: manager, host: host, port: port)
            let remount = try await manager.service("remount:")
            guard remount.lowercased().contains("succeeded") || remount.lowercased().contains("remount") else {
                throw AdbError.commandFailed(remount.trimmed)
            }
            progress.step = .remounted
            log("remount: \(remount.trimmed)")
            saveProgress()

            // Persist wireless ADB port (idempotent).
            let existing = try await manager.shell("grep -c '^service.adb.tcp.port=5555' /system/build.prop || true").trimmed
            if existing == "0" || existing.isEmpty {
                _ = try await manager.shell("echo 'service.adb.tcp.port=5555' >> /system/build.prop")
                log("appended service.adb.tcp.port=5555")
            } else {
                log("service.adb.tcp.port already present")
            }

            // Disable install filtering, preserving other JSON fields.
            try await rewriteFilterConfig(manager: manager)
            progress.step = .filesWritten
            saveProgress()

            _ = try? await manager.service("reboot:")
            try await waitForReconnect(manager: manager, host: host, port: port)
            progress.step = .verifying
            let verifyPort = try await manager.shell("getprop service.adb.tcp.port").trimmed
            let verifyFilter = try await manager.shell(
                "grep -o '\"NeedFilter\"[^,}]*' /system/etc/adayo/pm/FilterAppConfig.txt").trimmed
            log("verify port=\(verifyPort) filter=\(verifyFilter)")
            guard verifyPort == "5555" else {
                throw AdbError.commandFailed(String(localized: "Verification failed: service.adb.tcp.port is not 5555 after reboot."))
            }
            progress.step = .done
            saveProgress()
            log("unlock done")
        } catch {
            progress.step = .failed
            saveProgress()
            log("unlock failed: \(error.localizedDescription)")
            self.error = error.localizedDescription
        }
    }

    /// Restores the two backed-up files. Also gated: it needs remount.
    func rollback() async {
        guard UnlockGate.wirelessRootVerified else {
            error = String(localized: "Rollback is disabled for the same reason: wireless remount has not been verified on a real head unit yet.")
            return
        }
        guard let manager, manager.connection != nil, !progress.backupDirectory.isEmpty else {
            error = String(localized: "No backup available to restore.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let dir = URL(fileURLWithPath: progress.backupDirectory)
            _ = try? await manager.service("root:")
            let remount = try await manager.service("remount:")
            log("rollback remount: \(remount.trimmed)")
            try await manager.sync { client in
                try client.push(from: dir.appendingPathComponent("build.prop"), to: "/system/build.prop")
                try client.push(from: dir.appendingPathComponent("FilterAppConfig.txt"),
                                to: "/system/etc/adayo/pm/FilterAppConfig.txt")
            }
            _ = try await manager.shell(
                "chmod 644 /system/build.prop /system/etc/adayo/pm/FilterAppConfig.txt; " +
                "chown root:root /system/build.prop /system/etc/adayo/pm/FilterAppConfig.txt; " +
                "chcon u:object_r:system_file:s0 /system/build.prop /system/etc/adayo/pm/FilterAppConfig.txt")
            log("rollback files restored; rebooting")
            _ = try? await manager.service("reboot:")
        } catch {
            self.error = error.localizedDescription
            log("rollback failed: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private func rewriteFilterConfig(manager: DeviceManager) async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("FilterAppConfig.txt")
        try? FileManager.default.removeItem(at: tmp)
        try await manager.sync { client in
            try client.pull("/system/etc/adayo/pm/FilterAppConfig.txt", to: tmp)
        }
        let data = try Data(contentsOf: tmp)
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AdbError.commandFailed(String(localized: "FilterAppConfig.txt is not valid JSON; refusing to rewrite it."))
        }
        object["NeedFilter"] = false
        let newData = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try newData.write(to: tmp, options: [.atomic])
        try await manager.sync { client in
            try client.push(from: tmp, to: "/system/etc/adayo/pm/FilterAppConfig.txt")
        }
        _ = try await manager.shell(
            "chmod 644 /system/etc/adayo/pm/FilterAppConfig.txt; " +
            "chown root:root /system/etc/adayo/pm/FilterAppConfig.txt; " +
            "chcon u:object_r:system_file:s0 /system/etc/adayo/pm/FilterAppConfig.txt")
        log("NeedFilter set to false")
    }

    private func waitForReconnect(manager: DeviceManager, host: String, port: Int) async throws {
        // adbd restarts on root/reboot; poll reconnecting to the same endpoint.
        let deadline = Date().addingTimeInterval(120)
        var lastError: Error?
        while Date() < deadline {
            try Task.checkCancellation()
            do {
                try await manager.connect(host: host, port: port)
                return
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        throw lastError ?? AdbError.timeout
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
