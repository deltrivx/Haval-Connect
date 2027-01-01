import Foundation

struct DeviceInfo {
    var manufacturer = ""
    var model = ""
    var androidVersion = ""
    var sdk = ""
    var serial = ""
    var device = ""
    var battery = ""

    var displayName: String {
        let name = [manufacturer, model].filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? String(localized: "Android device") : name
    }
}

/// Read-only Haval-specific values shown on the home page. Empty means unknown.
struct HavalInfo {
    var uid = ""
    var adbTcpPort = ""
    var policyControl = ""
    var needFilter = ""
}

struct SavedDevice: Codable, Identifiable, Hashable {
    var id: String { "\(host):\(port)" }
    var host: String
    var port: Int
    var name: String
}

/// App-wide state of the (single) active ADB connection.
@MainActor
final class DeviceManager: ObservableObject {
    enum Status: Equatable {
        case disconnected, connecting, waitingAuthorization, connected
    }

    @Published private(set) var status: Status = .disconnected
    @Published private(set) var connection: AdbConnection?
    @Published private(set) var info = DeviceInfo()
    @Published private(set) var havalInfo = HavalInfo()
    @Published private(set) var savedDevices: [SavedDevice] = []
    @Published var connectionLostMessage: String?
    /// True while an install task is pushing/installing; other device writes are locked out.
    @Published private(set) var isInstallRunning = false

