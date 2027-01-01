import SwiftUI
import UIKit

/// Toolbox > Remote input: type English text on the iPhone and send it to
/// the focused field on the head unit, like the Apple TV remote keyboard.
/// Uses Android's native `input text` / `input keyevent` only — nothing is
/// installed on the head unit. See RemoteInputCore for the command rules.
struct RemoteInputView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var manager: DeviceManager
    @StateObject private var model = RemoteInputModel()
    @State private var text = ""
    @State private var keepText = false
    @State private var showOffline = false
    @State private var offlineAlertShown = false
    @State private var isVisible = false
    @FocusState private var inputFocused: Bool

    private var ignoredCount: Int { RemoteInputCore.ignoredCount(in: text) }

    var body: some View {
        Form {
            inputSection
            keysSection
        }
        .navigationTitle("Remote input")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
        }
        .onAppear {
            isVisible = true
            model.attach(manager: manager)
            maybeShowOffline()
        }
        .onDisappear { isVisible = false }
        .onChange(of: manager.status) { status in
            if status == .connected {
                offlineAlertShown = false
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
        .errorAlert($model.error)
        .infoAlert("Remote input", message: $model.notice)
    }

    // MARK: Input

    private var inputSection: some View {
        Section {
            TextEditor(text: $text)
                .frame(minHeight: 96)
                .focused($inputFocused)
                .keyboardType(.asciiCapable)
                .autocapitalization(.none)
                .autocorrectionDisabled()
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Type here, then send to the head unit")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
            if ignoredCount > 0 {
                Label("\(ignoredCount) non-English character(s) will be ignored when sending.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Toggle("Keep text after sending", isOn: $keepText)
            Button {
                send(text, clearEditor: true)
            } label: {
                Label("Send", systemImage: "paperplane.fill")
            }
            .disabled(text.isEmpty || model.isBusy)
            Button {
                if let clipboard = UIPasteboard.general.string, !clipboard.isEmpty {
                    send(clipboard, clearEditor: false)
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
            Text("Tap a text field on the head unit first, then type here and send. English, digits and symbols only — no input method needs to be installed on the head unit, and its own keyboard is untouched.")
        }
    }

    private var keysSection: some View {
        Section {
            HStack(spacing: 8) {
                keyButton("Space", systemImage: "space") {
                    await model.sendKey(RemoteInputCore.spaceKeyCode)
                }
                keyButton("Backspace", systemImage: "delete.left") {
                    await model.sendKey(RemoteInputCore.backspaceKeyCode)
                }
                keyButton("Return", systemImage: "return") {
                    await model.sendKey(RemoteInputCore.enterKeyCode)
                }
            }
            Button(role: .destructive) {
                Task {
                    if ensureConnected() { _ = await model.clearField() }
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
                if ensureConnected() { _ = await action() }
            }
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy)
    }

    // MARK: Actions

    private func send(_ value: String, clearEditor: Bool) {
        Task {
            guard ensureConnected() else { return }
            if await model.send(value), clearEditor, !keepText {
                text = ""
            }
            inputFocused = true
        }
    }

    private func ensureConnected() -> Bool {
        guard manager.connection != nil else {
            maybeShowOffline()
            return false
        }
        return true
    }

    /// Offline popup: once per offline episode, same pattern as the terminal.
    private func maybeShowOffline() {
        guard manager.connection == nil, !offlineAlertShown else { return }
        offlineAlertShown = true
        showOffline = true
    }
}
