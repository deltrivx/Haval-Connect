import Foundation
import CryptoKit

// Pure install logic (no SwiftUI / ADB dependencies) so it can be unit-tested
// standalone with `scripts/run-logic-tests.sh`.

enum InstallCoreError: LocalizedError, Equatable {
    case emptyInput
    case invalidURL
    case httpsRequired
    case notAPKLink
    case unsupportedGitHubLink
    case emptyFile
    case notZip
    case missingManifest
    case fileTooLarge
    case noCandidates
    case rateLimited(reset: Date?)
    case httpStatus(Int)
    case truncatedTree
    case cancelled

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return NSLocalizedString("Enter an APK link or a GitHub repository link.", comment: "")
        case .invalidURL:
            return NSLocalizedString("That does not look like a valid link.", comment: "")
        case .httpsRequired:
            return NSLocalizedString("Only HTTPS links are supported for online installation.", comment: "")
        case .notAPKLink:
            return NSLocalizedString("The link does not point to an .apk file or a GitHub repository.", comment: "")
        case .unsupportedGitHubLink:
            return NSLocalizedString("Unsupported GitHub link. Paste the repository, releases, or a release tag link.", comment: "")
        case .emptyFile:
            return NSLocalizedString("The downloaded file is empty.", comment: "")
        case .notZip:
            return NSLocalizedString("The file is not a valid APK (not a ZIP archive). It may be an HTML error page.", comment: "")
        case .missingManifest:
            return NSLocalizedString("The file is a ZIP but contains no AndroidManifest.xml, so it is not an APK.", comment: "")
        case .fileTooLarge:
            return NSLocalizedString("The file exceeds the 2 GB limit.", comment: "")
        case .noCandidates:
            return NSLocalizedString("No APK asset was found in that repository.", comment: "")
        case .rateLimited(let reset):
            if let reset {
                let time = DateFormatter.localizedString(from: reset, dateStyle: .none, timeStyle: .short)
                return String(format: NSLocalizedString("GitHub API rate limit reached. Try again after %@, or paste a direct APK link.", comment: ""), time)
            }
            return NSLocalizedString("GitHub API rate limit reached. Try again later, or paste a direct APK link.", comment: "")
        case .httpStatus(let code):
            return String(format: NSLocalizedString("Request failed (HTTP %lld).", comment: ""), code)
        case .truncatedTree:
            return NSLocalizedString("That repository is too large to list completely; no APK was found in the partial listing.", comment: "")
        case .cancelled:
            return NSLocalizedString("Cancelled.", comment: "")
        }
    }
}

// MARK: - Input parsing

enum ParsedInstallInput: Equatable {
    case directAPK(URL)
    case github(owner: String, repo: String, tag: String?, branch: String?)
}

enum InstallInputParser {
    static func parse(_ raw: String) throws -> ParsedInstallInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw InstallCoreError.emptyInput }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            throw InstallCoreError.invalidURL
        }
        guard scheme == "https" else {
            if scheme == "http" { throw InstallCoreError.httpsRequired }
            throw InstallCoreError.invalidURL
        }
        if host == "github.com" || host == "www.github.com" {
            return try parseGitHub(url)
        }
        // Direct APK link: path must end in .apk (query allowed, e.g. signed URLs).
        guard url.path.lowercased().hasSuffix(".apk") else { throw InstallCoreError.notAPKLink }
        return .directAPK(url)
    }

    private static func parseGitHub(_ url: URL) throws -> ParsedInstallInput {
        var parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { throw InstallCoreError.unsupportedGitHubLink }
        let owner = parts[0]
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard !owner.isEmpty, !repo.isEmpty else { throw InstallCoreError.unsupportedGitHubLink }
        parts = Array(parts.dropFirst(2))
        if parts.isEmpty {
            return .github(owner: owner, repo: repo, tag: nil, branch: nil)
        }
        switch parts[0] {
        case "releases":
            if parts.count == 1 || (parts.count == 2 && parts[1] == "latest") {
                return .github(owner: owner, repo: repo, tag: nil, branch: nil)
            }
            if parts.count == 3 && parts[1] == "tag" {
                return .github(owner: owner, repo: repo, tag: parts[2].removingPercentEncoding ?? parts[2], branch: nil)
            }
            throw InstallCoreError.unsupportedGitHubLink
        case "tree":
            guard parts.count >= 2 else { throw InstallCoreError.unsupportedGitHubLink }
            // Branch names with slashes are ambiguous in this URL form; take the
            // remainder as the branch name and let the API report if it is wrong.
            let branch = parts.dropFirst().joined(separator: "/")
            return .github(owner: owner, repo: repo, tag: nil, branch: branch)
        default:
            // A direct .apk blob/raw link inside a repo is treated as a direct link
            // only when it is a raw download URL; blob pages are HTML.
            if url.path.lowercased().hasSuffix(".apk"), parts.first == "releases" {
                return .directAPK(url)
            }
            throw InstallCoreError.unsupportedGitHubLink
        }
    }

    /// Removes query and fragment so signed-link tokens never reach disk.
    static func sanitizedURLString(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text) else { return text }
        components.query = nil
        components.fragment = nil
        return components.string ?? text
    }

    static func title(for input: ParsedInstallInput, raw: String) -> String {
        switch input {
        case .directAPK(let url):
            return url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        case .github(let owner, let repo, let tag, _):
            return tag.map { "\(owner)/\(repo) @ \($0)" } ?? "\(owner)/\(repo)"
        }
    }
}

