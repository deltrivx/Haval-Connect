import Foundation

// Pure-Foundation APK inspection: application label + launcher icon, read
// straight from the APK the head unit already has. No third-party code:
// ZIP central directory, raw DEFLATE inflate, binary AndroidManifest.xml
// and resources.arsc are parsed here so the logic tests can run standalone
// (`scripts/run-logic-tests.sh`). Every parser is bounds-checked and returns
// nil on malformed input instead of crashing — a weird APK must never take
// the app list down with it.

struct APKMetadata: Equatable {
    var label: String?
    var versionName: String?
    var iconData: Data?
}

/// Label / versionName / icon entry path read from the manifest alone
/// (plus resources.arsc when references need resolving). Lets callers
/// fetch just those two small entries instead of the whole APK.
struct APKManifestInfo: Equatable {
    var label: String?
    var versionName: String?
    var iconPath: String?
}

enum APKMetadataParser {
    /// Parses label/icon out of a whole APK held in memory.
    static func parse(apkData: Data) -> APKMetadata {
        var metadata = APKMetadata()
        guard let zip = ZipArchive(data: [UInt8](apkData)),
              let manifestData = zip.entryData(named: "AndroidManifest.xml", maxBytes: 32 << 20)
        else { return metadata }
        let resourcesData = zip.entryData(named: "resources.arsc", maxBytes: 128 << 20)
        let info = parseManifest(manifestData: manifestData, resourcesData: resourcesData)
        metadata.label = info.label
        metadata.versionName = info.versionName
        let resources = resourcesData.flatMap { ResourcesTable(data: $0) }
        if let path = info.iconPath {
            metadata.iconData = iconData(atPath: path, resources: resources, depth: 0) {
                zip.entryData(named: $0, maxBytes: 16 << 20)
            }
        }
        if metadata.iconData == nil {
            metadata.iconData = fallbackIcon(zip: zip)
        }
        return metadata
    }

    /// Label, versionName and icon entry path from `AndroidManifest.xml`,
    /// resolving resource references through `resources.arsc` when given.
    /// With no arsc, only literal values come back (callers may then fetch
    /// the arsc and re-parse). Never crashes on malformed input.
    static func parseManifest(manifestData: Data, resourcesData: Data?) -> APKManifestInfo {
        var info = APKManifestInfo()
        guard let elements = BinaryXML.parse(manifestData) else { return info }
        let resources = resourcesData.flatMap { ResourcesTable(data: $0) }
        if let manifest = elements.first(where: { $0.name == "manifest" }),
           let versionName = manifest.attribute(named: "versionName", resourceId: 0x0101_021C) {
            info.versionName = cleaned(resolveString(versionName, resources: resources,
                                                     preferIcon: false))
        }
        if let application = elements.first(where: { $0.name == "application" }) {
            if let label = application.attribute(named: "label", resourceId: 0x0101_0001) {
                info.label = cleaned(resolveString(label, resources: resources, preferIcon: false))
            }
            let iconAttribute = application.attribute(named: "icon", resourceId: 0x0101_0002)
                ?? application.attribute(named: "roundIcon", resourceId: 0x0101_053C)
            if let iconAttribute {
                info.iconPath = resolveString(iconAttribute, resources: resources, preferIcon: true)
            }
        }
        return info
    }

    /// Next entry path inside an adaptive-icon XML (foreground first, then
    /// background); nil when the XML has no raster drawable to follow.
    static func adaptiveIconPath(xmlData: Data, resourcesData: Data?) -> String? {
        guard let elements = BinaryXML.parse(xmlData) else { return nil }
        let resources = resourcesData.flatMap { ResourcesTable(data: $0) }
        for elementName in ["foreground", "background"] {
            if let element = elements.first(where: { $0.name == elementName }),
               let drawable = element.attribute(named: "drawable", resourceId: 0x0101_0199),
               let path = resolveString(drawable, resources: resources, preferIcon: true) {
                return path
            }
        }
        return nil
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reads the APK file (memory-mapped when possible) and parses it.
    static func parse(fileURL: URL) -> APKMetadata {
        guard let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]) else {
            return APKMetadata()
        }
        return parse(apkData: data)
    }

    // MARK: Value resolution

    private static func resolveString(_ value: BinaryXML.Value,
                                      resources: ResourcesTable?,
                                      preferIcon: Bool) -> String? {
        switch value {
        case .string(let string):
            return string.hasPrefix("@") ? nil : string
        case .reference(let resourceId):
            return resources?.resolve(resourceId, preferIcon: preferIcon)
        case .other:
            return nil
        }
    }

    /// Loads an icon file, following adaptive-icon XML to its foreground
    /// (then background) drawable when the icon resource is an XML.
    /// `fetch` supplies one APK entry by path (from the zip, or over ADB).
    private static func iconData(atPath path: String,
                                 resources: ResourcesTable?, depth: Int,
                                 fetch: (String) -> Data?) -> Data? {
        guard depth < 4 else { return nil }
        let lower = path.lowercased()
        if lower.hasSuffix(".png") || lower.hasSuffix(".webp")
            || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") {
            return fetch(path)
        }
        // Adaptive icon: <adaptive-icon><foreground android:drawable=.../>
        // A layer-list / vector drawable has no raster to show; give up then.
        guard lower.hasSuffix(".xml"), let xmlData = fetch(path),
              let elements = BinaryXML.parse(xmlData) else { return nil }
        for elementName in ["foreground", "background"] {
            guard let element = elements.first(where: { $0.name == elementName }),
                  let drawable = element.attribute(named: "drawable", resourceId: 0x0101_0199),
                  let drawablePath = resolveString(drawable, resources: resources, preferIcon: true),
                  let data = iconData(atPath: drawablePath, resources: resources,
                                      depth: depth + 1, fetch: fetch)
            else { continue }
            return data
        }
        return nil
    }

    /// Last resort when the manifest icon cannot be resolved: the largest
    /// launcher-looking raster in the APK, highest density first.
    private static func fallbackIcon(zip: ZipArchive) -> Data? {
        let densities = ["xxxhdpi", "xxhdpi", "xhdpi", "hdpi", "mdpi", "anydpi"]
        let candidates = zip.entryNames.filter { name in
            let lower = name.lowercased()
            return lower.contains("ic_launcher")
                && (lower.hasSuffix(".png") || lower.hasSuffix(".webp"))
        }
        let ranked = candidates.sorted { a, b in
            let rankA = densities.firstIndex { a.lowercased().contains($0) } ?? densities.count
            let rankB = densities.firstIndex { b.lowercased().contains($0) } ?? densities.count
            if rankA != rankB { return rankA < rankB }
            return (zip.uncompressedSize(of: a) ?? 0) > (zip.uncompressedSize(of: b) ?? 0)
        }
        guard let best = ranked.first else { return nil }
        return zip.entryData(named: best, maxBytes: 16 << 20)
    }
}

