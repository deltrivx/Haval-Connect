import Foundation

// Standalone logic tests, compiled together with InstallCore.swift and
// GitHubResolver.swift by scripts/run-logic-tests.sh (no Xcode test host needed,
// which also avoids linking the device-only BoringSSL build into a simulator).

var failures = 0
func check(_ condition: Bool, _ name: String) {
    if condition {
        print("ok - \(name)")
    } else {
        failures += 1
        print("FAIL - \(name)")
    }
}
func checkThrows(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        check(false, name)
    } catch {
        check(true, name)
    }
}

// MARK: Input parsing

check(try! InstallInputParser.parse("https://example.com/app.apk?token=secret")
        == .directAPK(URL(string: "https://example.com/app.apk?token=secret")!),
      "direct apk link with query")
checkThrows("http link rejected") { _ = try InstallInputParser.parse("http://example.com/app.apk") }
checkThrows("non-apk link rejected") { _ = try InstallInputParser.parse("https://example.com/page.html") }
checkThrows("empty input rejected") { _ = try InstallInputParser.parse("  ") }
check(try! InstallInputParser.parse("https://github.com/deltrivx/Haval-Connect")
        == .github(owner: "deltrivx", repo: "Haval-Connect", tag: nil, branch: nil),
      "github repo link")
check(try! InstallInputParser.parse("https://github.com/deltrivx/Haval-Connect.git/")
        == .github(owner: "deltrivx", repo: "Haval-Connect", tag: nil, branch: nil),
      "github .git suffix and trailing slash")
check(try! InstallInputParser.parse("https://github.com/o/r/releases/latest")
        == .github(owner: "o", repo: "r", tag: nil, branch: nil),
      "github releases latest")
check(try! InstallInputParser.parse("https://github.com/o/r/releases/tag/v1.2.3")
        == .github(owner: "o", repo: "r", tag: "v1.2.3", branch: nil),
      "github release tag")
check(try! InstallInputParser.parse("https://github.com/o/r/tree/feature/x")
        == .github(owner: "o", repo: "r", tag: nil, branch: "feature/x"),
      "github branch with slash")
checkThrows("github issues link rejected") {
    _ = try InstallInputParser.parse("https://github.com/o/r/issues/1")
}

// MARK: Sanitization

check(InstallInputParser.sanitizedURLString("https://example.com/a.apk?token=secret#frag")
        == "https://example.com/a.apk",
      "history URL sanitization strips query and fragment")

// MARK: History

var history = InstallHistory()
history.record(rawURL: "https://example.com/a.apk?token=1", isGitHub: false, title: "a.apk", result: nil)
history.record(rawURL: "https://github.com/o/r", isGitHub: true, title: "o/r", result: .success)
history.record(rawURL: "https://example.com/a.apk?token=2", isGitHub: false, title: "a.apk", result: .failure)
check(history.items.count == 2, "history dedupes by sanitized URL")
check(history.items.first?.urlString == "https://example.com/a.apk", "history refresh moves entry to top")
check(history.items.first?.lastResult == .failure, "history result updated")
check(!history.items.contains { $0.urlString.contains("token") }, "history never stores tokens")
for i in 0..<60 {
    history.record(rawURL: "https://example.com/\(i).apk", isGitHub: false, title: "\(i).apk", result: nil)
}
check(history.items.count == InstallHistory.maxCount, "history capped at 50")
let firstID = history.items[0].id
history.remove(id: firstID)
check(!history.items.contains { $0.id == firstID }, "history single delete")
history.clear()
check(history.items.isEmpty, "history clear")

// Codable round trip with schema version
var coded = InstallHistory()
coded.record(rawURL: "https://github.com/o/r", isGitHub: true, title: "o/r", result: .downloadedOnly)
let data = try! JSONEncoder().encode(coded)
let decoded = try! JSONDecoder().decode(InstallHistory.self, from: data)
check(decoded == coded && decoded.schemaVersion == 1, "history codable round trip")

// MARK: State machine

check(InstallTaskState.queued.canTransition(to: .downloading), "queued -> downloading")
check(InstallTaskState.downloading.canTransition(to: .verifying), "downloading -> verifying")
check(InstallTaskState.verifying.canTransition(to: .downloadedOnly), "verifying -> downloadedOnly")
check(InstallTaskState.pushing.canTransition(to: .installing), "pushing -> installing")
check(InstallTaskState.installing.canTransition(to: .success), "installing -> success")
check(!InstallTaskState.installing.canTransition(to: .downloading), "installing -/-> downloading")
check(!InstallTaskState.success.canTransition(to: .failure), "terminal state has no transitions")
check(InstallTaskState.pushing.isCancellable && !InstallTaskState.installing.isCancellable,
      "cancellable only before pm install runs")

// MARK: Options

check(InstallOptions().flags == "-r", "default install flags are -r only")
var allOptions = InstallOptions()
allOptions.downgrade = true
allOptions.grantAll = true
allOptions.allowTest = true
check(allOptions.flags == "-r -d -g -t", "all install flags")