    private static let savedKey = "savedDevices"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let devices = try? JSONDecoder().decode([SavedDevice].self, from: data) {
            savedDevices = devices
        }
    }

    var endpoint: String {
        guard let connection else { return "" }
        return "\(connection.host):\(connection.port)"
    }

    // MARK: Connection

    func connect(host rawHost: String, port: Int) async throws {
        let host = rawHost.trimmed
        guard !host.isEmpty else { throw AdbError.invalidArgument(String(localized: "Enter the device's IP address.")) }
        guard (1...65535).contains(port) else { throw AdbError.invalidArgument(String(localized: "Invalid port.")) }
        disconnect()
        status = .connecting
        do {
            let key = try AdbKeyStore.shared.key()
            let keyName = AdbKeyStore.shared.keyName
            let onWaitingAuthorization: () -> Void = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    if self?.status == .connecting { self?.status = .waitingAuthorization }
                }
            }
            let connection = try await runBlocking {
                try AdbConnection.connect(host: host, port: port, key: key, keyName: keyName,
                                          onAuthRequired: onWaitingAuthorization)
            }
            self.connection = connection
            status = .connected
            connection.start { [weak self, weak connection] error in
                DispatchQueue.main.async {
                    guard let self, let connection, self.connection === connection else { return }
                    self.connection = nil
                    self.status = .disconnected
                    self.info = DeviceInfo()
                    if let error {
                        self.connectionLostMessage = String(localized:
                            "Lost connection to \(connection.host):\(connection.port): \(error.localizedDescription)")
                    }
                }
            }
            await refreshInfo()
            await refreshHavalInfo()
            remember(host: host, port: port)
        } catch {
            status = .disconnected
            throw error
        }
    }

    func disconnect() {
        guard let connection else { return }
        self.connection = nil
        status = .disconnected
        info = DeviceInfo()
        havalInfo = HavalInfo()
        connection.close()
    }

    /// Silently reconnects to the last successfully connected device (foreground return).
    func reconnectLast() async {
        guard connection == nil, status == .disconnected else { return }
        let defaults = UserDefaults.standard
        guard let host = defaults.string(forKey: "lastHost"), !host.isEmpty else { return }
        let port = Int(defaults.string(forKey: "lastPort") ?? "5555") ?? 5555
        try? await connect(host: host, port: port)
    }

    func refreshHavalInfo() async {
        guard let output = try? await shell(
            "id -u; getprop service.adb.tcp.port; settings get global policy_control; " +
            "grep -o '\"NeedFilter\"[^,}]*' /system/etc/adayo/pm/FilterAppConfig.txt 2>/dev/null") else { return }
        let lines = output.components(separatedBy: "\n").map(\.trimmed)
        func line(_ i: Int) -> String { i < lines.count ? lines[i] : "" }
        var info = HavalInfo()
        info.uid = line(0)
        info.adbTcpPort = line(1)
        info.policyControl = line(2) == "null" ? "" : line(2)
        info.needFilter = line(3)
        havalInfo = info
    }

    /// Pairs with a device using the 6-digit code from "Wireless debugging > Pair device with pairing code".
    func pair(host rawHost: String, port: Int, code rawCode: String) async throws -> String {
        let host = rawHost.trimmed
        let code = rawCode.trimmed
        guard !host.isEmpty, (1...65535).contains(port) else {
            throw AdbError.invalidArgument(String(localized: "Invalid pairing address or port."))
        }
        guard !code.isEmpty else { throw AdbError.invalidArgument(String(localized: "Enter the pairing code.")) }
        let key = try AdbKeyStore.shared.key()
        let keyName = AdbKeyStore.shared.keyName
        return try await runBlocking {
            var peer = [CChar](repeating: 0, count: 8192)
            var error = [CChar](repeating: 0, count: 512)
            let result = peer.withUnsafeMutableBufferPointer { p in
                error.withUnsafeMutableBufferPointer { e in
                    adb_pair(host, Int32(port), code, key, keyName, p.baseAddress, p.count, e.baseAddress, e.count)
                }
            }
            guard result == 0 else { throw AdbError.pairingFailed(String(cString: error)) }
            return String(cString: peer)
        }
    }

    func refreshInfo() async {
        guard let output = try? await shell(
            "getprop ro.product.manufacturer; getprop ro.product.model; getprop ro.build.version.release; " +
            "getprop ro.build.version.sdk; getprop ro.serialno; getprop ro.product.device; " +
            "dumpsys battery 2>/dev/null | grep -m1 level") else { return }
        let lines = output.components(separatedBy: "\n").map(\.trimmed)
        func line(_ i: Int) -> String { i < lines.count ? lines[i] : "" }
        var info = DeviceInfo()
        info.manufacturer = line(0)
        info.model = line(1)
        info.androidVersion = line(2)
        info.sdk = line(3)
        info.serial = line(4)
        info.device = line(5)
        info.battery = line(6).replacingOccurrences(of: "level:", with: "").trimmed
        self.info = info
    }

    // MARK: Saved devices

    private func remember(host: String, port: Int) {
        let device = SavedDevice(host: host, port: port, name: info.displayName)
        savedDevices.removeAll { $0.id == device.id }
        savedDevices.insert(device, at: 0)
        if savedDevices.count > 10 { savedDevices = Array(savedDevices.prefix(10)) }
        UserDefaults.standard.set(host, forKey: "lastHost")
        UserDefaults.standard.set(String(port), forKey: "lastPort")
        persistSaved()
    }

    func forget(_ device: SavedDevice) {
        savedDevices.removeAll { $0.id == device.id }
        persistSaved()
    }

    private func persistSaved() {
        if let data = try? JSONEncoder().encode(savedDevices) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
    }

    // MARK: Device operations

    func requireConnection() throws -> AdbConnection {
        guard let connection else { throw AdbError.notConnected }
        return connection
    }

    func shell(_ command: String) async throws -> String {
        let connection = try requireConnection()
        return try await runBlocking { try connection.shell(command) }
    }

    /// Runs a raw adbd service such as `reboot:`, `root:` or `tcpip:5555`.
    func service(_ name: String) async throws -> String {
        let connection = try requireConnection()
        return try await runBlocking { try connection.run(name) }
    }

    func sync<T>(_ body: @escaping (SyncClient) throws -> T) async throws -> T {
        let connection = try requireConnection()
        return try await runBlocking {
            let client = try SyncClient(connection: connection)
            defer { client.close() }
            return try body(client)
        }
    }

    func install(files: [URL], flags: String, progress: @escaping (String) -> Void) async throws -> String {
        try await installStructured(files: files, flags: flags, cancelToken: nil) { progress($0.label) }
    }

    func installStructured(files: [URL], flags: String, cancelToken: InstallCancelToken?,
                           progress: @escaping (InstallProgress) -> Void) async throws -> String {
        let connection = try requireConnection()
        isInstallRunning = true
        defer { isInstallRunning = false }
        let report: (InstallProgress) -> Void = { value in DispatchQueue.main.async { progress(value) } }
        return try await runBlocking {
            try PackageInstaller.install(connection: connection, files: files, flags: flags,
                                         cancelToken: cancelToken, progress: report)
        }
    }
}

enum LocalFiles {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func directory(_ name: String) -> URL {
        let url = documents.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Copies files picked from the Files app (security-scoped) into a temporary folder.
    static func importCopies(of urls: [URL]) throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try urls.map { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let destination = dir.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        }
    }
}
