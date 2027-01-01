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
    @State private var showAppPicker = false
    @StateObject private var appsModel = AppsModel()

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
                    if manager.connection != nil { await appsModel.loadIfNeeded(manager) }
                }
            }
            .sheet(item: $sharedLog) { ShareSheet(items: $0.urls) }
            .sheet(isPresented: $showAppPicker) {
                FullscreenAppPicker(model: appsModel,
                                    preselected: selectedFullscreenPackages) { packages in
                    if let value = PolicyControlCore.value(forSelected: packages) {
                        Task { await applyPolicy(value) }
                    }
                }
                .environmentObject(manager)
            }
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

    private var policyState: PolicyControlCore.State {
        PolicyControlCore.parse(currentPolicy)
    }

    private var selectedFullscreenPackages: [String] {
        if case .selected(let packages) = policyState { return packages }
        return []
    }

    /// Chinese summary of the current fullscreen state; names come from
    /// the app-list cache when known, package names otherwise.
    private var policySummary: String {
        guard policyLoaded else { return "…" }
        switch policyState {
        case .default:
            return String(localized: "Default (not set)")
        case .allApps:
            return String(localized: "All apps")
        case .selected(let packages):
            let names = packages.map { package in
                appsModel.packages.first { $0.id == package }?.displayName ?? package
            }
            return String(localized: "\(packages.count) app(s) selected: \(names.joined(separator: ", "))")
        case .other:
            return String(localized: "Custom setting")
        }
    }

    private var fullscreenSection: some View {
        Section {
            if manager.connection == nil {
                Text("Connect the head unit to read or change fullscreen settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LabeledContent("Fullscreen status", value: policySummary)
                if policyLoaded && !currentPolicy.isEmpty {
                    Text(currentPolicy)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Button {
                    showAppPicker = true
                } label: {
                    Label("Choose apps for fullscreen", systemImage: "rectangle.inset.filled")
                }
                Button {
                    Task { await applyPolicy(PolicyControlCore.allAppsValue) }
                } label: {
                    Label("Fullscreen for all apps", systemImage: "rectangle.fill")
                }
                Button(role: .destructive) {
                    Task { await restorePolicy() }
                } label: {
                    Label("Restore default", systemImage: "arrow.uturn.backward")
                }
                Picker("Restore method", selection: $restoreStrategy) {
                    Text("Delete the setting").tag("delete")
                    Text("Set to empty value").tag("null")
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
            LabeledContent("User ID", value: check.uid.isEmpty ? "—" : check.uid)
            LabeledContent("ADB port", value: check.adbTcpPort.isEmpty ? "—" : check.adbTcpPort)
            LabeledContent("Install filtering", value: check.needFilter.isEmpty ? String(localized: "Unknown") : check.needFilter)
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

/// Multi-select list of installed apps for per-app fullscreen.
/// Names/icons come from the app list (cache first, backfilled on demand).
struct FullscreenAppPicker: View {
    @ObservedObject var model: AppsModel
    let preselected: [String]
    var onApply: ([String]) -> Void

    @EnvironmentObject private var manager: DeviceManager
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var search = ""

    private var installed: [AppPackage] {
        model.packages
            .filter { $0.isInstalled
                && (search.isEmpty
                    || $0.displayName.localizedCaseInsensitiveContains(search)
                    || $0.id.localizedCaseInsensitiveContains(search)) }
            .sorted {
                if $0.isSystem != $1.isSystem { return !$0.isSystem }
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.isLoading && model.packages.isEmpty {
                    HStack { Spacer(); ProgressView("Loading apps…"); Spacer() }
                }
                ForEach(installed) { app in
                    Button {
                        if selection.contains(app.id) {
                            selection.remove(app.id)
                        } else {
                            selection.insert(app.id)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            AppIconView(app: app, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if app.label != nil {
                                    Text(app.id)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if selection.contains(app.id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search apps")
            .navigationTitle("Choose apps for fullscreen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply (\(selection.count))") {
                        onApply(installed.filter { selection.contains($0.id) }.map(\.id)
                                + selection.filter { id in !installed.contains { $0.id == id } }.sorted())
                        dismiss()
                    }
                    .disabled(selection.isEmpty)
                }
            }
            .task {
                selection = Set(preselected)
                await model.loadIfNeeded(manager)
                model.requestEnrichment(
                    for: model.packages.filter { AppFilter.user.matches($0) },
                    manager: manager)
            }
            .onChange(of: search) { _ in
                model.requestEnrichment(for: installed, manager: manager)
            }
        }
    }
}
