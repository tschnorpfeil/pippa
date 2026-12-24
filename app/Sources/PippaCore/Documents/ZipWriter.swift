import Foundation
import zlib

/// A small ZIP writer for the Office formats (`XLSXWriter`, `DOCXWriter`): deflated entries, no ZIP64, fixed dates so the
/// same content gives the same bytes.
enum ZipWriter {
    static func archive(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = entry.data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(entry.data.count))) }
            let packed = deflate(entry.data)
            let method: UInt16 = packed == nil ? 0 : 8
            let body = packed ?? entry.data
            let offset = UInt32(out.count)
            // 1980-01-01 00:00, the zero of DOS time.
            let shared: [Data] = [u16(20), u16(0x0800), u16(method), u16(0), u16(0x21), u32(crc), u32(UInt32(body.count)),
                                  u32(UInt32(entry.data.count)), u16(UInt16(name.count))]
            out.append(u32(0x0403_4B50)); shared.forEach { out.append($0) }; out.append(u16(0)); out.append(name); out.append(body)
            directory.append(u32(0x0201_4B50)); directory.append(u16(20)); shared.forEach { directory.append($0) }
            directory.append(u16(0)); directory.append(u16(0)); directory.append(u16(0)); directory.append(u16(0))
            directory.append(u32(0)); directory.append(u32(offset)); directory.append(name)
        }
        let start = UInt32(out.count)
        out.append(directory)
        out.append(u32(0x0605_4B50)); out.append(u16(0)); out.append(u16(0))
        out.append(u16(UInt16(entries.count))); out.append(u16(UInt16(entries.count)))
        out.append(u32(UInt32(directory.count))); out.append(u32(start)); out.append(u16(0))
        return out
    }

    /// Raw deflate; `nil` when storing is no larger.
    private static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(&stream) }
        var out = Data(count: Int(deflateBound(&stream, uLong(data.count))))
        let capacity = out.count
        let status = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = dst.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(capacity)
                return zlib.deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, Int(stream.total_out) < data.count else { return nil }
        return out.prefix(Int(stream.total_out))
    }

    private static func u16(_ value: UInt16) -> Data { Data([UInt8(value & 0xff), UInt8(value >> 8)]) }
    private static func u32(_ value: UInt32) -> Data { u16(UInt16(value & 0xffff)) + u16(UInt16(value >> 16)) }

    /// XML text content: entities, and the control characters XML 1.0 forbids dropped.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n": out.unicodeScalars.append(scalar)
            default:
                if scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}