// MARK: - Little-endian byte access

private extension Array where Element == UInt8 {
    func u16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func u32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        return UInt32(self[offset]) | UInt32(self[offset + 1]) << 8
            | UInt32(self[offset + 2]) << 16 | UInt32(self[offset + 3]) << 24
    }

    func slice(at offset: Int, count length: Int) -> [UInt8]? {
        guard offset >= 0, length >= 0, offset + length <= count else { return nil }
        return Array(self[offset..<(offset + length)])
    }
}

// MARK: - ZIP

private struct ZipArchive {
    struct Entry {
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    private var entries: [String: Entry] = [:]

    var entryNames: [String] { Array(entries.keys) }

    init?(data: [UInt8]) {
        bytes = data
        // End of central directory: scan the tail (comment up to 64 KiB).
        let tailStart = max(0, data.count - (22 + 65_536))
        var eocd: Int?
        var index = data.count - 22
        while index >= tailStart {
            if data.u32(at: index) == 0x0605_4B50 { eocd = index; break }
            index -= 1
        }
        guard let eocd,
              let total = data.u16(at: eocd + 10),
              let directorySize = data.u32(at: eocd + 12),
              let directoryOffset = data.u32(at: eocd + 16),
              directoryOffset != 0xFFFF_FFFF, directorySize != 0xFFFF_FFFF
        else { return nil }

        var cursor = Int(directoryOffset)
        let directoryEnd = min(data.count, cursor + Int(directorySize))
        for _ in 0..<Int(total) {
            guard cursor + 46 <= directoryEnd, data.u32(at: cursor) == 0x0201_4B50,
                  let method = data.u16(at: cursor + 10),
                  let compressed = data.u32(at: cursor + 20),
                  let uncompressed = data.u32(at: cursor + 24),
                  let nameLength = data.u16(at: cursor + 28),
                  let extraLength = data.u16(at: cursor + 30),
                  let commentLength = data.u16(at: cursor + 32),
                  let localOffset = data.u32(at: cursor + 42),
                  compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF,
                  localOffset != 0xFFFF_FFFF,
                  let nameBytes = data.slice(at: cursor + 46, count: Int(nameLength))
            else { return nil }
            let name = String(decoding: nameBytes, as: UTF8.self)
            entries[name] = Entry(method: method,
                                  compressedSize: Int(compressed),
                                  uncompressedSize: Int(uncompressed),
                                  localHeaderOffset: Int(localOffset))
            cursor += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
    }

    func uncompressedSize(of name: String) -> Int? { entries[name]?.uncompressedSize }

    func entryData(named name: String, maxBytes: Int) -> Data? {
        guard let entry = entries[name], entry.uncompressedSize <= maxBytes,
              bytes.u32(at: entry.localHeaderOffset) == 0x0403_4B50,
              let nameLength = bytes.u16(at: entry.localHeaderOffset + 26),
              let extraLength = bytes.u16(at: entry.localHeaderOffset + 28)
        else { return nil }
        let dataStart = entry.localHeaderOffset + 30 + Int(nameLength) + Int(extraLength)
        guard let compressed = bytes.slice(at: dataStart, count: entry.compressedSize)
        else { return nil }
        switch entry.method {
        case 0:
            guard compressed.count == entry.uncompressedSize else { return nil }
            return Data(compressed)
        case 8:
            guard let inflated = Inflate.decompress(compressed,
                                                    expectedSize: entry.uncompressedSize)
            else { return nil }
            return Data(inflated)
        default:
            return nil
        }
    }
}

// MARK: - DEFLATE (RFC 1951, raw)

private enum Inflate {
    static func decompress(_ input: [UInt8], expectedSize: Int) -> [UInt8]? {
        var reader = BitReader(bytes: input)
        var output: [UInt8] = []
        output.reserveCapacity(min(expectedSize, 1 << 20))
        while true {
            guard let isFinal = reader.bits(1), let type = reader.bits(2) else { return nil }
            switch type {
            case 0:
                reader.alignToByte()
                guard let length = reader.alignedU16(),
                      let complement = reader.alignedU16(),
                      length == complement ^ 0xFFFF,
                      let stored = reader.alignedBytes(Int(length)) else { return nil }
                output.append(contentsOf: stored)
            case 1:
                guard let literal = Huffman(lengths: fixedLiteralLengths),
                      let distance = Huffman(lengths: [Int](repeating: 5, count: 30)),
                      inflateBlock(reader: &reader, literal: literal,
                                   distance: distance, output: &output,
                                   maxOutput: expectedSize)
                else { return nil }
            case 2:
                guard let (literal, distance) = dynamicTables(reader: &reader),
                      inflateBlock(reader: &reader, literal: literal,
                                   distance: distance, output: &output,
                                   maxOutput: expectedSize)
                else { return nil }
            default:
                return nil
            }
            if output.count > expectedSize { return nil }
            if isFinal == 1 { break }
        }
        return output.count == expectedSize ? output : nil
    }

