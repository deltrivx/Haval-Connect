import Foundation

// Standalone logic tests, compiled together with InstallCore.swift, GitHubResolver.swift,
// RemoteInputCore.swift and APKMetadata.swift by scripts/run-logic-tests.sh (no Xcode test host needed,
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

// MARK: Remote input commands (native input text / keyevent)

check(RemoteInputCore.prepare("hello world").commands == ["input text 'hello%sworld'"],
      "remote input space becomes %s")
check(RemoteInputCore.prepare("a'b $HOME `x` ; rm").commands
        == ["input text 'a'\\''b%s$HOME%s`x`%s;%srm'"],
      "remote input shell metacharacters quoted")
let mixed = RemoteInputCore.prepare("abc中文def")
check(mixed.commands == ["input text 'abcdef'"] && mixed.ignoredCount == 2 && mixed.sentCount == 6,
      "remote input non-ascii ignored and counted")
check(RemoteInputCore.prepare("one\n\ntwo").commands
        == ["input text 'one'", "input keyevent 66", "input keyevent 66", "input text 'two'"],
      "remote input multiline sends enter between lines")
check(RemoteInputCore.prepare("中文").isEmpty
        && RemoteInputCore.ignoredCount(in: "中文a") == 2,
      "remote input chinese only sends nothing")
check(RemoteInputCore.keyCodeCommand(RemoteInputCore.backspaceKeyCode) == "input keyevent 67",
      "remote input backspace key command")
let clearParts = RemoteInputCore.clearTextCommand.split(separator: " ")
check(clearParts.count == 2 + 1 + RemoteInputCore.clearBackspaceCount
        && clearParts[2] == "123" && clearParts.last == "67",
      "remote input clear is move-end plus backspaces in one command")
check(RemoteInputCore.shellQuoted("a'b") == "'a'\\''b'", "shell quote escaping")

// MARK: App list parsing

let pmOutput = """
package:/data/app/com.example.a/base.apk=com.example.a versionCode:12
package:/system/app/B/B.apk=com.example.b versionCode:3
<<SEP>>
package:com.example.b
<<SEP>>
package:com.example.a
<<SEP>>
package:com.example.c versionCode:7
"""
let parsedApps = AppListCore.parsePackages(pmOutput)
check(parsedApps.count == 3, "pm list parses all sections")
check(parsedApps.first { $0.packageName == "com.example.a" }?.versionCode == 12
        && parsedApps.first { $0.packageName == "com.example.a" }?.isSystem == false
        && parsedApps.first { $0.packageName == "com.example.a" }?.apkPath == "/data/app/com.example.a/base.apk",
      "pm list user app path and versionCode")
check(parsedApps.first { $0.packageName == "com.example.b" }?.isSystem == true
        && parsedApps.first { $0.packageName == "com.example.b" }?.isEnabled == false,
      "pm list system disabled app")
check(parsedApps.first { $0.packageName == "com.example.c" }?.isInstalled == false
        && parsedApps.first { $0.packageName == "com.example.c" }?.versionCode == 7,
      "pm list uninstalled app")
check(AppListCore.parseStatOutput("12345 /data/app/com.example.a/base.apk\n678 /system/app/B/B.apk\n")
        == ["/data/app/com.example.a/base.apk": 12345, "/system/app/B/B.apk": 678],
      "stat output parsing")
check(AppListCore.statCommand(paths: ["/data/app/a'b.apk"])
        == "stat -c '%s %n' '/data/app/a'\\''b.apk' 2>/dev/null",
      "stat command quoting")
check(AppListCore.formatBytes(812) == "812 B"
        && AppListCore.formatBytes(3_565_158) == "3.4 MB"
        && AppListCore.formatBytes(1_288_490_189) == "1.2 GB"
        && AppListCore.formatBytes(10_485_760) == "10 MB",
      "byte size formatting")

// MARK: APK metadata (synthetic binary manifest + resources.arsc)

func le16(_ value: Int) -> Data { Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]) }
func le32(_ value: UInt32) -> Data {
    Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
          UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
}
func padded4(_ data: Data) -> Data {
    var out = data
    while out.count % 4 != 0 { out.append(0) }
    return out
}

