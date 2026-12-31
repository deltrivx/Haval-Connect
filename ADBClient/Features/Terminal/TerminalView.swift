import SwiftUI
import UIKit

struct TerminalView: View {
    @Binding var selectedTab: Int
    @EnvironmentObject private var terminal: TerminalModel
    @EnvironmentObject private var manager: DeviceManager
    @FocusState private var inputFocused: Bool
    @AppStorage("terminalWarningShown") private var warningShown = false
    @State private var showWarning = false
    @State private var showOffline = false
    @State private var offlineAlertShown = false
    @State private var isVisible = false

    private let keys: [(String, String)] = [
        ("Ctrl-C", "\u{03}"), ("Ctrl-D", "\u{04}"), ("Tab", "\t"), ("Esc", "\u{1B}"),
        ("↑", "\u{1B}[A"), ("↓", "\u{1B}[B"), ("←", "\u{1B}[D"), ("→", "\u{1B}[C"), ("Ctrl-Z", "\u{1A}"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if manager.isInstallRunning {
                    Label("An install task is running; terminal input is locked until it finishes.",
                          systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.12))
                }
                TerminalTextView(text: terminal.text)
                    .onTapGesture { inputFocused = true }
                if terminal.isInteractive { keyBar }
                if !terminal.isInteractive && !terminal.isRunning { quickBar }
                inputBar
            }
            .background(Color.black)
            .navigationTitle(terminal.isInteractive ? Text("Shell") : Text("Terminal"))
            .onAppear {
                isVisible = true
                if !warningShown { showWarning = true } else { maybeShowOffline() }
            }
            .onDisappear { isVisible = false }
            .onChange(of: manager.status) { status in
                if status == .connected {
                    offlineAlertShown = false
                } else if status == .disconnected && isVisible {
                    maybeShowOffline()
                }
            }
            .alert("Terminal", isPresented: $showWarning) {
                Button("OK", role: .cancel) {
                    warningShown = true
                    maybeShowOffline()
                }
            } message: {
                Text("The terminal runs commands directly on the head unit, including destructive ones. Check each command before sending it.")
            }
            .alert("Device offline", isPresented: $showOffline) {
                Button("Go to connect") { selectedTab = 0 }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The device is not connected. Connect to the head unit first, then use the terminal.")
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { ConnectionIndicator() }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { terminal.clear() } label: { Label("Clear", systemImage: "trash") }
                        Button { UIPasteboard.general.string = terminal.text } label: {
                            Label("Copy output", systemImage: "doc.on.doc")
                        }
                        if !terminal.isRunning {
                            Button { run("shell") } label: { Label("Interactive shell", systemImage: "terminal") }
                            Button { run("logcat -v time") } label: { Label("Logcat", systemImage: "list.bullet.rectangle") }
                            Button { run("help") } label: { Label("Help", systemImage: "questionmark.circle") }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
    }

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(quickCommands, id: \.0) { item in
                    Button(item.0) { run(item.1) }
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(Color(white: 0.08))
        .disabled(manager.isInstallRunning || manager.connection == nil)
    }

    private var quickCommands: [(String, String)] {
        [
            (String(localized: "Model"), "shell getprop ro.product.model"),
            ("adb port", "shell getprop service.adb.tcp.port"),
            ("policy_control", "shell settings get global policy_control"),
            (String(localized: "Third-party apps"), "shell pm list packages -3"),
        ]
    }

    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(keys.indices, id: \.self) { index in
                    Button(keys[index].0) { terminal.sendKey(keys[index].1) }
                        .font(.caption.monospaced())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(Color(white: 0.08))
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            Text(terminal.isInteractive ? "$" : "adb>")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.green)
            TextField(terminal.isInteractive ? String(localized: "shell command") : String(localized: "command (e.g. shell ls /sdcard)"),
                      text: $terminal.input)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($inputFocused)
                .disabled((terminal.isRunning && !terminal.isInteractive) || manager.isInstallRunning)
                .onSubmit {
                    terminal.submit()
                    inputFocused = true
                }
            if !terminal.isInteractive {
                Button { terminal.historyPrevious() } label: { Image(systemName: "chevron.up") }
                Button { terminal.historyNext() } label: { Image(systemName: "chevron.down") }
            }
            if terminal.isRunning {
                Button { terminal.cancel() } label: { Image(systemName: "stop.circle.fill").foregroundStyle(.red) }
            } else {
                Button { terminal.submit() } label: { Image(systemName: "return") }
            }
        }
        .padding(10)
        .background(Color(white: 0.12))
    }

    /// Offline popup: once per offline episode, on entering the tab or on disconnect.
    private func maybeShowOffline() {
        guard manager.connection == nil, !offlineAlertShown, !showWarning else { return }
        offlineAlertShown = true
        showOffline = true
    }

    private func run(_ command: String) {
        terminal.input = command
        terminal.submit()
    }
}

/// Read-only, auto-scrolling monospaced text view (UITextView handles large output far better than Text).
struct TerminalTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .black
        view.textColor = UIColor(white: 0.92, alpha: 1)
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        view.alwaysBounceVertical = true
        view.dataDetectorTypes = []
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.text != text else { return }
        let atBottom = view.contentOffset.y >= view.contentSize.height - view.bounds.height - 40
        view.text = text
        if atBottom || text.utf8.count < 2000 {
            let length = (text as NSString).length
            if length > 0 { view.scrollRangeToVisible(NSRange(location: length - 1, length: 1)) }
        }
    }
}