    private static var fixedLiteralLengths: [Int] {
        [Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112)
            + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8)
    }

    private static func dynamicTables(reader: inout BitReader) -> (Huffman, Huffman)? {
        guard let literalCount = reader.bits(5).map({ $0 + 257 }),
              let distanceCount = reader.bits(5).map({ $0 + 1 }),
              let codeLengthCount = reader.bits(4).map({ $0 + 4 })
        else { return nil }
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount {
            guard let length = reader.bits(3) else { return nil }
            codeLengths[order[index]] = length
        }
        guard let codeHuffman = Huffman(lengths: codeLengths) else { return nil }
        var lengths: [Int] = []
        while lengths.count < literalCount + distanceCount {
            guard let symbol = codeHuffman.decode(reader: &reader) else { return nil }
            switch symbol {
            case 0...15:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last,
                      let extra = reader.bits(2) else { return nil }
                lengths.append(contentsOf: repeatElement(previous, count: extra + 3))
            case 17:
                guard let extra = reader.bits(3) else { return nil }
                lengths.append(contentsOf: repeatElement(0, count: extra + 3))
            case 18:
                guard let extra = reader.bits(7) else { return nil }
                lengths.append(contentsOf: repeatElement(0, count: extra + 11))
            default:
                return nil
            }
        }
        guard lengths.count == literalCount + distanceCount,
              let literal = Huffman(lengths: Array(lengths[..<literalCount]))
        else { return nil }
        // A stream with no distance codes at all is legal; give the decoder
        // a dummy table it will never actually use.
        var distanceLengths = Array(lengths[literalCount...])
        if distanceLengths.allSatisfy({ $0 == 0 }) { distanceLengths = [1] }
        guard let distance = Huffman(lengths: distanceLengths) else { return nil }
        return (literal, distance)
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23,
                                     27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163,
                                     195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97,
                                       129, 193, 257, 385, 513, 769, 1025, 1537, 2049,
                                       3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private static func inflateBlock(reader: inout BitReader, literal: Huffman,
                                     distance: Huffman, output: inout [UInt8],
                                     maxOutput: Int) -> Bool {
        while true {
            guard let symbol = literal.decode(reader: &reader) else { return false }
            switch symbol {
            case 0...255:
                output.append(UInt8(symbol))
            case 256:
                return true
            case 257...285:
                let lengthIndex = symbol - 257
                guard let extra = reader.bits(lengthExtra[lengthIndex]) else { return false }
                let length = lengthBase[lengthIndex] + extra
                guard let distanceSymbol = distance.decode(reader: &reader),
                      distanceSymbol < distanceBase.count,
                      let distanceExtraBits = reader.bits(distanceExtra[distanceSymbol])
                else { return false }
                let distanceValue = distanceBase[distanceSymbol] + distanceExtraBits
                guard distanceValue <= output.count else { return false }
                var source = output.count - distanceValue
                for _ in 0..<length {
                    output.append(output[source])
                    source += 1
                }
            default:
                return false
            }
            if output.count > maxOutput { return false }
        }
    }

    private struct BitReader {
        let bytes: [UInt8]
        private var byteIndex = 0
        private var bitIndex = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func bits(_ count: Int) -> Int? {
            var value = 0
            for shift in 0..<count {
                guard byteIndex < bytes.count else { return nil }
                if (bytes[byteIndex] >> bitIndex) & 1 == 1 {
                    value |= 1 << shift
                }
                bitIndex += 1
                if bitIndex == 8 {
                    bitIndex = 0
                    byteIndex += 1
                }
            }
            return value
        }

        mutating func alignToByte() {
            if bitIndex != 0 {
                bitIndex = 0
                byteIndex += 1
            }
        }

        mutating func alignedU16() -> Int? {
            guard bitIndex == 0, byteIndex + 2 <= bytes.count else { return nil }
            defer { byteIndex += 2 }
            return Int(bytes[byteIndex]) | Int(bytes[byteIndex + 1]) << 8
        }

        mutating func alignedBytes(_ count: Int) -> [UInt8]? {
            guard bitIndex == 0, byteIndex + count <= bytes.count else { return nil }
            defer { byteIndex += count }
            return Array(bytes[byteIndex..<(byteIndex + count)])
        }
    }

    /// Canonical Huffman decoder (puff-style counting decode).
    private struct Huffman {
        private let counts: [Int]   // per code length, index 0 unused
        private let symbols: [Int]  // sorted by (length, symbol)
        private let maxLength: Int

        init?(lengths: [Int]) {
            maxLength = lengths.max() ?? 0
            guard maxLength > 0, maxLength <= 15 else { return nil }
            var counts = [Int](repeating: 0, count: maxLength + 1)
            for length in lengths where length > 0 { counts[length] += 1 }
            // Reject over-subscribed codes; allow a single incomplete code
            // (one distance code of length 1 is legal in DEFLATE).
            var left = 1
            for length in 1...maxLength {
                left <<= 1
                left -= counts[length]
                if left < 0 { return nil }
            }
            var offsets = [Int](repeating: 0, count: maxLength + 1)
            for length in 1..<maxLength {
                offsets[length + 1] = offsets[length] + counts[length]
            }
            var symbols = [Int](repeating: 0, count: lengths.filter { $0 > 0 }.count)
            for (symbol, length) in lengths.enumerated() where length > 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
            self.counts = counts
            self.symbols = symbols
        }

        func decode(reader: inout BitReader) -> Int? {
            var code = 0
            var first = 0
            var index = 0
            for length in 1...maxLength {
                guard let bit = reader.bits(1) else { return nil }
                code = (code << 1) | bit
                let count = counts[length]
                if code - count < first {
                    let symbolIndex = index + (code - first)
                    return symbolIndex < symbols.count ? symbols[symbolIndex] : nil
                }
                index += count
                first = (first + count) << 1
            }
            return nil
        }
    }
}

// MARK: - Android string pool (ResStringPool)

private struct StringPool {
    private(set) var strings: [String?] = []