// MARK: - History

enum InstallResultKind: String, Codable {
    case success, failure, downloadedOnly
}

struct InstallHistoryItem: Codable, Identifiable, Equatable {
    var id: UUID
    var urlString: String
    var isGitHub: Bool
    var title: String
    var lastUsedAt: Date
    var lastResult: InstallResultKind?
}

struct InstallHistory: Codable, Equatable {
    static let maxCount = 50
    var schemaVersion: Int = 1
    var items: [InstallHistoryItem] = []

    /// Records (or refreshes) an entry. The stored URL is always sanitized.
    mutating func record(rawURL: String, isGitHub: Bool, title: String,
                         result: InstallResultKind?, now: Date = Date()) {
        let clean = InstallInputParser.sanitizedURLString(rawURL)
        if let index = items.firstIndex(where: { $0.urlString == clean }) {
            var item = items.remove(at: index)
            item.title = title
            item.isGitHub = isGitHub
            item.lastUsedAt = now
            if let result { item.lastResult = result }
            items.insert(item, at: 0)
        } else {
            items.insert(InstallHistoryItem(id: UUID(), urlString: clean, isGitHub: isGitHub,
                                            title: title, lastUsedAt: now, lastResult: result), at: 0)
        }
        if items.count > Self.maxCount {
            items = Array(items.prefix(Self.maxCount))
        }
    }

    mutating func updateResult(rawURL: String, result: InstallResultKind, now: Date = Date()) {
        let clean = InstallInputParser.sanitizedURLString(rawURL)
        guard let index = items.firstIndex(where: { $0.urlString == clean }) else { return }
        items[index].lastResult = result
        items[index].lastUsedAt = now
        let item = items.remove(at: index)
        items.insert(item, at: 0)
    }

    mutating func remove(id: UUID) { items.removeAll { $0.id == id } }
    mutating func clear() { items.removeAll() }
}

// MARK: - Task state machine

enum InstallTaskState: String, Equatable {
    case queued, resolving, downloading, verifying, pushing, installing
    case success, failure, cancelled, downloadedOnly

    var isTerminal: Bool {
        switch self {
        case .success, .failure, .cancelled, .downloadedOnly: return true
        default: return false
        }
    }

    var isCancellable: Bool {
        switch self {
        case .queued, .resolving, .downloading, .verifying, .pushing: return true
        // Once `pm install` is running on the device it cannot be cancelled safely.
        case .installing, .success, .failure, .cancelled, .downloadedOnly: return false
        }
    }

    func canTransition(to next: InstallTaskState) -> Bool {
        if isTerminal { return false }
        if next == .failure || next == .cancelled { return true }
        switch (self, next) {
        case (.queued, .resolving), (.queued, .downloading), (.queued, .verifying),
             (.queued, .pushing),
             (.resolving, .downloading),
             (.downloading, .verifying),
             (.verifying, .pushing), (.verifying, .downloadedOnly),
             (.pushing, .installing),
             (.installing, .success):
            return true
        default:
            return false
        }
    }
}

