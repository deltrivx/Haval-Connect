import SwiftUI
import UIKit

struct InstallView: View {
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var model = InstallModel()
    @State private var mode: Segment = .online
    @State private var showPicker = false
    @State private var picked: [URL]?
    @State private var localFiles: [URL] = []
    @State private var localMode: LocalInstallMode = .splitGroup
    @State private var confirmClearHistory = false

    enum Segment: String, CaseIterable, Identifiable {
        case online, local
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Install method", selection: $mode) {
                        Text("Online install").tag(Segment.online)
                        Text("Local install").tag(Segment.local)
                    }
                    .pickerStyle(.segmented)
                    if manager.connection == nil {
                        Label("Not connected: you can download first and install after connecting.",
                              systemImage: "wifi.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Label(manager.endpoint, systemImage: "checkmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }

                if mode == .online { onlineSection } else { localSection }
                optionsSection
                if !model.tasks.isEmpty { tasksSection }
                if mode == .online && !model.history.items.isEmpty { historySection }
            }
            .navigationTitle("Install")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
            }
            .onAppear { model.attach(manager: manager) }
            .sheet(isPresented: $showPicker, onDismiss: {
                guard let urls = picked else { return }
                picked = nil
                let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
                if apks.isEmpty {
                    model.error = String(localized: "Select one or more .apk files.")
                } else {
                    localFiles = apks
                }
            }) {
                DocumentPicker(contentTypes: DocumentPicker.apkTypes) { urls in picked = urls }
                    .ignoresSafeArea()
            }
            .confirmationDialog("Clear all install history?", isPresented: $confirmClearHistory,
                                titleVisibility: .visible) {
                Button("Clear history", role: .destructive) { model.clearHistory() }
            }
            .errorAlert($model.error)
            .infoAlert("Install", message: $model.notice)
        }
    }

    // MARK: Online

    private var onlineSection: some View {
        Section {
            TextField("APK link or GitHub repository link", text: $model.input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            HStack {
                Button {
                    if let paste = UIPasteboard.general.string { model.input = paste }
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                Spacer()
                Button {
                    Task { await model.resolve() }
                } label: {
                    if model.isResolving {
                        ProgressView()
                    } else {
                        Label("Resolve", systemImage: "magnifyingglass")
                    }
                }
                .disabled(model.isResolving || model.input.trimmed.isEmpty)
            }
            if model.candidates.count > 30 {
                TextField("Filter candidates", text: Binding(
                    get: { model.candidateFilter },
                    set: { model.setCandidateFilter($0) }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            ForEach(model.visibleCandidates) { candidate in
                candidateRow(candidate)
            }
        } header: {
            Text("Online install")
        } footer: {
            Text("HTTPS only. GitHub links resolve release assets first, then APK files in the repository. Verify the source and SHA-256 before installing.")
        }
    }

    private func candidateRow(_ candidate: InstallCandidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(candidate.filename).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(candidate.sourceLabel + (candidate.size.map { " · \($0.byteString)" } ?? ""))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let warning = APKValidator.architectureWarning(filename: candidate.filename) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Button {
                model.downloadAndInstall(candidate)
            } label: {
                Label(manager.connection == nil ? String(localized: "Download") : String(localized: "Download and install"),
                      systemImage: "arrow.down.app")
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    // MARK: Local

    private var localSection: some View {
        Section {
            Button {
                showPicker = true
            } label: {
                Label("Choose local APK…", systemImage: "folder")
            }
            ForEach(localFiles, id: \.self) { url in
                Text(url.lastPathComponent).font(.footnote.monospaced()).lineLimit(1)
            }
            if localFiles.count > 1 {
                Picker("Multiple files", selection: $localMode) {
                    Text("One split-APK set").tag(LocalInstallMode.splitGroup)
                    Text("Separate apps").tag(LocalInstallMode.independent)
                }
            }
            if !localFiles.isEmpty {
                Button {
                    model.installLocal(files: localFiles, mode: localMode)
                    localFiles = []
                } label: {
                    Label("Install", systemImage: "arrow.down.app")
                }
                .disabled(manager.connection == nil)
            }
            if !model.downloadedFiles.isEmpty {
                Text("Downloaded APKs").font(.subheadline.weight(.semibold))
                ForEach(model.downloadedFiles, id: \.self) { url in
                    HStack {
                        Text(url.lastPathComponent).font(.footnote.monospaced()).lineLimit(1)
                        Spacer()
                        Button("Install") { model.installDownloaded(url) }
                            .disabled(manager.connection == nil)
                    }
                    .swipeActions {
                        Button(role: .destructive) { model.deleteDownload(url) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        } header: {
            Text("Local install")
        } footer: {
            Text("Split APKs of one app install as a set; separate apps install one by one.")
        }
    }

    // MARK: Options

    private var optionsSection: some View {
        Section {
            Toggle("Replace if already installed (-r)", isOn: $model.options.replace)
            Toggle("Allow downgrade (-d)", isOn: $model.options.downgrade)
            Toggle("Grant all permissions (-g)", isOn: $model.options.grantAll)
            Toggle("Allow test APKs (-t)", isOn: $model.options.allowTest)
        } header: {
            Text("Options")
        } footer: {
            Text("Downgrade, grant-all-permissions and test packages are off by default. Only enable them when you trust the APK source.")
        }
    }

    // MARK: Tasks

    private var tasksSection: some View {
        Section {
            ForEach(model.tasks) { task in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(task.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        Text(stateLabel(task.state))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stateColor(task.state))
                    }
                    if let progress = task.progress {
                        ProgressView(value: progress)
                    } else if !task.state.isTerminal {
                        ProgressView()
                    }
                    if !task.detail.isEmpty {
                        Text(task.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    if let sha = task.sha256 {
                        Text("SHA-256 \(String(sha.prefix(16)))…")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    HStack {
                        if task.state.isCancellable {
                            Button("Cancel", role: .destructive) { model.cancelTask(id: task.id) }
                        }
                        if task.state == .installing {
                            Text("Installing on the device; this step cannot be cancelled.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let raw = task.rawOutput, !raw.isEmpty {
                            Button("Copy output") { UIPasteboard.general.string = raw }
                        }
                    }
                    .font(.caption)
                }
                .padding(.vertical, 2)
            }
            Button("Clear finished tasks") { model.clearFinishedTasks() }
        } header: {
            Text("Tasks")
        }
    }

    private func stateLabel(_ state: InstallTaskState) -> String {
        switch state {
        case .queued: return String(localized: "Queued")
        case .resolving: return String(localized: "Resolving")
        case .downloading: return String(localized: "Downloading")
        case .verifying: return String(localized: "Verifying")
        case .pushing: return String(localized: "Sending")
        case .installing: return String(localized: "Installing")
        case .success: return String(localized: "Success")
        case .failure: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        case .downloadedOnly: return String(localized: "Downloaded")
        }
    }

    private func stateColor(_ state: InstallTaskState) -> Color {
        switch state {
        case .success, .downloadedOnly: return .green
        case .failure: return .red
        case .cancelled: return .secondary
        default: return .orange
        }
    }

    // MARK: History

    private var historySection: some View {
        Section {
            ForEach(model.history.items) { item in
                Button {
                    model.useHistoryItem(item)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                            Text(item.isGitHub ? "GitHub" : "APK")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                        Text(item.urlString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(historySubtitle(item)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { model.deleteHistory(id: item.id) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            Button("Clear history", role: .destructive) { confirmClearHistory = true }
        } header: {
            Text("History")
        } footer: {
            Text("Stored only on this device, with link query parameters removed. Tap an entry to refill the link.")
        }
    }

    private func historySubtitle(_ item: InstallHistoryItem) -> String {
        let date = DateFormatter.localizedString(from: item.lastUsedAt, dateStyle: .short, timeStyle: .short)
        switch item.lastResult {
        case .success: return "\(date) · \(String(localized: "Success"))"
        case .failure: return "\(date) · \(String(localized: "Failed"))"
        case .downloadedOnly: return "\(date) · \(String(localized: "Downloaded"))"
        case nil: return date
        }
    }
}