    /// Parses the pool chunk starting at `offset`; nil when malformed.
    init?(bytes: [UInt8], offset: Int) {
        guard bytes.u16(at: offset) == 0x0001,
              let headerSize = bytes.u16(at: offset + 2),
              let chunkSize = bytes.u32(at: offset + 4),
              let stringCount = bytes.u32(at: offset + 8),
              let flags = bytes.u32(at: offset + 16),
              let stringsStart = bytes.u32(at: offset + 20),
              stringCount <= 1_000_000,
              offset + Int(chunkSize) <= bytes.count
        else { return nil }
        let isUTF8 = flags & 0x100 != 0
        strings.reserveCapacity(Int(stringCount))
        for index in 0..<Int(stringCount) {
            guard let relative = bytes.u32(at: offset + Int(headerSize) + index * 4) else {
                strings.append(nil)
                continue
            }
            let position = offset + Int(stringsStart) + Int(relative)
            strings.append(isUTF8 ? Self.readUTF8(bytes, at: position)
                                  : Self.readUTF16(bytes, at: position))
        }
    }

    func string(at index: UInt32) -> String? {
        guard index != 0xFFFF_FFFF, Int(index) < strings.count else { return nil }
        return strings[Int(index)]
    }

    private static func readUTF8(_ bytes: [UInt8], at start: Int) -> String? {
        var cursor = start
        func length() -> Int? {
            guard cursor < bytes.count else { return nil }
            let first = bytes[cursor]
            cursor += 1
            if first & 0x80 == 0 { return Int(first) }
            guard cursor < bytes.count else { return nil }
            let second = bytes[cursor]
            cursor += 1
            return Int(first & 0x7F) << 8 | Int(second)
        }
        // Two lengths: UTF-16 character count, then UTF-8 byte count.
        guard length() != nil, let byteCount = length(),
              let slice = bytes.slice(at: cursor, count: byteCount) else { return nil }
        return String(decoding: slice, as: UTF8.self)
    }

    private static func readUTF16(_ bytes: [UInt8], at start: Int) -> String? {
        var cursor = start
        guard let first = bytes.u16(at: cursor) else { return nil }
        cursor += 2
        var length = Int(first)
        if first & 0x8000 != 0 {
            guard let second = bytes.u16(at: cursor) else { return nil }
            cursor += 2
            length = Int(first & 0x7FFF) << 16 | Int(second)
        }
        guard length <= 1_000_000,
              let slice = bytes.slice(at: cursor, count: length * 2) else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(length)
        for index in stride(from: 0, to: slice.count, by: 2) {
            units.append(UInt16(slice[index]) | UInt16(slice[index + 1]) << 8)
        }
        return String(decoding: units, as: UTF16.self)
    }
}

// MARK: - Binary XML (AXML)

private enum BinaryXML {
    enum Value {
        case string(String)
        case reference(UInt32)
        case other
    }

    struct Attribute {
        var name: String
        var resourceId: UInt32?
        var value: Value
    }

