import CryptoKit
import Darwin
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct ScreenUIAssetImageInspector: ScreenUIAssetInspector {
    static let maximumImageSize = 0x380000

    public init() {}

    public func inspectAssets(at url: URL) throws -> ScreenUIAssetArtifact {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Self.invalid("file cannot be opened") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0,
              status.st_mode & S_IFMT == S_IFREG,
              status.st_size > 0, status.st_size <= Self.maximumImageSize else {
            throw Self.invalid("expected a regular resource file of at most 3.5 MiB")
        }
        var data = Data()
        while data.count <= Self.maximumImageSize {
            let chunk = try handle.read(upToCount: min(65536, Self.maximumImageSize + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count == Int(status.st_size) else { throw Self.invalid("file size changed while reading") }
        return try Self.validate(data)
    }

    static func validate(_ data: Data) throws -> ScreenUIAssetArtifact {
        guard data.count >= 32, data.count <= maximumImageSize,
              data.prefix(4) == Data("MMAP".utf8),
              try u32(data, 4) == 0x10000,
              try u32(data, 24) == 0, try u32(data, 28) == 0,
              try u32(data, 20) == data.count - 32 else { throw invalid("MMAP header or exact length") }
        let nameSize = try u32(data, 8), count = try u32(data, 12)
        guard (1...64).contains(nameSize), nameSize % 4 == 0,
              (1...16).contains(count) else { throw invalid("MMAP table limits") }
        let stride = nameSize + 12, start = 32 + count * stride
        guard start <= data.count else { throw invalid("truncated file table") }
        var files: [String: Range<Int>] = [:]
        var occupied: [Range<Int>] = []
        for index in 0..<count {
            let row = 32 + index * stride
            let field = data[row..<(row + nameSize)]
            guard let end = field.firstIndex(of: 0), end > row,
                  field.suffix(from: end).allSatisfy({ $0 == 0 }),
                  field.prefix(upTo: end).allSatisfy({ (0x21...0x7e).contains($0) && $0 != 47 && $0 != 92 }),
                  let name = String(data: field.prefix(upTo: end), encoding: .ascii),
                  files[name] == nil else { throw invalid("invalid or duplicate file name") }
            let size = try u32(data, row + nameSize)
            let offset = try u32(data, row + nameSize + 4)
            guard offset <= data.count - start, size > 0,
                  size + 2 <= data.count - start - offset else { throw invalid("file range") }
            let marker = start + offset
            guard data[marker] == 0x5a, data[marker + 1] == 0x5a else { throw invalid("file marker") }
            let whole = marker..<(marker + 2 + size)
            guard !occupied.contains(where: { $0.overlaps(whole) }) else { throw invalid("overlapping files") }
            occupied.append(whole)
            files[name] = (marker + 2)..<whole.upperBound
        }
        let checksum = data.dropFirst(32).reduce(UInt32(0)) { $0 &+ UInt32($1) } & 0xffff
        guard try u32(data, 16) == Int(checksum) else { throw invalid("MMAP checksum") }
        for size in [16, 24, 26, 32] {
            guard let range = files["cjk\(size).bin"] else { throw invalid("required font is missing") }
            try validateFont(Data(data[range]), size: size)
        }
        guard let range = files["manifest.txt"], range.count <= 2048,
              data[range].allSatisfy({ $0 == 10 || (0x20...0x7e).contains($0) }),
              let manifest = String(data: data[range], encoding: .ascii) else { throw invalid("manifest encoding") }
        let lines = manifest.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, lines[0] == "SVUI1", lines[1] == "schema=1" else {
            throw invalid("manifest schema")
        }
        var values: [String: String] = [:]
        for line in lines.dropFirst(2) where !line.isEmpty {
            guard line.count <= 255, let separator = line.firstIndex(of: "=") else {
                throw invalid("manifest field")
            }
            let key = String(line[..<separator]), value = String(line[line.index(after: separator)...])
            guard key != "schema", values[key] == nil else { throw invalid("duplicate manifest field") }
            values[key] = value
        }
        guard let version = values["pack_version"], (1...15).contains(version.utf8.count),
              version.utf8.allSatisfy({ (0x21...0x7e).contains($0) }),
              values["sizes"] == nil || values["sizes"] == "16,24,26,32" else {
            throw invalid("pack_version or font sizes")
        }
        return ScreenUIAssetArtifact(metadata: .init(byteCount: data.count,
            sha256: hex(SHA256.hash(data: data)), schema: 1, packVersion: version), contents: data)
    }

    private static func validateFont(_ data: Data, size: Int) throws {
        guard data.count >= 48, try u32(data, 0) == 48,
              data[4..<8] == Data("head".utf8), try u32(data, 8) == 1,
              (Int(data[14]) | (Int(data[15]) << 8)) == size else { throw invalid("font head") }
        var offset = 48
        let tags = ["cmap", "loca", "glyf", "kern"]
        let expectedTables = Int(data[12]) | (Int(data[13]) << 8)
        guard expectedTables == 3 || expectedTables == 4 else { throw invalid("font table count") }
        var tables = 0
        while offset < data.count {
            guard offset + 8 <= data.count else { throw invalid("truncated font table") }
            let length = try u32(data, offset)
            guard length >= 8, length <= data.count - offset,
                  let tag = String(data: data[(offset + 4)..<(offset + 8)], encoding: .ascii),
                  tables < expectedTables, tag == tags[tables] else {
                throw invalid("font table range or type")
            }
            tables += 1
            offset += length
        }
        guard tables == expectedTables else { throw invalid("font table count") }
    }

    static func u32(_ data: Data, _ offset: Int) throws -> Int {
        guard offset >= 0, offset + 4 <= data.count else { throw invalid("truncated integer") }
        return (0..<4).reduce(0) { $0 | (Int(data[offset + $1]) << (8 * $1)) }
    }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func invalid(_ reason: String) -> ScreenUIAssetError { .invalidArtifact(reason) }
}
