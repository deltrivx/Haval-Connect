import Foundation

// Pure remote-input logic (no SwiftUI / ADB dependencies) so it can be
// unit-tested standalone with `scripts/run-logic-tests.sh`.
//
// Remote input uses Android's native `input text` / `input keyevent` shell
// commands only — nothing is installed on the head unit and its input method
// is never touched. `input text` can only deliver printable ASCII, so this
// feature is English / digits / symbols only: non-ASCII characters are
// counted and reported to the user, never silently dropped.

enum RemoteInputCore {
    /// Key codes used by the editing keys (Android KeyEvent constants).
    static let spaceKeyCode = 62
    static let enterKeyCode = 66
    static let backspaceKeyCode = 67
    static let moveEndKeyCode = 123
    /// Backspaces sent after MOVE_END by "clear field". `input keyevent`
    /// accepts many key codes in one command, so clearing is one round trip.
    static let clearBackspaceCount = 256

    // MARK: Shell quoting

    /// Single-quote a value for POSIX shell; embedded quotes are escaped.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Text preparation

    struct PreparedText: Equatable {
        /// Shell commands to run in order on the head unit.
        var commands: [String] = []
        /// Characters that cannot be sent (non-ASCII / control characters).
        var ignoredCount = 0
        /// Printable ASCII characters that will be sent (newlines excluded).
        var sentCount = 0

        var isEmpty: Bool { commands.isEmpty }
    }

    /// Only printable ASCII (0x20...0x7E) can go through `input text`.
    static func isSendable(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1 else { return false }
        return (0x20...0x7E).contains(scalar.value)
    }

    /// How many characters of `text` would be ignored when sending.
    /// Newlines are not ignored — they become Enter key events.
    static func ignoredCount(in text: String) -> Int {
        prepare(text).ignoredCount
    }

    /// Turns user text into `input text` / `input keyevent` commands.
    ///
    /// - Lines are sent one by one with an Enter key event between them.
    /// - Spaces become `%s`, the escape `input text` understands.
    /// - The payload is single-quoted, so `$`, backticks, `;`, `'` etc.
    ///   reach the head unit literally.
    /// - Non-ASCII characters are skipped and counted in `ignoredCount`.
    static func prepare(_ text: String) -> PreparedText {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var prepared = PreparedText()
        let lines = normalized.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 {
                prepared.commands.append(keyCodeCommand(enterKeyCode))
            }
            var payload = ""
            for character in line {
                guard isSendable(character) else {
                    prepared.ignoredCount += 1
                    continue
                }
                prepared.sentCount += 1
                if character == " " {
                    payload += "%s"
                } else {
                    payload.append(character)
                }
            }
            if !payload.isEmpty {
                prepared.commands.append("input text \(shellQuoted(payload))")
            }
        }
        return prepared
    }

    // MARK: Key commands

    /// `input keyevent <code>` (62 = SPACE, 66 = ENTER, 67 = DEL).
    static func keyCodeCommand(_ code: Int) -> String {
        "input keyevent \(code)"
    }

    /// Clears the focused field: jump to the end, then a run of backspaces,
    /// all as one multi-key-code `input keyevent` command.
    static var clearTextCommand: String {
        let codes = [moveEndKeyCode] + Array(repeating: backspaceKeyCode,
                                             count: clearBackspaceCount)
        return "input keyevent " + codes.map(String.init).joined(separator: " ")
    }
}
