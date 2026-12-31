import Foundation

// Pure remote-input logic (no SwiftUI / ADB dependencies) so it can be
// unit-tested standalone with `scripts/run-logic-tests.sh`.
//
// Chinese / Unicode text cannot go through `input text`, so remote input uses
// the open-source ADBKeyBoard IME (senzhk/ADBKeyBoard, GPL-2.0): the head unit
// installs it once, it becomes the default input method while remote input is
// in use, and text is delivered as base64 in an `ADB_INPUT_B64` broadcast.
// The APK is downloaded at runtime from the pinned upstream release URL and
// must match the pinned SHA-256 before it is installed.

enum RemoteInputCore {
    static let packageName = "com.android.adbkeyboard"
    static let imeComponent = "com.android.adbkeyboard/.AdbIME"
    static let apkURL = URL(string:
        "https://github.com/senzhk/ADBKeyBoard/releases/download/v2.4-dev/keyboardservice-debug.apk")!
    /// SHA-256 of keyboardservice-debug.apk from the v2.4-dev release above,
    /// verified 2026-12-31 (18,595 bytes, package com.android.adbkeyboard).
    static let apkSHA256 = "e0d0cf276b710cb34c46121f58720f5285a83ed410b0d45f57a0677b67dc2852"
    static let apkFilename = "keyboardservice-debug.apk"

    // MARK: Shell quoting

    /// Single-quote a value for POSIX shell; embedded quotes are escaped.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Command construction

    /// Base64 (UTF-8) broadcast; safe for Chinese, emoji and newlines.
    static func sendTextCommand(_ text: String) -> String {
        let base64 = Data(text.utf8).base64EncodedString()
        return "am broadcast -a ADB_INPUT_B64 --es msg \(shellQuoted(base64))"
    }

    /// Key event via ADBKeyBoard (67 = DEL/backspace, 66 = ENTER, 62 = SPACE).
    static func keyCodeCommand(_ code: Int) -> String {
        "am broadcast -a ADB_INPUT_CODE --ei code \(code)"
    }

    /// Clears the focused field (ADB_CLEAR_TEXT, available since ADBKeyBoard v2.0).
    static let clearTextCommand = "am broadcast -a ADB_CLEAR_TEXT"

    static var enableIMECommand: String { "ime enable \(imeComponent)" }
    static func setIMECommand(_ component: String) -> String {
        "ime set \(shellQuoted(component))"
    }

    /// One round trip: installed? / current default IME / enabled IME list.
    static var statusCommand: String {
        "pm path \(packageName); settings get secure default_input_method; ime list -s"
    }

    // MARK: Output parsing

    struct IMEStatus: Equatable {
        var installed = false
        var currentIME = ""
        var enabledIMEs: [String] = []

        var isActive: Bool { currentIME == RemoteInputCore.imeComponent }
        var isEnabled: Bool { enabledIMEs.contains(RemoteInputCore.imeComponent) }
    }

    /// Parses `statusCommand` output. `pm path` prints `package:/data/...`
    /// when installed and nothing when not; the default IME line follows,
    /// then one enabled IME component per line from `ime list -s`.
    static func parseStatus(_ output: String) -> IMEStatus {
        var status = IMEStatus()
        var rest: [String] = []
        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("package:") {
                status.installed = true
            } else {
                rest.append(line)
            }
        }
        // First non-package line is the default IME ("null" when unset);
        // the remaining lines are the enabled IME list.
        if let first = rest.first, first.contains("/") || first == "null" {
            status.currentIME = first == "null" ? "" : first
            status.enabledIMEs = Array(rest.dropFirst())
        } else {
            status.enabledIMEs = rest
        }
        return status
    }

    /// A component string is only ever handed back to `ime set` after this
    /// check, so a stray shell metacharacter can never reach the command.
    static func isPlausibleIMEComponent(_ value: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._/$"))
        return value.contains("/") && !value.isEmpty
            && value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