func makeStringPool(_ strings: [String], utf8: Bool) -> Data {
    var offsets = Data()
    var body = Data()
    for string in strings {
        offsets.append(le32(UInt32(body.count)))
        if utf8 {
            func length8(_ value: Int) -> Data {
                value < 0x80 ? Data([UInt8(value)])
                    : Data([UInt8(0x80 | (value >> 8)), UInt8(value & 0xFF)])
            }
            body.append(length8(string.utf16.count))
            body.append(length8(string.utf8.count))
            body.append(Data(string.utf8))
            body.append(0)
        } else {
            let units = Array(string.utf16)
            body.append(le16(units.count))
            for unit in units { body.append(le16(Int(unit))) }
            body.append(le16(0))
        }
    }
    let paddedBody = padded4(body)
    var chunk = Data()
    chunk.append(le16(0x0001)); chunk.append(le16(28))
    chunk.append(le32(UInt32(28 + offsets.count + paddedBody.count)))
    chunk.append(le32(UInt32(strings.count))); chunk.append(le32(0))
    chunk.append(le32(utf8 ? 0x100 : 0))
    chunk.append(le32(UInt32(28 + offsets.count))); chunk.append(le32(0))
    chunk.append(offsets); chunk.append(paddedBody)
    return chunk
}

struct FixtureAttribute { var name: Int; var raw: UInt32 = 0xFFFF_FFFF
                          var type: UInt8; var data: UInt32 }
struct FixtureElement { var name: Int; var attributes: [FixtureAttribute] }

func makeBinaryXML(pool: [String], utf8Pool: Bool = true,
                   resourceMap: [UInt32], elements: [FixtureElement]) -> Data {
    var body = makeStringPool(pool, utf8: utf8Pool)
    if !resourceMap.isEmpty {
        var map = Data()
        map.append(le16(0x0180)); map.append(le16(8))
        map.append(le32(UInt32(8 + resourceMap.count * 4)))
        for id in resourceMap { map.append(le32(id)) }
        body.append(map)
    }
    for element in elements {
        var chunk = Data()
        chunk.append(le16(0x0102)); chunk.append(le16(16))
        chunk.append(le32(UInt32(36 + element.attributes.count * 20)))
        chunk.append(le32(0)); chunk.append(le32(0xFFFF_FFFF))   // line, comment
        chunk.append(le32(0xFFFF_FFFF))                          // namespace
        chunk.append(le32(UInt32(element.name)))
        chunk.append(le16(20)); chunk.append(le16(20))
        chunk.append(le16(element.attributes.count))
        chunk.append(le16(0)); chunk.append(le16(0)); chunk.append(le16(0))
        for attribute in element.attributes {
            chunk.append(le32(0xFFFF_FFFF))
            chunk.append(le32(UInt32(attribute.name)))
            chunk.append(le32(attribute.raw))
            chunk.append(le16(8)); chunk.append(Data([0, attribute.type]))
            chunk.append(le32(attribute.data))
        }
        body.append(chunk)
    }
    var file = Data()
    file.append(le16(0x0003)); file.append(le16(8))
    file.append(le32(UInt32(8 + body.count)))
    file.append(body)
    return file
}

struct FixtureTypeChunk {
    var typeId: Int
    var language: String = ""
    var country: String = ""
    var density: Int = 0
    var entries: [(type: UInt8, data: UInt32)?]
}

func makeArsc(globalPool: [String], typeChunks: [FixtureTypeChunk]) -> Data {
    var packageBody = Data()
    for typeChunk in typeChunks {
        var entriesData = Data()
        var offsets = Data()
        for entry in typeChunk.entries {
            if let entry {
                offsets.append(le32(UInt32(entriesData.count)))
                entriesData.append(le16(8)); entriesData.append(le16(0))
                entriesData.append(le32(0))                       // key index
                entriesData.append(le16(8)); entriesData.append(Data([0, entry.type]))
                entriesData.append(le32(entry.data))
            } else {
                offsets.append(le32(0xFFFF_FFFF))
            }
        }
        let headerSize = 20 + 64
        var chunk = Data()
        chunk.append(le16(0x0201)); chunk.append(le16(headerSize))
        chunk.append(le32(UInt32(headerSize + offsets.count + entriesData.count)))
        chunk.append(Data([UInt8(typeChunk.typeId), 0])); chunk.append(le16(0))
        chunk.append(le32(UInt32(typeChunk.entries.count)))
        chunk.append(le32(UInt32(headerSize + offsets.count)))
        var config = Data(count: 64)
        config.replaceSubrange(0..<4, with: le32(64))
        for (index, byte) in Array(typeChunk.language.utf8).prefix(2).enumerated() {
            config[8 + index] = byte
        }
        for (index, byte) in Array(typeChunk.country.utf8).prefix(2).enumerated() {
            config[10 + index] = byte
        }
        config.replaceSubrange(14..<16, with: le16(typeChunk.density))
        chunk.append(config); chunk.append(offsets); chunk.append(entriesData)
        packageBody.append(padded4(chunk))
    }
    var package = Data()
    package.append(le16(0x0200)); package.append(le16(288))
    package.append(le32(UInt32(288 + packageBody.count)))
    package.append(le32(0x7F))
    package.append(Data(count: 288 - 12))
    package.append(packageBody)

    var body = makeStringPool(globalPool, utf8: false)
    body.append(package)
    var file = Data()
    file.append(le16(0x0002)); file.append(le16(12))
    file.append(le32(UInt32(12 + body.count)))
    file.append(le32(1))
    file.append(body)
    return file
}

