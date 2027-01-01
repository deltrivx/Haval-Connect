import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AppsView: View {
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var model = AppsModel()
    @State private var filter = AppFilter.user
    @State private var search = ""
    @State private var showImporter = false
    @State private var picked: [URL]?
    @State private var pendingInstall: [URL] = []
    @State private var actionResult: String?

    private var visible: [AppPackage] {
        model.packages
            .filter { app in
                filter.matches(app) && (search.isEmpty
                    || app.displayName.localizedCaseInsensitiveContains(search)
                    || app.id.localizedCaseInsensitiveContains(search))
            }
            .sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    private func count(of filter: AppFilter) -> Int {
        model.packages.filter { filter.matches($0) }.count
    }

    /// Segment titles carry counts where they fit on iPhone width.
    private func filterTitle(_ filter: AppFilter) -> String {
        switch filter {
        case .user, .all:
            return "\(filter.title) \(count(of: filter))"
        case .system, .disabled, .uninstalled:
            return filter.title
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if manager.connection == nil {
                    NotConnectedView()
                } else {
                    list
                }
            }
            .navigationTitle("Apps")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
                if manager.connection != nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button { showImporter = true } label: { Label("Install APK…", systemImage: "square.and.arrow.down") }
                            Button { Task { await model.load(manager) } } label: { Label("Refresh list", systemImage: "arrow.clockwise") }
                            Button { Task { await model.trimAllCaches(manager: manager) } } label: {
                                Label("Trim cache of all apps", systemImage: "sparkles")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showImporter, onDismiss: {
                // Present the install sheet only once the picker is fully gone.
                guard let urls = picked else { return }
                picked = nil
                let apks = urls.filter { $0.pathExtension.lowercased() == "apk" }
                if apks.isEmpty {
                    model.error = String(localized: "Select one or more .apk files.")
                } else {
                    pendingInstall = apks
                }
            }) {
                DocumentPicker(contentTypes: DocumentPicker.apkTypes) { urls in picked = urls }
                    .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { !pendingInstall.isEmpty }, set: { if !$0 { pendingInstall = [] } })) {
                InstallSheet(files: pendingInstall) { Task { await model.load(manager) } }
                    .environmentObject(manager)
            }
            .task(id: manager.endpoint) {
                if manager.connection != nil { await model.loadIfNeeded(manager) }
            }
            .onChange(of: filter) { _ in requestVisibleEnrichment() }
            .onChange(of: search) { _ in requestVisibleEnrichment() }
            .errorAlert($model.error)
            .infoAlert("Result", message: $actionResult)
            .infoAlert("Cache", message: $model.notice)
        }
    }

    private var list: some View {
        List {
            Picker("Filter", selection: $filter) {
                ForEach(AppFilter.allCases) { Text(filterTitle($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            if model.isLoading && model.packages.isEmpty {
                HStack { Spacer(); ProgressView("Loading apps…"); Spacer() }
            }
            if let progress = model.enrichProgress {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading app names and icons… \(progress.done)/\(progress.total)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(visible) { app in
                NavigationLink {
                    AppDetailView(app: app, model: model)
                } label: {
                    AppRow(app: app)
                }
                .swipeActions(edge: .trailing) {
                    if app.isInstalled {
                        Button { run(.forceStop, app) } label: { Label("Stop", systemImage: "stop.fill") }
                            .tint(.orange)
                    }
                }
                .swipeActions(edge: .leading) {
                    if app.isInstalled {
                        Button { run(.launch, app) } label: { Label("Launch", systemImage: "play.fill") }
                            .tint(.green)
                    }
                }
            }
            if !model.isLoading && visible.isEmpty {
                Text("No apps in this category.").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $search, prompt: "Search apps")
        .refreshable { await model.load(manager) }
        .overlay(alignment: .top) {
            if model.isLoading && !model.packages.isEmpty { ProgressView().padding(.top, 4) }
        }
    }

    /// Backfill names/icons for what is on screen (filter or search hits);
    /// other categories stay untouched until the user opens them.
    private func requestVisibleEnrichment() {
        guard manager.connection != nil else { return }
        model.requestEnrichment(for: visible, manager: manager)
    }

    private func run(_ action: AppAction, _ app: AppPackage) {
        Task { actionResult = await model.perform(action, on: app, manager: manager) }
    }
}

/// Real launcher icon when read from the APK; otherwise a stable
/// colored initial avatar derived from the package name.
struct AppIconView: View {
    let app: AppPackage
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let iconData = app.iconData, let image = UIImage(data: iconData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    avatarColor
                    Text(initial)
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .opacity(app.isInstalled && app.isEnabled ? 1 : 0.45)
        .accessibilityHidden(true)
    }

    private var initial: String {
        let name = app.displayName
        guard let first = name.first else { return "?" }
        return String(first).uppercased()
    }

    private var avatarColor: Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .red,
                                .orange, .green, .teal, .cyan, .brown]
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in app.id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

struct AppRow: View {
    let app: AppPackage

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(app: app)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if app.label != nil {
                    Text(app.id)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    TagLabel(app.isSystem ? "System" : "User",
                             app.isSystem ? .gray : .blue)
                    if !app.isEnabled { TagLabel("Disabled", .red) }
                    if !app.isInstalled { TagLabel("Removed", .orange) }
                    if let version = app.versionName ?? app.versionCode.map(String.init) {
                        TagLabel(verbatim: String(localized: "Version \(version)"), .secondary)
                    }
                    if let apkSize = app.apkSize {
                        TagLabel(verbatim: AppListCore.formatBytes(apkSize), .secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct TagLabel: View {
    let text: Text
    let color: Color

    init(_ text: LocalizedStringKey, _ color: Color) {
        self.text = Text(text)
        self.color = color
    }

    init(verbatim text: String, _ color: Color) {
        self.text = Text(verbatim: text)
        self.color = color
    }

    var body: some View {
        text
            .lineLimit(1)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

struct InstallSheet: View {
    let files: [URL]
    var onFinished: () -> Void

    @EnvironmentObject private var manager: DeviceManager
    @Environment(\.dismiss) private var dismiss
    @State private var replace = true
    @State private var downgrade = false
    @State private var grantAll = false
    @State private var allowTest = false
    @State private var status: String?
    @State private var isRunning = false
    @State private var result: String?
    @State private var error: String?

    private var flags: String {
        [replace ? "-r" : nil, downgrade ? "-d" : nil, grantAll ? "-g" : nil, allowTest ? "-t" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(files.count > 1 ? LocalizedStringKey("Split APKs (multiple install)") : "APK") {
                    ForEach(files, id: \.self) { Text($0.lastPathComponent).font(.footnote.monospaced()) }
                }
                Section("Options") {
                    Toggle("Replace if already installed (-r)", isOn: $replace)
                    Toggle("Allow downgrade (-d)", isOn: $downgrade)
                    Toggle("Grant all permissions (-g)", isOn: $grantAll)
                    Toggle("Allow test APKs (-t)", isOn: $allowTest)
                }
                Section {
                    Button {
                        Task { await install() }
                    } label: {
                        HStack {
                            Text("Install")
                            Spacer()
                            if isRunning { ProgressView() }
                        }
                    }
                    .disabled(isRunning)
                    if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                    if let result { Text(result).font(.footnote.monospaced()).foregroundStyle(.green) }
                }
            }
            .navigationTitle("Install APK")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(isRunning) }
            }
            .errorAlert($error)
        }
        .interactiveDismissDisabled(isRunning)
    }

    private func install() async {
        isRunning = true
        result = nil
        defer { isRunning = false }
        do {
            let copies = try LocalFiles.importCopies(of: files)
            defer { copies.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
            result = try await manager.install(files: copies, flags: flags) { status = $0 }
            status = nil
            onFinished()
        } catch {
            status = nil
            self.error = error.localizedDescription
        }
    }
}