    struct Element {
        var name: String
        var attributes: [Attribute]

        func attribute(named name: String, resourceId: UInt32) -> Value? {
            attributes.first { $0.name == name || $0.resourceId == resourceId }?.value
        }
    }

    /// Returns all start elements in document order; nil when malformed.
    static func parse(_ data: Data) -> [Element]? {
        let bytes = [UInt8](data)
        guard bytes.u16(at: 0) == 0x0003,
              let headerSize = bytes.u16(at: 2),
              let fileSize = bytes.u32(at: 4)
        else { return nil }
        let end = min(bytes.count, Int(fileSize))
        var pool: StringPool?
        var resourceMap: [UInt32] = []
        var elements: [Element] = []
        var cursor = Int(headerSize)
        while cursor + 8 <= end {
            guard let type = bytes.u16(at: cursor),
                  let chunkHeaderSize = bytes.u16(at: cursor + 2),
                  let chunkSize = bytes.u32(at: cursor + 4),
                  chunkSize >= 8, cursor + Int(chunkSize) <= end
            else { return nil }
            switch type {
            case 0x0001:  // string pool
                pool = StringPool(bytes: bytes, offset: cursor)
            case 0x0180:  // resource map: attribute name index -> resource id
                let count = (Int(chunkSize) - Int(chunkHeaderSize)) / 4
                resourceMap = (0..<max(0, count)).map {
                    bytes.u32(at: cursor + Int(chunkHeaderSize) + $0 * 4) ?? 0
                }
            case 0x0102:  // start element
                if let pool,
                   let element = parseStartElement(bytes, offset: cursor,
                                                   pool: pool, resourceMap: resourceMap) {
                    elements.append(element)
                }
            default:
                break
            }
            cursor += Int(chunkSize)
        }
        return elements.isEmpty ? nil : elements
    }

    private static func parseStartElement(_ bytes: [UInt8], offset: Int,
                                          pool: StringPool,
                                          resourceMap: [UInt32]) -> Element? {
        // ResXMLTree_node (16) + attrExt: ns, name, attributeStart,
        // attributeSize, attributeCount, id/class/style indices.
        guard let nameIndex = bytes.u32(at: offset + 20),
              let name = pool.string(at: nameIndex),
              let attributeStart = bytes.u16(at: offset + 24),
              let attributeSize = bytes.u16(at: offset + 26),
              let attributeCount = bytes.u16(at: offset + 28),
              attributeSize >= 20
        else { return nil }
        var attributes: [Attribute] = []
        for index in 0..<Int(attributeCount) {
            let base = offset + 16 + Int(attributeStart) + index * Int(attributeSize)
            guard let attrNameIndex = bytes.u32(at: base + 4),
                  let rawValueIndex = bytes.u32(at: base + 8),
                  base + 20 <= bytes.count
            else { continue }
            let dataType = bytes[base + 15]
            let data = bytes.u32(at: base + 16) ?? 0
            let value: Value
            switch dataType {
            case 0x01:  // TYPE_REFERENCE
                value = .reference(data)
            case 0x03:  // TYPE_STRING
                value = pool.string(at: data).map(Value.string) ?? .other
            default:
                value = pool.string(at: rawValueIndex).map(Value.string) ?? .other
            }
            attributes.append(Attribute(
                name: pool.string(at: attrNameIndex) ?? "",
                resourceId: Int(attrNameIndex) < resourceMap.count
                    ? resourceMap[Int(attrNameIndex)] : nil,
                value: value))
        }
        return Element(name: name, attributes: attributes)
    }
}

// MARK: - resources.arsc (ResTable)

private struct ResourcesTable {
    private struct TypeChunk {
        var packageId: Int
        var typeId: Int
        var language: String   // "" = default config
        var country: String
        var density: Int       // 0 = default, 0xFFFE = anydpi, 0xFFFF = nodpi
        var offset: Int        // chunk start in the table bytes
        var headerSize: Int
        var entryCount: Int
        var entriesStart: Int
        var isSparse: Bool
    }

    private let bytes: [UInt8]
    private let globalPool: StringPool
    private var typeChunks: [TypeChunk] = []

    init?(data: Data) {
        let bytes = [UInt8](data)
        self.bytes = bytes
        guard bytes.u16(at: 0) == 0x0002,
              let headerSize = bytes.u16(at: 2),
              let fileSize = bytes.u32(at: 4)
        else { return nil }
        let end = min(bytes.count, Int(fileSize))
        var pool: StringPool?
        var chunks: [TypeChunk] = []
        var cursor = Int(headerSize)
        while cursor + 8 <= end {
            guard let type = bytes.u16(at: cursor),
                  let chunkHeaderSize = bytes.u16(at: cursor + 2),
                  let chunkSize = bytes.u32(at: cursor + 4),
                  chunkSize >= 8, cursor + Int(chunkSize) <= end
            else { return nil }
            switch type {
            case 0x0001 where pool == nil:
                pool = StringPool(bytes: bytes, offset: cursor)
            case 0x0200:  // package
                guard let packageId = bytes.u32(at: cursor + 8) else { return nil }
                chunks.append(contentsOf: Self.typeChunks(
                    bytes: bytes, packageOffset: cursor,
                    packageSize: Int(chunkSize), packageHeaderSize: Int(chunkHeaderSize),
                    packageId: Int(packageId)))
            default:
                break
            }
            cursor += Int(chunkSize)
        }
        guard let pool else { return nil }
        globalPool = pool
        typeChunks = chunks
    }