func makeZipEntries(_ entries: [(name: String, content: Data, method: Int, compressed: Data)]) -> Data {
    var out = Data()
    var central = Data()
    for entry in entries {
        let name = Data(entry.name.utf8)
        let offset = out.count
        out.append(le32(0x0403_4B50)); out.append(le16(20)); out.append(le16(0))
        out.append(le16(entry.method)); out.append(le16(0)); out.append(le16(0))
        out.append(le32(0)); out.append(le32(UInt32(entry.compressed.count)))
        out.append(le32(UInt32(entry.content.count)))
        out.append(le16(name.count)); out.append(le16(0))
        out.append(name); out.append(entry.compressed)

        central.append(le32(0x0201_4B50)); central.append(le16(20)); central.append(le16(20))
        central.append(le16(0)); central.append(le16(entry.method))
        central.append(le16(0)); central.append(le16(0)); central.append(le32(0))
        central.append(le32(UInt32(entry.compressed.count)))
        central.append(le32(UInt32(entry.content.count)))
        central.append(le16(name.count)); central.append(le16(0)); central.append(le16(0))
        central.append(le16(0)); central.append(le16(0)); central.append(le32(0))
        central.append(le32(UInt32(offset)))
        central.append(name)
    }
    let cdOffset = out.count
    out.append(central)
    out.append(le32(0x0605_4B50)); out.append(le16(0)); out.append(le16(0))
    out.append(le16(entries.count)); out.append(le16(entries.count))
    out.append(le32(UInt32(central.count))); out.append(le32(UInt32(cdOffset)))
    out.append(le16(0))
    return out
}

/// Valid raw DEFLATE stream using stored blocks only.
func storedDeflate(_ content: Data) -> Data {
    var out = Data()
    var offset = 0
    repeat {
        let block = content[offset..<min(offset + 65_535, content.count)]
        out.append(offset + block.count >= content.count ? 1 : 0)
        out.append(le16(block.count))
        out.append(le16(block.count ^ 0xFFFF))
        out.append(block)
        offset += block.count
    } while offset < content.count
    return out
}

// Label 0x7f0a0000 (zh + default), icon 0x7f0b0000 (xxxhdpi png + anydpi xml)
let arsc = makeArsc(
    globalPool: ["测试应用", "res/mipmap-xxxhdpi/ic_launcher.png", "Default App",
                 "res/drawable/ic_launcher_foreground.png",
                 "res/mipmap-anydpi/ic_launcher.xml", "3.1"],
    typeChunks: [
        FixtureTypeChunk(typeId: 0x0A, language: "zh", country: "CN",
                         entries: [(type: 0x03, data: 0), (type: 0x03, data: 5)]),
        FixtureTypeChunk(typeId: 0x0A, entries: [(type: 0x03, data: 2), (type: 0x03, data: 5)]),
        FixtureTypeChunk(typeId: 0x0B, density: 640,
                         entries: [(type: 0x03, data: 1)]),
        FixtureTypeChunk(typeId: 0x0B, density: 0xFFFE,
                         entries: [(type: 0x03, data: 4)]),
        FixtureTypeChunk(typeId: 0x0C, density: 640,
                         entries: [(type: 0x03, data: 3)]),
    ])
let manifest = makeBinaryXML(
    pool: ["manifest", "application", "label", "icon", "versionName"],
    resourceMap: [0, 0, 0x0101_0001, 0x0101_0002, 0x0101_021C],
    elements: [
        FixtureElement(name: 0, attributes: [
            FixtureAttribute(name: 4, type: 0x01, data: 0x7F0A_0001),
        ]),
        FixtureElement(name: 1, attributes: [
            FixtureAttribute(name: 2, type: 0x01, data: 0x7F0A_0000),
            FixtureAttribute(name: 3, type: 0x01, data: 0x7F0B_0000),
        ]),
    ])
