import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Top-left connection indicator lamp: green = connected, yellow = connecting /
/// waiting for authorization, gray = not connected. No text; the state is
/// exposed via accessibilityLabel only.
struct ConnectionIndicator: View {
    @EnvironmentObject private var manager: DeviceManager

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 11, height: 11)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
            .shadow(color: color.opacity(0.55), radius: manager.status == .connected ? 3 : 0)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch manager.status {
        case .connected: return .green
        case .connecting, .waitingAuthorization: return .yellow
        case .disconnected: return Color(.systemGray3)
        }
    }

    private var label: String {
        switch manager.status {
        case .connected: return String(localized: "Connected")
        case .connecting: return String(localized: "Connecting…")
        case .waitingAuthorization: return String(localized: "Waiting for authorization")
        case .disconnected: return String(localized: "Not connected")
        }
    }
}

struct NotConnectedView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("No device connected").font(.headline)
            Text("Connect to a device from the Device tab.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SharedFiles: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Files app picker. Uses UIKit directly because SwiftUI's `.fileImporter` sometimes ignores
/// the "Open" button when presented from a toolbar menu next to other sheets.
struct DocumentPicker: UIViewControllerRepresentable {
    var allowsMultipleSelection = true
    /// File types the picker offers. Defaults to any file (file management);
    /// APK installation passes `DocumentPicker.apkTypes`.
    var contentTypes: [UTType] = [.item]
    var onPick: ([URL]) -> Void

    static var apkTypes: [UTType] {
        [UTType(filenameExtension: "apk") ?? .data]
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // asCopy: the system copies the files into the app sandbox, so no security-scoped access is needed.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.allowsMultipleSelection = allowsMultipleSelection
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

private struct MessageAlert: ViewModifier {
    let title: LocalizedStringKey
    @Binding var message: String?

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }
}

extension View {
    func errorAlert(_ message: Binding<String?>) -> some View {
        modifier(MessageAlert(title: "Error", message: message))
    }

    func infoAlert(_ title: LocalizedStringKey, message: Binding<String?>) -> some View {
        modifier(MessageAlert(title: title, message: message))
    }
}

extension Int64 {
    var byteString: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