    private static func typeChunks(bytes: [UInt8], packageOffset: Int,
                                   packageSize: Int, packageHeaderSize: Int,
                                   packageId: Int) -> [TypeChunk] {
        var result: [TypeChunk] = []
        let packageEnd = packageOffset + packageSize
        var cursor = packageOffset + packageHeaderSize
        while cursor + 8 <= packageEnd {
            guard let type = bytes.u16(at: cursor),
                  let chunkHeaderSize = bytes.u16(at: cursor + 2),
                  let chunkSize = bytes.u32(at: cursor + 4),
                  chunkSize >= 8, cursor + Int(chunkSize) <= packageEnd
            else { break }
            if type == 0x0201, chunkHeaderSize >= 20,  // ResTable_type
               let entryCount = bytes.u32(at: cursor + 12),
               let entriesStart = bytes.u32(at: cursor + 16) {
                // ResTable_config starts at +20: size, mcc, mnc,
                // language[2], country[2], orientation, touchscreen, density…
                let config = cursor + 20
                let configSize = bytes.u32(at: config).map(Int.init) ?? 0
                func languageCode(at position: Int) -> String {
                    guard configSize >= position - config + 2,
                          position + 2 <= bytes.count else { return "" }
                    let pair = [bytes[position], bytes[position + 1]]
                    if pair == [0, 0] || pair[0] & 0x80 != 0 { return "" }
                    return String(decoding: pair.filter { $0 != 0 }, as: UTF8.self)
                }
                let density = configSize >= 16
                    ? Int(bytes.u16(at: config + 14) ?? 0) : 0
                result.append(TypeChunk(
                    packageId: packageId,
                    typeId: Int(bytes[cursor + 8]),
                    language: languageCode(at: config + 8),
                    country: languageCode(at: config + 10),
                    density: density,
                    offset: cursor,
                    headerSize: Int(chunkHeaderSize),
                    entryCount: Int(entryCount),
                    entriesStart: Int(entriesStart),
                    isSparse: bytes[cursor + 9] & 0x01 != 0))
            }
            cursor += Int(chunkSize)
        }
        return result
    }

    // MARK: Resolution

    /// Resolves a resource id to a string (label text or file path).
    /// Labels prefer zh, then the default config; icons prefer raster
    /// files at the highest density.
    func resolve(_ resourceId: UInt32, preferIcon: Bool) -> String? {
        let candidates = resolveAll(resourceId, depth: 0, seen: [])
        guard !candidates.isEmpty else { return nil }
        if preferIcon {
            return candidates.max { score($0, icon: true) < score($1, icon: true) }?.value
        }
        return candidates.max { score($0, icon: false) < score($1, icon: false) }?.value
    }

    private struct Candidate {
        var value: String
        var language: String
        var country: String
        var density: Int
    }

    private func score(_ candidate: Candidate, icon: Bool) -> Int {
        if icon {
            let lower = candidate.value.lowercased()
            let raster = lower.hasSuffix(".png") || lower.hasSuffix(".webp")
                || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
            let density: Int
            switch candidate.density {
            case 0: density = 160
            case 0xFFFE: density = 480   // anydpi (adaptive icon XML)
            case 0xFFFF: density = 160   // nodpi
            default: density = min(candidate.density, 640)
            }
            return (raster ? 10_000 : 0) + density
        }
        var value = 0
        if candidate.language == "zh" { value += 100 }
        if candidate.country == "CN" { value += 10 }
        if candidate.language.isEmpty { value += 50 }
        return value
    }

    private func resolveAll(_ resourceId: UInt32, depth: Int,
                            seen: Set<UInt32>) -> [Candidate] {
        guard depth < 8, !seen.contains(resourceId) else { return [] }
        let packageId = Int(resourceId >> 24)
        let typeId = Int(resourceId >> 16 & 0xFF)
        let entryIndex = Int(resourceId & 0xFFFF)
        var matching = typeChunks.filter { $0.packageId == packageId && $0.typeId == typeId }
        if matching.isEmpty, packageId == 0x7F {
            // App resources whose package chunk carries a different id.
            // Framework references (0x01…) must not fall back like this.
            matching = typeChunks.filter { $0.typeId == typeId }
        }
        var result: [Candidate] = []
        for chunk in matching {
            guard let value = entryValue(in: chunk, index: entryIndex) else { continue }
            switch value {
            case .string(let index):
                if let string = globalPool.string(at: index) {
                    result.append(Candidate(value: string, language: chunk.language,
                                            country: chunk.country, density: chunk.density))
                }
            case .reference(let target):
                // Alias: keep the outer config's language/density ranking.
                for inner in resolveAll(target, depth: depth + 1,
                                        seen: seen.union([resourceId])) {
                    result.append(Candidate(value: inner.value, language: chunk.language,
                                            country: chunk.country, density: chunk.density))
                }
            case .other:
                continue
            }
        }
        return result
    }