// Real DEFLATE (dynamic Huffman) vector: PNG signature + (i*7)%251, 2008 bytes.
let iconContent = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    + Data((0..<2000).map { UInt8(($0 * 7) % 251) })
let iconDeflated = Data([235, 12, 240, 115, 231, 229, 146, 226, 98, 96, 231, 19, 149, 81, 214, 50, 180, 176, 119, 243, 13, 137, 78, 202, 44, 40, 175, 107, 237, 153, 60, 107, 225, 138, 245, 219, 246, 30, 57, 125, 233, 230, 131, 231, 239, 190, 50, 114, 240, 139, 201, 170, 104, 27, 89, 58, 184, 251, 133, 198, 36, 103, 21, 86, 212, 183, 245, 78, 153, 189, 104, 229, 134, 237, 251, 142, 158, 185, 124, 235, 225, 139, 247, 223, 152, 56, 5, 196, 229, 84, 117, 140, 173, 28, 61, 252, 195, 98, 83, 178, 139, 42, 27, 218, 251, 166, 206, 89, 188, 106, 227, 142, 253, 199, 206, 94, 185, 253, 232, 229, 135, 239, 204, 92, 130, 18, 242, 106, 186, 38, 214, 78, 158, 1, 225, 113, 169, 57, 197, 85, 141, 29, 253, 211, 230, 46, 89, 189, 105, 231, 129, 227, 231, 174, 222, 121, 252, 234, 227, 15, 22, 110, 33, 73, 5, 117, 61, 83, 27, 103, 175, 192, 136, 248, 180, 220, 146, 234, 166, 206, 9, 211, 231, 45, 93, 179, 121, 215, 193, 19, 231, 175, 221, 125, 242, 250, 211, 79, 86, 30, 97, 41, 69, 13, 125, 51, 91, 23, 239, 160, 200, 132, 244, 188, 210, 154, 230, 174, 137, 51, 230, 47, 91, 187, 101, 247, 161, 147, 23, 174, 223, 123, 250, 230, 243, 47, 54, 94, 17, 105, 37, 77, 3, 115, 59, 87, 159, 224, 168, 196, 140, 252, 178, 218, 150, 238, 73, 51, 23, 44, 95, 183, 117, 207, 225, 83, 23, 111, 220, 127, 246, 246, 203, 168, 215, 71, 189, 62, 234, 245, 81, 175, 143, 122, 125, 212, 235, 195, 198, 235, 0])
let fixtureAPK = makeZipEntries([
    ("AndroidManifest.xml", manifest, 8, storedDeflate(manifest)),
    ("resources.arsc", arsc, 0, arsc),
    ("res/mipmap-xxxhdpi/ic_launcher.png", iconContent, 8, iconDeflated),
])
let fixtureMeta = APKMetadataParser.parse(apkData: fixtureAPK)
check(fixtureMeta.label == "测试应用", "apk label prefers zh config")
check(fixtureMeta.iconData == iconContent, "apk icon png via deflate inflate")
check(fixtureMeta.versionName == "3.1", "apk versionName via arsc reference")

// Partial fetch path: manifest + arsc alone give label/version/icon path.
let partialInfo = APKMetadataParser.parseManifest(manifestData: manifest, resourcesData: arsc)
check(partialInfo.label == "测试应用" && partialInfo.versionName == "3.1"
        && partialInfo.iconPath == "res/mipmap-xxxhdpi/ic_launcher.png",
      "partial manifest+arsc parse")
let manifestOnlyInfo = APKMetadataParser.parseManifest(manifestData: manifest, resourcesData: nil)
check(manifestOnlyInfo.label == nil && manifestOnlyInfo.versionName == nil,
      "manifest alone cannot resolve references")

// Adaptive icon: icon resource is XML, foreground drawable is the raster.
let adaptiveXML = makeBinaryXML(
    pool: ["adaptive-icon", "foreground", "drawable"],
    resourceMap: [0, 0, 0x0101_0199],
    elements: [FixtureElement(name: 1, attributes: [
        FixtureAttribute(name: 2, type: 0x01, data: 0x7F0C_0000),
    ])])
let adaptiveArsc = makeArsc(
    globalPool: ["res/mipmap-anydpi/ic_launcher.xml",
                 "res/drawable/ic_launcher_foreground.png"],
    typeChunks: [
        FixtureTypeChunk(typeId: 0x0B, density: 0xFFFE,
                         entries: [(type: 0x03, data: 0)]),
        FixtureTypeChunk(typeId: 0x0C, density: 640,
                         entries: [(type: 0x03, data: 1)]),
    ])
let foregroundPNG = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
let adaptiveAPK = makeZipEntries([
    ("AndroidManifest.xml", manifest, 0, manifest),
    ("resources.arsc", adaptiveArsc, 0, adaptiveArsc),
    ("res/mipmap-anydpi/ic_launcher.xml", adaptiveXML, 0, adaptiveXML),
    ("res/drawable/ic_launcher_foreground.png", foregroundPNG, 0, foregroundPNG),
])
check(APKMetadataParser.parse(apkData: adaptiveAPK).iconData == foregroundPNG,
      "adaptive icon foreground resolved")

