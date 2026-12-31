import Foundation

/// Thread-safe cancellation flag for the upload phase of an install.
/// Once `pm install` is running on the device it cannot be cancelled safely.
final class InstallCancelToken {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func check() throws {
        if isCancelled { throw InstallCoreError.cancelled }
    }
}

struct InstallProgress {
    enum Phase { case pushing, installing }
    var phase: Phase
    var filename: String
    var sentBytes: Int64
    var totalBytes: Int64

    var fraction: Double? {
        totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) : nil
    }

    var label: String {
        switch phase {
        case .pushing:
            let percent = fraction.map { Int($0 * 100) } ?? 0
            return String(localized: "Sending \(filename): \(percent)%")
        case .installing:
            return String(localized: "Installing…")
        }
    }
}

/// Installs one APK (`pm install`) or a set of split APKs (`pm install-create/write/commit`).
enum PackageInstaller {
    static func install(connection: AdbConnection, files: [URL], flags: String,
                        cancelToken: InstallCancelToken? = nil,
                        progress: @escaping (InstallProgress) -> Void) throws -> String {
        guard !files.isEmpty else { throw AdbError.invalidArgument(String(localized: "No APK selected.")) }
        var remotePaths: [String] = []
        defer {
            if !remotePaths.isEmpty {
                _ = try? connection.shell("rm -f " + remotePaths.map(\.shellQuoted).joined(separator: " "))
            }
        }

        let sync = try SyncClient(connection: connection)
        do {
            for (index, file) in files.enumerated() {
                try cancelToken?.check()
                let remote = "/data/local/tmp/havalconnect-\(UUID().uuidString.prefix(8))-\(index).apk"
                remotePaths.append(remote)
                let name = file.lastPathComponent
                try sync.push(from: file, to: remote, shouldCancel: { cancelToken?.isCancelled ?? false }) { sent, total in
                    progress(InstallProgress(phase: .pushing, filename: name, sentBytes: sent, totalBytes: total))
                }
            }
            sync.close()
        } catch {
            sync.abort()
            throw error
        }

        try cancelToken?.check()
        progress(InstallProgress(phase: .installing, filename: files.first?.lastPathComponent ?? "",
                                 sentBytes: 0, totalBytes: 0))
        if remotePaths.count == 1 {
            return try check(connection.shell("pm install \(flags) \(remotePaths[0].shellQuoted)"))
        }

        let created = try connection.shell("pm install-create \(flags)")
        guard let session = sessionId(in: created) else { throw AdbError.commandFailed(created.trimmed) }
        do {
            for (index, path) in remotePaths.enumerated() {
                let output = try connection.shell("pm install-write \(session) split_\(index).apk \(path.shellQuoted)")
                guard output.contains("Success") else { throw AdbError.commandFailed(output.trimmed) }
            }
            return try check(connection.shell("pm install-commit \(session)"))
        } catch {
            _ = try? connection.shell("pm install-abandon \(session)")
            throw error
        }
    }

    private static func check(_ output: String) throws -> String {
        guard output.contains("Success") else { throw AdbError.commandFailed(output.trimmed) }
        return output.trimmed
    }

    private static func sessionId(in output: String) -> String? {
        guard let open = output.firstIndex(of: "["),
              let close = output[open...].firstIndex(of: "]") else { return nil }
        let id = output[output.index(after: open)..<close]
        return id.allSatisfy(\.isNumber) && !id.isEmpty ? String(id) : nil
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