    private enum EntryValue {
        case string(UInt32)
        case reference(UInt32)
        case other
    }

    private func entryValue(in chunk: TypeChunk, index: Int) -> EntryValue? {
        let entryOffset: Int
        if chunk.isSparse {
            // Pairs of (entry index, offset / 4) after the header.
            var found: Int?
            for pair in 0..<chunk.entryCount {
                let base = chunk.offset + chunk.headerSize + pair * 4
                guard let sparseIndex = bytes.u16(at: base),
                      let sparseOffset = bytes.u16(at: base + 2) else { break }
                if Int(sparseIndex) == index {
                    found = Int(sparseOffset) * 4
                    break
                }
                if Int(sparseIndex) > index { break }
            }
            guard let found else { return nil }
            entryOffset = found
        } else {
            guard index < chunk.entryCount,
                  let offset = bytes.u32(at: chunk.offset + chunk.headerSize + index * 4),
                  offset != 0xFFFF_FFFF else { return nil }
            entryOffset = Int(offset)
        }
        let entry = chunk.offset + chunk.entriesStart + entryOffset
        guard let entrySize = bytes.u16(at: entry),
              let entryFlags = bytes.u16(at: entry + 2),
              entryFlags & 0x0001 == 0  // not a complex (bag) entry
        else { return nil }
        let value = entry + Int(entrySize)
        guard value + 8 <= bytes.count else { return nil }
        let dataType = bytes[value + 3]
        let data = bytes.u32(at: value + 4) ?? 0
        switch dataType {
        case 0x03: return .string(data)       // TYPE_STRING
        case 0x01: return .reference(data)    // TYPE_REFERENCE
        default: return .other
        }
    }
}

// MARK: - App list pure logic (pm output parsing, sizes)

/// Parsing/formatting helpers for the app list, kept free of SwiftUI and
/// DeviceManager so the standalone logic tests can cover them.
enum AppListCore {
    struct Entry: Equatable {
        var packageName: String
        var apkPath: String
        var versionCode: Int?
        var isSystem: Bool
        var isEnabled: Bool
        var isInstalled: Bool
    }

    /// Shell command fetching every list the app page needs in one round trip.
    /// `--show-versioncode` appends ` versionCode:<n>` to each line.
    static let listCommand =
        "pm list packages -f --show-versioncode 2>/dev/null; echo '<<SEP>>'; " +
        "pm list packages -d 2>/dev/null; echo '<<SEP>>'; " +
        "pm list packages -3 2>/dev/null; echo '<<SEP>>'; " +
        "pm list packages -u --show-versioncode 2>/dev/null"

    /// Parses `listCommand` output: installed (path=name), disabled,
    /// third-party and uninstalled-for-user sections, `<<SEP>>`-separated.
    static func parsePackages(_ output: String) -> [Entry] {
        let sections = output.components(separatedBy: "<<SEP>>")
        func lines(_ index: Int) -> [String] {
            guard index < sections.count else { return [] }
            return sections[index].split(whereSeparator: \.isNewline).compactMap { line in
                let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.hasPrefix("package:") ? String(text.dropFirst("package:".count)) : nil
            }
        }
        func splitVersion(_ text: String) -> (rest: String, versionCode: Int?) {
            guard let range = text.range(of: " versionCode:", options: .backwards) else {
                return (text, nil)
            }
            let digits = text[range.upperBound...].prefix { $0.isNumber }
            return (String(text[..<range.lowerBound]), Int(digits))
        }
        let disabled = Set(lines(1).map { splitVersion($0).rest })
        let thirdParty = Set(lines(2).map { splitVersion($0).rest })
        var result: [String: Entry] = [:]

        for line in lines(0) {
            let (entry, versionCode) = splitVersion(line)
            guard let equals = entry.lastIndex(of: "=") else { continue }
            let name = String(entry[entry.index(after: equals)...])
            guard !name.isEmpty else { continue }
            result[name] = Entry(packageName: name,
                                 apkPath: String(entry[..<equals]),
                                 versionCode: versionCode,
                                 isSystem: !thirdParty.contains(name),
                                 isEnabled: !disabled.contains(name),
                                 isInstalled: true)
        }
        for line in lines(3) {
            let (name, versionCode) = splitVersion(line)
            guard !name.isEmpty, result[name] == nil else { continue }
            result[name] = Entry(packageName: name, apkPath: "",
                                 versionCode: versionCode, isSystem: true,
                                 isEnabled: !disabled.contains(name),
                                 isInstalled: false)
        }
        return result.values.sorted { $0.packageName < $1.packageName }
    }

    /// One batched `stat` for APK sizes; callers batch ~50 paths per command
    /// to stay well under shell command-length limits.
    static func statCommand(paths: [String]) -> String {
        "stat -c '%s %n' " + paths.map(shellQuoted).joined(separator: " ") + " 2>/dev/null"
    }

    /// Parses `statCommand` output lines of `<size> <path>`.
    static func parseStatOutput(_ output: String) -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard let space = text.firstIndex(of: " "),
                  let size = Int64(text[..<space]) else { continue }
            let path = String(text[text.index(after: space)...])
                .trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { sizes[path] = size }
        }
        return sizes
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Human-readable byte size, e.g. `812 B`, `3.4 MB`, `1.2 GB`.
    static func formatBytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(bytes) B" }
        let text = String(format: "%.1f", value)
        return "\(text.hasSuffix(".0") ? String(text.dropLast(2)) : text) \(units[unit])"
    }