// Literal label in the manifest, UTF-16 string pool.
let literalManifest = makeBinaryXML(
    pool: ["manifest", "application", "label", "icon", "Literal App", "versionName", "1.0"],
    utf8Pool: false,
    resourceMap: [0, 0, 0x0101_0001, 0x0101_0002, 0, 0x0101_021C, 0],
    elements: [
        FixtureElement(name: 0, attributes: [
            FixtureAttribute(name: 5, raw: 6, type: 0x03, data: 6),
        ]),
        FixtureElement(name: 1, attributes: [
            FixtureAttribute(name: 2, raw: 4, type: 0x03, data: 4),
        ]),
    ])
let literalAPK = makeZipEntries([("AndroidManifest.xml", literalManifest, 0, literalManifest)])
check(APKMetadataParser.parse(apkData: literalAPK).label == "Literal App",
      "apk literal label from utf16 pool")
check(APKMetadataParser.parse(apkData: literalAPK).versionName == "1.0",
      "apk literal versionName from manifest")

// Malformed inputs never crash and yield no metadata.
check(APKMetadataParser.parse(apkData: Data()).label == nil, "empty apk metadata nil")
check(APKMetadataParser.parse(apkData: Data("not a zip at all".utf8)).iconData == nil,
      "garbage apk metadata nil")
check(APKMetadataParser.parse(apkData: fixtureAPK.prefix(60)).label == nil,
      "truncated apk metadata nil")
let badManifestAPK = makeZipEntries([
    ("AndroidManifest.xml", Data([0x03, 0x00, 0xFF, 0xFF, 1, 2, 3]), 0,
     Data([0x03, 0x00, 0xFF, 0xFF, 1, 2, 3])),
])
check(APKMetadataParser.parse(apkData: badManifestAPK).label == nil,
      "bad manifest metadata nil")

// MARK: Partial entry fetch helpers

check(AppListCore.entryFetchAvailable(probeOutput: "/system/bin/unzip\n/system/bin/base64\n"),
      "entry fetch probe both tools")
check(!AppListCore.entryFetchAvailable(probeOutput: "/system/bin/unzip\n"),
      "entry fetch probe missing base64")
check(AppListCore.entryExtractCommand(apkPath: "/data/app/a'b/base.apk", entry: "AndroidManifest.xml")
        == "unzip -p '/data/app/a'\\''b/base.apk' 'AndroidManifest.xml' 2>/dev/null | base64",
      "entry extract command quoting")
check(AppListCore.decodeBase64Output("aGVs\nbG8=\n", maxBytes: 16) == Data("hello".utf8),
      "base64 output decode strips newlines")
check(AppListCore.decodeBase64Output("!!!", maxBytes: 16) == nil, "base64 garbage rejected")
check(AppListCore.decodeBase64Output("", maxBytes: 16) == nil, "base64 empty rejected")
check(AppListCore.decodeBase64Output("aGVsbG8=", maxBytes: 4) == nil, "base64 over cap rejected")

// MARK: Fullscreen policy_control

check(PolicyControlCore.parse("") == .default, "policy empty is default")
check(PolicyControlCore.parse("null") == .default, "policy null is default")
check(PolicyControlCore.parse("immersive.navigation=*") == .allApps, "policy all apps")
check(PolicyControlCore.parse("immersive.navigation=com.a,com.b")
        == .selected(["com.a", "com.b"]), "policy selected packages")
check(PolicyControlCore.parse("immersive.status=*") == .other("immersive.status=*"),
      "policy other value preserved")
check(PolicyControlCore.value(forSelected: ["com.a", "com.b", "com.a"])
        == "immersive.navigation=com.a,com.b", "policy value dedupes")
check(PolicyControlCore.value(forSelected: []) == nil, "policy empty selection nil")
check(PolicyControlCore.parse(PolicyControlCore.allAppsValue) == .allApps,
      "policy all-apps round trip")

// MARK: Terminal quick commands

check(TerminalQuickCommand.all.count == 20
        && TerminalQuickCommand.all.allSatisfy { !$0.titleKey.isEmpty && $0.command.hasPrefix("shell ") },
      "terminal quick commands have labels and commands")
check(TerminalQuickCommand.all.contains(
        TerminalQuickCommand(titleKey: "Fullscreen status",
                             command: "shell settings get global policy_control")),
      "terminal fullscreen shortcut mapping")

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)
