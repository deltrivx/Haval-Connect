import Foundation

/// Remote input over Android's native `input text` / `input keyevent`
/// commands. English, digits and symbols only; nothing is installed on the
/// head unit and its input method is never changed. Characters that cannot
/// be sent are counted and reported, never silently dropped.
@MainActor
final class RemoteInputModel: ObservableObject {
    @Published private(set) var isBusy = false
    @Published var error: String?
    @Published var notice: String?

    private weak var manager: DeviceManager?

    func attach(manager: DeviceManager) {
        self.manager = manager
    }

    /// Sends text to the focused field on the head unit.
    /// Returns true when at least one command was delivered.
    @discardableResult
    func send(_ text: String) async -> Bool {
        let prepared = RemoteInputCore.prepare(text)
        guard !prepared.isEmpty else {
            if prepared.ignoredCount > 0 {
                notice = String(localized:
                    "Nothing was sent: \(prepared.ignoredCount) non-English character(s) cannot be sent. Remote input supports English, digits and symbols only.")
            }
            return false
        }
        guard await run(prepared.commands) else { return false }
        if prepared.ignoredCount > 0 {
            notice = String(localized:
                "Sent, but \(prepared.ignoredCount) non-English character(s) were ignored. Remote input supports English, digits and symbols only.")
        }
        return true
    }

    @discardableResult
    func sendKey(_ code: Int) async -> Bool {
        await run([RemoteInputCore.keyCodeCommand(code)])
    }

    @discardableResult
    func clearField() async -> Bool {
        await run([RemoteInputCore.clearTextCommand])
    }

    private func run(_ commands: [String]) async -> Bool {
        guard let manager, manager.connection != nil else {
            error = AdbError.notConnected.localizedDescription
            return false
        }
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            for command in commands {
                _ = try await manager.shell(command)
            }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
