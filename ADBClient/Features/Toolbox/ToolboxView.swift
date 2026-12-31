import SwiftUI
import UIKit

/// Toolbox tab: fullscreen settings, gated one-tap unlock, files, log export, settings.
struct ToolboxView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var unlock = UnlockModel()
    @State private var currentPolicy: String = ""
    @State private var policyLoaded = false
    @AppStorage("fullscreenRestoreStrategy") private var restoreStrategy = "delete"
    @State private var error: String?
    @State private var notice: String?
    @State private var sharedLog: SharedFiles?
    @State private var confirmUnlock = false

    var body: some View {
        NavigationStack {
            Form {
                fullscreenSection
                unlockSection
                Section {
                    NavigationLink {
                        RemoteInputView(selectedTab: $selectedTab)
                    } label: {
                        Label("Remote input", systemImage: "keyboard")
                    }
                    NavigationLink {
                        FilesView(embedded: true)
                    } label: {
                        Label("Files", systemImage: "folder")
                    }
                    Button {
                        exportLog()
                    } label: {
                        Label("Export toolbox log", systemImage: "square.and.arrow.up")
                    }
                    .disabled(unlock.logText.isEmpty)
                    NavigationLink {
                        SettingsView(embedded: true)
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("Toolbox")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
            }
            .onAppear {
                unlock.attach(manager: manager)
                Task {
                    await unlock.runPrecheck()
                    await loadPolicy()
                }
            }
            .sheet(item: $sharedLog) { ShareSheet(items: $0.urls) }
            .confirmationDialog("Run one-tap unlock?", isPresented: $confirmUnlock, titleVisibility: .visible) {
                Button("Unlock", role: .destructive) { Task { await unlock.execute() } }
            } message: {
                Text("Park the car first. This modifies /system (wireless ADB persistence and install filtering) and reboots the head unit. OTA updates may undo it and warranty terms may be affected.")
            }
            .errorAlert($error)
            .errorAlert($unlock.error)
            .infoAlert("Toolbox", message: $notice)
        }
    }

    // MARK: Fullscreen

    private var fullscreenSection: some View {
        Section {
            if manager.connection == nil {
                Text("Connect the head unit to read or change fullscreen settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("Current policy_control",
                               value: policyLoaded ? (currentPolicy.isEmpty ? String(localized: "Default (not set)") : currentPolicy)
                                                   : "…")
                Button {
                    Task { await applyPolicy("immersive.navigation=net.easyconn.gwmec") }
                } label: {
                    Label("Fullscreen for EasyConnect only", systemImage: "rectangle.inset.filled")
                }
                Button {
                    Task { await applyPolicy("immersive.navigation=*") }
                } label: {
                    Label("Fullscreen for all apps", systemImage: "rectangle.fill")
                }
                Button(role: .destructive) {
                    Task { await restorePolicy() }
                } label: {
                    Label("Restore default", systemImage: "arrow.uturn.backward")
                }
                Picker("Restore method", selection: $restoreStrategy) {
                    Text("settings delete").tag("delete")
                    Text("settings put null").tag("null")
                }
            }
        } header: {
            Text("Fullscreen")
        } footer: {
            Text("Hides the navigation bar only; the status bar stays. The restore method has not been verified on a real head unit yet — if one method does not take effect, try the other.")
        }
    }

    private func loadPolicy() async {
        guard manager.connection != nil else { return }
        if let output = try? await manager.shell("settings get global policy_control") {
            let value = output.trimmed
            currentPolicy = (value == "null") ? "" : value
            policyLoaded = true
        }
    }

    private func applyPolicy(_ value: String) async {
        do {
            _ = try await manager.shell("settings put global policy_control \(value.shellQuoted)")
            await loadPolicy()
            notice = String(localized: "Fullscreen setting applied.")
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func restorePolicy() async {
        do {
            if restoreStrategy == "null" {
                _ = try await manager.shell("settings put global policy_control null")
            } else {
                _ = try await manager.shell("settings delete global policy_control")
            }
            await loadPolicy()
            notice = String(localized: "Fullscreen setting restored to default (verify on the head unit).")
        } catch {
            self.error = error.localizedDescription
        }
    }

    // MARK: Unlock

    private var unlockSection: some View {
        Section {
            precheckRows
            Button {
                Task { await unlock.runPrecheck() }
            } label: {
                Label("Run precheck", systemImage: "checklist")
            }
            .disabled(unlock.isBusy || manager.connection == nil)
            Button {
                Task { await unlock.backup() }
            } label: {
                Label("Back up build.prop and FilterAppConfig", systemImage: "externaldrive.badge.timemachine")
            }
            .disabled(unlock.isBusy || manager.connection == nil)
            if !unlock.progress.backupDirectory.isEmpty {
                Text(String(localized: "Backup: \(unlock.progress.backupDirectory)"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Button(role: .destructive) {
                confirmUnlock = true
            } label: {
                Label("One-tap unlock", systemImage: "lock.open")
            }
            .disabled(!UnlockGate.wirelessRootVerified || unlock.isBusy || !unlock.precheck.isSupportedProfile)
            Button {
                Task { await unlock.rollback() }
            } label: {
                Label("Roll back from backup", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(!UnlockGate.wirelessRootVerified || unlock.isBusy || unlock.progress.backupDirectory.isEmpty)
            if unlock.isBusy {
                HStack { ProgressView(); Text("Working…").font(.footnote) }
            }
        } header: {
            Text("One-tap unlock")
        } footer: {
            Text("Execution is disabled until wireless root/remount is verified on a real head unit. Precheck (read-only) and backup are available now. Supported profile: mek_8q / Android 9 / userdebug only.")
        }
    }

    @ViewBuilder
    private var precheckRows: some View {
        let check = unlock.precheck
        if !check.connected {
            Text("Not connected.").font(.footnote).foregroundStyle(.secondary)
        } else {
            LabeledContent("Device", value: check.device.isEmpty ? "—" : check.device)
            LabeledContent("Android / SDK", value: "\(check.androidVersion) / \(check.sdk)")
            LabeledContent("Build type", value: check.buildType.isEmpty ? "—" : check.buildType)
            LabeledContent("uid", value: check.uid.isEmpty ? "—" : check.uid)
            LabeledContent("service.adb.tcp.port", value: check.adbTcpPort.isEmpty ? "—" : check.adbTcpPort)
            LabeledContent("NeedFilter", value: check.needFilter.isEmpty ? String(localized: "Unknown") : check.needFilter)
            Label(check.isSupportedProfile
                    ? String(localized: "Supported profile")
                    : String(localized: "Unsupported profile: one-tap unlock unavailable"),
                  systemImage: check.isSupportedProfile ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(check.isSupportedProfile ? .green : .orange)
        }
    }

    private func exportLog() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("havalconnect-toolbox-log.txt")
        try? unlock.logText.write(to: url, atomically: true, encoding: .utf8)
        sharedLog = SharedFiles(urls: [url])
    }
}
