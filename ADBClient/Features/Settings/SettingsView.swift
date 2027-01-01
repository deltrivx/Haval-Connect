import SwiftUI
import UIKit

struct SettingsView: View {
    /// True when pushed inside another NavigationStack (device gear / toolbox).
    var embedded = false
    @EnvironmentObject private var manager: DeviceManager
    @State private var keyName = AdbKeyStore.shared.keyName
    @State private var publicKey = ""
    @State private var confirmRegenerate = false
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var content: some View {
            Form {
                Section {
                    TextField("Key name", text: $keyName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveName)
                } header: {
                    Text("Identity")
                } footer: {
                    Text("Name shown on the device in the list of debugging authorizations.")
                }

                Section("ADB public key") {
                    Text(publicKey.isEmpty ? "…" : publicKey)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(6)
                    Button {
                        UIPasteboard.general.string = publicKey
                        copied = true
                    } label: {
                        Label(copied ? String(localized: "Copied") : String(localized: "Copy public key"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        confirmRegenerate = true
                    } label: {
                        Label("Regenerate key", systemImage: "key")
                    }
                }

                Section("Local files") {
                    Text("Push, pull, extracted APKs and downloaded files are in the app's Documents folder: Files app > On My iPhone > Haval Connect.")
                        .font(.footnote)
                }

                Section("Information") {
                    LabeledContent("Version", value: versionText)
                    LabeledContent("ADB protocol", value: "0x01000001")
                    Text("Native ADB client: talks directly to adbd over TCP/TLS, without an adb server on a computer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("About") {
                    Text("Haval Connect is an unofficial open-source project, not affiliated with Great Wall Motor or the Haval brand.")
                        .font(.footnote)
                    Text("Haval Connect is developed and maintained in its own repository, licensed under GPL-3.0. Source code, releases and issue tracking are all in the project repository.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link(destination: URL(string: "https://github.com/deltrivx/Haval-Connect")!) {
                        Label("Project repository", systemImage: "link")
                    }
                    Link(destination: URL(string: "https://github.com/deltrivx/Haval-Connect/releases")!) {
                        Label("Releases", systemImage: "link")
                    }
                    Link(destination: URL(string: "https://github.com/deltrivx/Haval-Connect/issues")!) {
                        Label("Report an issue", systemImage: "link")
                    }
                }
            }
            .navigationTitle("Settings")
            .task { loadKey() }
            .onDisappear(perform: saveName)
            .confirmationDialog("Regenerate the key?", isPresented: $confirmRegenerate, titleVisibility: .visible) {
                Button("Regenerate", role: .destructive, action: regenerate)
            } message: {
                Text("All devices will need to authorize the app again (and, with wireless debugging, pair again).")
            }
            .errorAlert($error)
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private func saveName() {
        AdbKeyStore.shared.keyName = keyName.trimmed
        keyName = AdbKeyStore.shared.keyName
        loadKey()
    }

    private func loadKey() {
        do {
            publicKey = try AdbKeyStore.shared.publicKey()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func regenerate() {
        manager.disconnect()
        do {
            try AdbKeyStore.shared.regenerate()
            copied = false
            loadKey()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