    /// Stable identity of one APK revision, for the metadata cache.
    static func cacheKey(packageName: String, versionCode: Int?, apkPath: String) -> String {
        "\(packageName)|\(versionCode.map(String.init) ?? "-")|\(apkPath)"
    }
}

// MARK: - Partial APK entry fetch (unzip -p | base64 over shell)

extension AppListCore {
    /// One-time probe: both tools must exist for partial entry fetch.
    static let entryFetchProbeCommand = "command -v unzip; command -v base64"

    static func entryFetchAvailable(probeOutput: String) -> Bool {
        probeOutput.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count >= 2
    }

    /// Streams one APK entry out as base64 text (shell output is text).
    static func entryExtractCommand(apkPath: String, entry: String) -> String {
        "unzip -p \(shellQuoted(apkPath)) \(shellQuoted(entry)) 2>/dev/null | base64"
    }

    /// Decodes base64 shell output (newlines stripped). Nil on garbage,
    /// empty output, or anything decoding past `maxBytes`.
    static func decodeBase64Output(_ output: String, maxBytes: Int) -> Data? {
        let compact = output.filter { !$0.isWhitespace }
        guard !compact.isEmpty, compact.count <= (maxBytes * 4 / 3) + 8,
              compact.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=" }),
              let data = Data(base64Encoded: compact),
              !data.isEmpty, data.count <= maxBytes
        else { return nil }
        return data
    }
}

// MARK: - Fullscreen policy_control pure logic

/// `settings get/put global policy_control` value handling:
/// empty = default, `immersive.navigation=*` = all apps,
/// `immersive.navigation=pkg1,pkg2` = selected apps only.
enum PolicyControlCore {
    enum State: Equatable {
        case `default`
        case allApps
        case selected([String])
        case other(String)
    }

    static func parse(_ raw: String) -> State {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty || value == "null" { return .default }
        for part in value.split(separator: ":") {
            let segment = part.trimmingCharacters(in: .whitespaces)
            guard segment.hasPrefix("immersive.navigation=") else { continue }
            let list = String(segment.dropFirst("immersive.navigation=".count))
            if list == "*" { return .allApps }
            let packages = list.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "*" }
            return packages.isEmpty ? .other(value) : .selected(packages)
        }
        return .other(value)
    }

    /// Value for a user-picked set; nil when the set is empty.
    static func value(forSelected packages: [String]) -> String? {
        var seen = Set<String>()
        let unique = packages.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { return nil }
        return "immersive.navigation=" + unique.joined(separator: ",")
    }

    static let allAppsValue = "immersive.navigation=*"
}

// MARK: - Terminal quick commands (Chinese label, English command)

/// Display title is a localization key; tapping fills and runs `command`.
struct TerminalQuickCommand: Equatable {
    var titleKey: String
    var command: String

    static let all: [TerminalQuickCommand] = [
        TerminalQuickCommand(titleKey: "Remount read-write",
                             command: "shell mount -o remount,rw /system"),
        TerminalQuickCommand(titleKey: "Remount read-only",
                             command: "shell mount -o remount,ro /system"),
        TerminalQuickCommand(titleKey: "Mount status",
                             command: "shell cat /proc/mounts | grep -E ' /system | /vendor '"),
        TerminalQuickCommand(titleKey: "Model", command: "shell getprop ro.product.model"),
        TerminalQuickCommand(titleKey: "Android version",
                             command: "shell getprop ro.build.version.release"),
        TerminalQuickCommand(titleKey: "ADB port", command: "shell getprop service.adb.tcp.port"),
        TerminalQuickCommand(titleKey: "IP address",
                             command: "shell ip addr show wlan0 | grep 'inet '"),
        TerminalQuickCommand(titleKey: "Fullscreen status",
                             command: "shell settings get global policy_control"),
        TerminalQuickCommand(titleKey: "Third-party apps", command: "shell pm list packages -3"),
        TerminalQuickCommand(titleKey: "All apps", command: "shell pm list packages"),
        TerminalQuickCommand(titleKey: "Foreground app",
                             command: "shell dumpsys activity activities | grep mResumedActivity"),
        TerminalQuickCommand(titleKey: "Storage space", command: "shell df -h /data /sdcard"),
        TerminalQuickCommand(titleKey: "Memory", command: "shell cat /proc/meminfo | head -5"),
        TerminalQuickCommand(titleKey: "Display size", command: "shell wm size; wm density"),
        TerminalQuickCommand(titleKey: "Input methods", command: "shell ime list -s"),
        TerminalQuickCommand(titleKey: "Current input method",
                             command: "shell settings get secure default_input_method"),
        TerminalQuickCommand(titleKey: "SELinux status", command: "shell getenforce"),
        TerminalQuickCommand(titleKey: "Current user", command: "shell id"),
        TerminalQuickCommand(titleKey: "Recent logs", command: "shell logcat -d -t 100"),
        TerminalQuickCommand(titleKey: "Reboot", command: "shell reboot"),
    ]
}