// MARK: - Options

struct InstallOptions: Equatable {
    var replace = true
    var downgrade = false
    var grantAll = false
    var allowTest = false

    var flags: String {
        [replace ? "-r" : nil, downgrade ? "-d" : nil,
         grantAll ? "-g" : nil, allowTest ? "-t" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
}

enum LocalInstallMode: String, CaseIterable, Identifiable {
    case splitGroup
    case independent
    var id: String { rawValue }
}

// MARK: - Filename + APK validation

enum APKValidator {
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    static func sanitizedFilename(_ raw: String) -> String {
        var name = (raw.removingPercentEncoding ?? raw)
        name = name.replacingOccurrences(of: "/", with: "_")
        name = name.replacingOccurrences(of: "\\", with: "_")
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }
        if name.isEmpty || name == "." || name == ".." { name = "download.apk" }
        if !name.lowercased().hasSuffix(".apk") { name += ".apk" }
        if name.count > 120 {
            name = String(name.prefix(116)) + ".apk"
        }
        return name
    }

    /// Validates extension, size, ZIP structure and AndroidManifest.xml presence.
    static func validate(fileURL: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw InstallCoreError.emptyFile }
        guard size <= maxBytes else { throw InstallCoreError.fileTooLarge }
        let names = try zipEntryNames(fileURL: fileURL, fileSize: size)
        guard names.contains("AndroidManifest.xml") else { throw InstallCoreError.missingManifest }
    }

    /// Parses the ZIP End-Of-Central-Directory and central directory entry names.
    static func zipEntryNames(fileURL: URL, fileSize: Int64) throws -> [String] {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        // EOCD is at most 22 + 65535 bytes from the end.
        let tailLength = min(fileSize, Int64(22 + 65_535))
        try handle.seek(toOffset: UInt64(fileSize - tailLength))
        guard let tail = try handle.readToEnd(), tail.count >= 22 else {
            throw InstallCoreError.notZip
        }
        let bytes = [UInt8](tail)
        var eocd: Int? = nil
        var i = bytes.count - 22
        while i >= 0 {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard let eocd else { throw InstallCoreError.notZip }
        func u16(_ offset: Int) -> Int { Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8) }
        func u32(_ offset: Int) -> Int {
            Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
                | (Int(bytes[offset + 2]) << 16) | (Int(bytes[offset + 3]) << 24)
        }
        let entryCount = u16(eocd + 10)
        let cdSize = u32(eocd + 12)
        let cdOffset = u32(eocd + 16)
        guard cdOffset >= 0, cdSize >= 0, Int64(cdOffset + cdSize) <= fileSize else {
            throw InstallCoreError.notZip
        }
        try handle.seek(toOffset: UInt64(cdOffset))
        guard let cdData = try handle.read(upToCount: cdSize) else { throw InstallCoreError.notZip }
        let cd = [UInt8](cdData)
        var names: [String] = []
        var pos = 0
        for _ in 0..<entryCount {
            guard pos + 46 <= cd.count,
                  cd[pos] == 0x50, cd[pos + 1] == 0x4B, cd[pos + 2] == 0x01, cd[pos + 3] == 0x02 else {
                break
            }
            func cu16(_ offset: Int) -> Int { Int(cd[offset]) | (Int(cd[offset + 1]) << 8) }
            let nameLength = cu16(pos + 28)
            let extraLength = cu16(pos + 30)
            let commentLength = cu16(pos + 32)
            let nameStart = pos + 46
            guard nameStart + nameLength <= cd.count else { break }
            names.append(String(decoding: cd[nameStart..<(nameStart + nameLength)], as: UTF8.self))
            pos = nameStart + nameLength + extraLength + commentLength
        }
        guard !names.isEmpty else { throw InstallCoreError.notZip }
        return names
    }

    static func sha256Hex(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Filename hints: returns a warning key when the APK looks x86-only.
    static func architectureWarning(filename: String) -> String? {
        let lower = filename.lowercased()
        if lower.contains("x86") && !lower.contains("arm") {
            return NSLocalizedString("Filename suggests an x86 build; the head unit is ARM and may refuse it.", comment: "")
        }
        return nil
    }
}
