import SwiftUI
import UIKit

/// Toolbox > Remote input: type on the iPhone (pinyin composition included)
/// and commit whole text to the focused field on the head unit, like the
/// Apple TV remote keyboard. Chinese goes through the ADBKeyBoard IME;
/// see RemoteInputCore for the pinned APK source and hash.
struct RemoteInputView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var model = RemoteInputModel()
    @State private var text = ""
    @State private var keepText = false
    @State private var showOffline = false
    @State private var offlineAlertShown = false
    @State private var isVisible = false
    @State private var showNotReady = false
    @State private var showRestorePicker = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        Form {
            statusSection
            prepareSection
            inputSection
            keysSection
        }
        .navigationTitle("Remote input")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(manager.connection == nil || model.isBusy)
                .accessibilityLabel("Refresh status")
            }
        }
        .onAppear {
            isVisible = true
            model.attach(manager: manager)
            Task { await model.refresh() }
            maybeShowOffline()
        }
        .onDisappear { isVisible = false }
        .onChange(of: manager.status) { status in
            if status == .connected {
                offlineAlertShown = false
                Task { await model.refresh() }
            } else if status == .disconnected && isVisible {
                maybeShowOffline()
            }
        }
        .alert("Device offline", isPresented: $showOffline) {
            Button("Go to connect") { selectedTab = 0 }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The device is not connected. Connect to the head unit first, then use remote input.")
        }
        .alert("Remote input not ready", isPresented: $showNotReady) {
            Button("Prepare now") { Task { await model.prepare() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("ADBKeyBoard must be installed and set as the head unit's current input method before text can be sent.")
        }
        .confirmationDialog("Restore input method", isPresented: $showRestorePicker,
                            titleVisibility: .visible) {
            ForEach(restoreCandidates, id: \.self) { component in
                Button(component) { Task { _ = await model.setIME(component) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("No original input method was recorded. Choose one of the head unit's enabled input methods to switch back to.")
        }
        .errorAlert($model.error)
        .infoAlert("Remote input", message: $model.notice)
    }

    // MARK: Status

    private var statusSection: some View {
        Section {
            LabeledContent("Connection",
                           value: manager.connection == nil
                               ? String(localized: "Not connected")
                               : String(localized: "Connected"))
            LabeledContent("ADBKeyBoard",
                           value: !model.statusLoaded ? "…"
                               : model.status.installed ? String(localized: "Installed")
                                                        : String(localized: "Not installed"))
            LabeledContent("Current input method",
                           value: !model.statusLoaded ? "…"
                               : model.status.currentIME.isEmpty ? String(localized: "Unknown")
                                                                 : model.status.currentIME)
            LabeledContent("Original input method",
                           value: model.originalIME.isEmpty ? String(localized: "Not recorded yet")
                                                            : model.originalIME)
            if model.isReady {
                Label("Ready to send", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        } header: {
            Text("Status")
        }
    }

    // MARK: Prepare / restore

    private var prepareSection: some View {
        Section {
            Button {
                Task { await model.prepare() }
            } label: {
                Label(model.status.installed ? "Switch to ADBKeyBoard" : "Install and switch to ADBKeyBoard",
                      systemImage: "keyboard")
            }
            .disabled(manager.connection == nil || model.isBusy || model.isReady)
            Button {
                Task {
                    if !(await model.restoreOriginal()) {
                        showRestorePicker = true
                    }
                }
            } label: {
                Label("Restore original input method", systemImage: "arrow.uturn.backward")
            }
            .disabled(manager.connection == nil || model.isBusy)
            if model.isBusy {
                HStack(spacing: 10) {
                    ProgressView(value: model.downloadFraction)
                        .frame(maxWidth: 120)
                    Text(model.stepLabel ?? String(localized: "Working…"))
                        .font(.footnote)
                    Spacer()
                    Button("Cancel") { model.cancelDownload() }
                        .font(.footnote)
                }
            }
        } header: {
            Text("Setup")
        } footer: {
            Text("First use downloads the open-source ADBKeyBoard input method (GPL-2.0, senzhk/ADBKeyBoard v2.4-dev), verifies its pinned SHA-256, installs it on the head unit and switches to it; the original input method is recorded for restore. While ADBKeyBoard is active the head unit's own soft keyboard is replaced — restore the original when done.")
        }
    }

    private var restoreCandidates: [String] {
        model.status.enabledIMEs.filter { $0 != RemoteInputCore.imeComponent }
    }

    // MARK: Input

    private var inputSection: some View {
        Section {
            TextEditor(text: $text)
                .frame(minHeight: 96)
                .focused($inputFocused)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Type here, then send to the head unit")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            Toggle("Keep text after sending", isOn: $keepText)
            Button {
                send(text)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .disabled(text.isEmpty || model.isBusy)
            Button {
                if let clipboard = UIPasteboard.general.string, !clipboard.isEmpty {
                    send(clipboard)
                } else {
                    model.error = String(localized: "The clipboard is empty.")
                }
            } label: {
                Label("Paste clipboard and send", systemImage: "doc.on.clipboard")
            }
            .disabled(model.isBusy)
        } header: {
            Text("Input")
        } footer: {
            Text("Tap a text field on the head unit first. Pinyin composition happens on the iPhone; the finished text is sent as a whole, Chinese included.")
        }
    }

    private var keysSection: some View {
        Section {
            HStack(spacing: 8) {
                keyButton("Space", systemImage: "space") { await model.sendKey(62) }
                keyButton("Backspace", systemImage: "delete.left") { await model.sendKey(67) }
                keyButton("Return", systemImage: "return") { await model.sendKey(66) }
            }
            Button(role: .destructive) {
                Task {
                    if await ensureReady() { _ = await model.clearField() }
                }
            } label: {
                Label("Clear head unit text field", systemImage: "eraser")
            }
            .disabled(model.isBusy)
        } header: {
            Text("Editing keys")
        }
    }

    private func keyButton(_ title: LocalizedStringKey, systemImage: String,
                           action: @escaping () async -> Bool) -> some View {
        Button {
            Task {
                if await ensureReady() { _ = await action() }
            }
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy)
    }

    // MARK: Actions

    private func send(_ value: String) {
        Task {
            guard await ensureReady() else { return }
            if await model.send(value), !keepText {
                text = ""
            }
            inputFocused = true
        }
    }

    /// Refreshes state, then either proceeds or prompts to prepare — never
    /// sends into the void when ADBKeyBoard is not the active IME.
    private func ensureReady() async -> Bool {
        guard manager.connection != nil else {
            maybeShowOffline()
            return false
        }
        await model.refresh()
        if model.isReady { return true }
        showNotReady = true
        return false
    }

    /// Offline popup: once per offline episode, same pattern as the terminal.
    private func maybeShowOffline() {
        guard manager.connection == nil, !offlineAlertShown else { return }
        offlineAlertShown = true
        showOffline = true
    }
}
