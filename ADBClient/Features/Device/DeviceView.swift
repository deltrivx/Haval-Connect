import SwiftUI
import UIKit

struct DeviceView: View {
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var browser = MDNSBrowser()

    @AppStorage("lastHost") private var host = ""
    @AppStorage("lastPort") private var port = "5555"
    @State private var pairPort = ""
    @State private var pairCode = ""
    @State private var isPairing = false
    @State private var error: String?
    @State private var notice: String?
    @State private var confirmReboot: String?

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                if manager.connection != nil {
                    deviceSection
                } else {
                    lanSection
                    manualSection
                    if !manager.savedDevices.isEmpty { savedSection }
                }
            }
            .navigationTitle("ADB Client")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        SettingsView(embedded: true)
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .onAppear { browser.start() }
            .refreshable { browser.restart() }
            .errorAlert($error)
            .infoAlert("ADB", message: $notice)
            .infoAlert("Connection lost", message: $manager.connectionLostMessage)
            .confirmationDialog("Reboot the device?",
                                isPresented: Binding(get: { confirmReboot != nil }, set: { if !$0 { confirmReboot = nil } }),
                                titleVisibility: .visible) {
                Button("Reboot", role: .destructive) {
                    if let target = confirmReboot { reboot(target) }
                }
            }
        }
    }

    // MARK: Sections

    private var statusSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: statusIcon)
                    .font(.system(size: 30))
                    .foregroundStyle(statusColor)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusTitle).font(.headline)
                    Text(statusSubtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if manager.status == .connecting || manager.status == .waitingAuthorization { ProgressView() }
            }
            .padding(.vertical, 4)
            if manager.status == .connected && manager.connection?.usesTLS != true {
                Label("Unencrypted connection (ADB TCP). Only use on a trusted network such as the head-unit hotspot.",
                      systemImage: "lock.open.trianglebadge.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var deviceSection: some View {
        Group {
            Section("Device") {
                LabeledContent("Model", value: manager.info.displayName)
                LabeledContent("Android", value: "\(manager.info.androidVersion) (SDK \(manager.info.sdk))")
                if !manager.info.serial.isEmpty {
                    LabeledContent("Serial") {
                        HStack(spacing: 6) {
                            Text(manager.info.serial).textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = manager.info.serial
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .accessibilityLabel("Copy serial number")
                        }
                    }
                }
                LabeledContent("Address", value: manager.endpoint)
                LabeledContent("Encryption", value: manager.connection?.usesTLS == true
                                ? String(localized: "TLS (Wireless debugging)") : String(localized: "None (ADB TCP)"))
            }
            Section("Head-unit status") {
                LabeledContent("User ID", value: manager.havalInfo.uid.isEmpty ? "—" : manager.havalInfo.uid)
                LabeledContent("ADB port",
                               value: manager.havalInfo.adbTcpPort.isEmpty ? "—" : manager.havalInfo.adbTcpPort)
                LabeledContent("Fullscreen status", value: fullscreenSummary)
                if !manager.havalInfo.policyControl.isEmpty {
                    Text(manager.havalInfo.policyControl)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                LabeledContent("Install filtering",
                               value: manager.havalInfo.needFilter.isEmpty
                                   ? String(localized: "Unknown") : manager.havalInfo.needFilter)
                Button {
                    Task { await manager.refreshHavalInfo() }
                } label: {
                    Label("Refresh head-unit status", systemImage: "arrow.clockwise")
                }
            }
            Section("Actions") {
                Menu {
                    Button("System") { confirmReboot = "" }
                    Button("Recovery") { confirmReboot = "recovery" }
                    Button("Bootloader") { confirmReboot = "bootloader" }
                    Button("Fastboot (userspace)") { confirmReboot = "fastboot" }
                    Button("Sideload") { confirmReboot = "sideload" }
                } label: {
                    Label("Reboot…", systemImage: "restart")
                }
                Button {
                    Task { await runService("tcpip:5555") }
                } label: {
                    Label("Enable ADB over TCP on port 5555", systemImage: "network")
                }
                Button {
                    Task { await manager.refreshInfo() }
                } label: {
                    Label("Refresh information", systemImage: "arrow.clockwise")
                }
                Button(role: .destructive) {
                    manager.disconnect()
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                }
            }
        }
    }

    /// Category 1: discover devices on the LAN via Bonjour and tap to connect.
    private var lanSection: some View {
        Section {
            if browser.isSearching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching…").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if browser.services.isEmpty {
                Text("No devices found yet. Make sure the head unit and phone are on the same network, then refresh.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(browser.services) { service in
                Button {
                    select(service)
                } label: {
                    HStack {
                        Image(systemName: service.kind == .pairing ? "link.circle" : "wifi")
                        VStack(alignment: .leading) {
                            Text(service.name).font(.subheadline).foregroundStyle(.primary)
                            Text("\(service.kind.label) · \(service.host):\(service.port)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(manager.status == .connecting || manager.status == .waitingAuthorization)
            }
            Button {
                browser.restart()
            } label: {
                Label("Refresh search", systemImage: "arrow.clockwise")
            }
        } header: {
            Text("LAN search")
        }
    }

    /// Category 2: type the address by hand. The pairing code is optional:
    /// some devices connect directly, others must pair first.
    private var manualSection: some View {
        Section {
            TextField("IP address (e.g. 192.168.1.50)", text: $host)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Port", text: $port)
                .keyboardType(.numberPad)
            TextField("Pairing code (optional)", text: $pairCode)
                .keyboardType(.numberPad)
            if !pairCode.trimmed.isEmpty {
                TextField("Pairing port (only with pairing code)", text: $pairPort)
                    .keyboardType(.numberPad)
            }
            Button {
                Task { await connectManual() }
            } label: {
                HStack {
                    Label("Connect", systemImage: "bolt.horizontal.circle")
                    Spacer()
                    if isPairing { ProgressView() }
                }
            }
            .disabled(host.trimmed.isEmpty || isPairing
                      || manager.status == .connecting || manager.status == .waitingAuthorization)
        } header: {
            Text("Manual entry")
        } footer: {
            Text("Some devices connect directly; others must pair first. Leave the pairing code empty to connect directly, or fill it in (with the pairing port) to pair before connecting. Classic ADB over TCP uses port 5555; wireless debugging shows its own connect port, different from the pairing port.")
        }
    }

    private var savedSection: some View {
        Section("Recent devices") {
            ForEach(manager.savedDevices) { device in
                Button {
                    Task { await connect(host: device.host, port: device.port) }
                } label: {
                    VStack(alignment: .leading) {
                        Text(device.name).foregroundStyle(.primary)
                        Text(device.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .disabled(manager.connection != nil)
            }
            .onDelete { offsets in
                offsets.map { manager.savedDevices[$0] }.forEach(manager.forget)
            }
        }
    }

    private var fullscreenSummary: String {
        switch PolicyControlCore.parse(manager.havalInfo.policyControl) {
        case .default: return String(localized: "Default (not set)")
        case .allApps: return String(localized: "All apps")
        case .selected(let packages):
            return String(localized: "\(packages.count) app(s) selected")
        case .other: return String(localized: "Custom setting")
        }
    }

    // MARK: Status

    private var statusIcon: String {
        switch manager.status {
        case .connected: return "checkmark.circle.fill"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .waitingAuthorization: return "hand.raised.fill"
        case .disconnected: return "bolt.horizontal.circle"
        }
    }

    private var statusColor: Color {
        switch manager.status {
        case .connected: return .green
        case .connecting: return .blue
        case .waitingAuthorization: return .orange
        case .disconnected: return .secondary
        }
    }

    private var statusTitle: String {
        switch manager.status {
        case .connected: return manager.info.displayName
        case .connecting: return String(localized: "Connecting…")
        case .waitingAuthorization: return String(localized: "Waiting for authorization")
        case .disconnected: return String(localized: "Not connected")
        }
    }

    private var statusSubtitle: String {
        switch manager.status {
        case .connected: return manager.endpoint
        case .connecting: return "\(host):\(port)"
        case .waitingAuthorization: return String(localized: "Confirm \"Allow debugging\" on the device screen.")
        case .disconnected: return String(localized: "Enter the address or pick a discovered device.")
        }
    }

    // MARK: Actions

    private func select(_ service: MDNSBrowser.Service) {
        switch service.kind {
        case .pairing:
            // Prefill Manual entry; the pairing code stays optional there.
            host = service.host
            pairPort = String(service.port)
            notice = String(localized:
                "Pairing service selected. If this device requires pairing, enter the pairing code in Manual entry, then tap Connect. Devices that connect directly need no code.")
        case .connect, .legacy:
            host = service.host
            port = String(service.port)
            if manager.connection == nil {
                Task { await connect(host: service.host, port: service.port) }
            }
        }
    }

    private func connect(host: String, port: Int) async {
        do {
            try await manager.connect(host: host, port: port)
            self.host = host
            self.port = String(port)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Manual-entry connect. Empty pairing code: connect directly.
    /// Code filled in: validate, pair first, then connect.
    private func connectManual() async {
        let code = pairCode.trimmed
        if code.isEmpty {
            await connect(host: host, port: Int(port) ?? 0)
            return
        }
        guard code.count == 6, code.allSatisfy(\.isNumber) else {
            error = String(localized: "Pairing code must be 6 digits.")
            return
        }
        guard let pairingPort = Int(pairPort), (1...65535).contains(pairingPort) else {
            error = String(localized: "Enter the pairing port shown with the pairing code.")
            return
        }
        isPairing = true
        defer { isPairing = false }
        do {
            _ = try await manager.pair(host: host, port: pairingPort, code: code)
            pairCode = ""
            // If LAN search already found this host's connect service, use its port.
            if let connectService = browser.services.first(where: { $0.kind == .connect && $0.host == host.trimmed }) {
                port = String(connectService.port)
            }
            await connect(host: host, port: Int(port) ?? 0)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func reboot(_ target: String) {
        Task { await runService("reboot:" + target) }
    }

    private func runService(_ name: String) async {
        do {
            let output = try await manager.service(name).trimmed
            if !output.isEmpty { notice = output }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