// MARK: Filename sanitization

check(APKValidator.sanitizedFilename("../../etc/passwd") == ".._.._etc_passwd.apk",
      "filename path traversal sanitized")
check(APKValidator.sanitizedFilename("") == "download.apk", "empty filename fallback")
check(APKValidator.sanitizedFilename("app.APK") == "app.APK", "apk extension preserved")
check(APKValidator.architectureWarning(filename: "app-x86_64.apk") != nil, "x86 warning")
check(APKValidator.architectureWarning(filename: "app-arm64-v8a.apk") == nil, "arm64 no warning")

// MARK: ZIP / APK validation

func makeZip(entries: [(name: String, content: Data)]) -> Data {
    var out = Data()
    var central = Data()
    func u16(_ v: Int) -> Data { Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }
    func u32(_ v: Int) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
    for entry in entries {
        let name = Data(entry.name.utf8)
        let offset = out.count
        out.append(u32(0x04034b50)); out.append(u16(20)); out.append(u16(0)); out.append(u16(0))
        out.append(u16(0)); out.append(u16(0)); out.append(u32(0))
        out.append(u32(entry.content.count)); out.append(u32(entry.content.count))
        out.append(u16(name.count)); out.append(u16(0))
        out.append(name); out.append(entry.content)

        central.append(u32(0x02014b50)); central.append(u16(20)); central.append(u16(20))
        central.append(u16(0)); central.append(u16(0)); central.append(u16(0)); central.append(u16(0))
        central.append(u32(0)); central.append(u32(entry.content.count)); central.append(u32(entry.content.count))
        central.append(u16(name.count)); central.append(u16(0)); central.append(u16(0))
        central.append(u16(0)); central.append(u16(0)); central.append(u32(0)); central.append(u32(offset))
        central.append(name)
    }
    let cdOffset = out.count
    out.append(central)
    out.append(u32(0x06054b50)); out.append(u16(0)); out.append(u16(0))
    out.append(u16(entries.count)); out.append(u16(entries.count))
    out.append(u32(central.count)); out.append(u32(cdOffset)); out.append(u16(0))
    return out
}

let tmp = FileManager.default.temporaryDirectory
let goodAPK = tmp.appendingPathComponent("logic-test-good.apk")
try! makeZip(entries: [("AndroidManifest.xml", Data([1, 2, 3])),
                       ("classes.dex", Data([4, 5]))]).write(to: goodAPK)
do {
    try APKValidator.validate(fileURL: goodAPK)
    check(true, "valid APK structure accepted")
} catch {
    check(false, "valid APK structure accepted (\(error))")
}
check((try! APKValidator.sha256Hex(fileURL: goodAPK)).count == 64, "sha256 hex length")

let noManifest = tmp.appendingPathComponent("logic-test-nomanifest.apk")
try! makeZip(entries: [("readme.txt", Data([1]))]).write(to: noManifest)
checkThrows("zip without manifest rejected") { try APKValidator.validate(fileURL: noManifest) }

let html = tmp.appendingPathComponent("logic-test-html.apk")
try! Data("<html>not found</html>".utf8).write(to: html)
checkThrows("html page rejected") { try APKValidator.validate(fileURL: html) }

let empty = tmp.appendingPathComponent("logic-test-empty.apk")
try! Data().write(to: empty)
checkThrows("empty file rejected") { try APKValidator.validate(fileURL: empty) }

// MARK: GitHub response parsing

let releaseJSON = """
{"tag_name":"v1.0","assets":[
 {"name":"app-arm64.apk","size":123,"browser_download_url":"https://github.com/o/r/releases/download/v1.0/app-arm64.apk"},
 {"name":"notes.txt","size":1,"browser_download_url":"https://github.com/o/r/releases/download/v1.0/notes.txt"},
 {"name":"insecure.apk","size":1,"browser_download_url":"http://example.com/insecure.apk"}
]}
"""
let releaseCandidates = GitHubResolver.candidates(fromRelease: Data(releaseJSON.utf8), owner: "o", repo: "r")
check(releaseCandidates?.count == 1 && releaseCandidates?.first?.filename == "app-arm64.apk",
      "release assets filtered to https apk")

let treeJSON = """
{"truncated":false,"tree":[
 {"path":"dist/app.apk","type":"blob","size":456},
 {"path":"src/Main.swift","type":"blob","size":10},
 {"path":"dist","type":"tree"}
]}
"""
let (treeCandidates, truncated) = GitHubResolver.candidates(
    fromTree: Data(treeJSON.utf8), owner: "o", repo: "r", branch: "main")
check(treeCandidates.count == 1 && !truncated
        && treeCandidates.first?.downloadURL.absoluteString
            == "https://raw.githubusercontent.com/o/r/main/dist/app.apk",
      "tree candidates resolve to raw URLs")

check(GitHubResolver.defaultBranch(fromRepo: Data(#"{"default_branch":"dev"}"#.utf8)) == "dev",
      "default branch parsing")

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)
