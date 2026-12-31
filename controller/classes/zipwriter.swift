//
//  zipwriter.swift
//  SnoopDecrypt
//
//  Minimal ZIP writer (store or raw-deflate) using the linked zlib.
//  Pairs with zipmgr.swift (the reader). 32-bit sizes — fine for folders
//  under 4 GB, which covers everything a file manager compresses by hand.
//

import Foundation

final class ZipWriter {
    private struct Central {
        let name: String
        let crc: UInt32
        let comp: UInt32
        let uncomp: UInt32
        let method: UInt16
        let offset: UInt32
        let isDir: Bool
    }

    private var out = Data()
    private var centrals: [Central] = []

    func addDirectory(_ name: String) {
        let n = name.hasSuffix("/") ? name : name + "/"
        writeEntry(name: n, data: Data(), isDir: true, compress: false)
    }

    func addFile(_ name: String, data: Data, compress: Bool = true) {
        writeEntry(name: name, data: data, isDir: false, compress: compress)
    }

    func finalize() -> Data {
        let cdStart = UInt32(truncatingIfNeeded: out.count)
        for c in centrals {
            let nameBytes = Array(c.name.utf8)
            out.append(le32(0x02014b50))
            out.append(le16(0x031E))        // version made by (unix)
            out.append(le16(20))            // version needed
            out.append(le16(0))             // flags
            out.append(le16(c.method))
            out.append(le16(0))             // mod time
            out.append(le16(0x21))          // mod date
            out.append(le32(c.crc))
            out.append(le32(c.comp))
            out.append(le32(c.uncomp))
            out.append(le16(UInt16(nameBytes.count)))
            out.append(le16(0))             // extra len
            out.append(le16(0))             // comment len
            out.append(le16(0))             // disk number
            out.append(le16(0))             // internal attrs
            out.append(le32(c.isDir ? 0x41ED0010 : 0x81A40000)) // external attrs
            out.append(le32(c.offset))
            out.append(contentsOf: nameBytes)
        }
        let cdSize = UInt32(truncatingIfNeeded: out.count) - cdStart
        out.append(le32(0x06054b50))
        out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(truncatingIfNeeded: centrals.count)))
        out.append(le16(UInt16(truncatingIfNeeded: centrals.count)))
        out.append(le32(cdSize))
        out.append(le32(cdStart))
        out.append(le16(0))                 // comment len
        return out
    }

    // MARK: - internals

    private func writeEntry(name: String, data: Data, isDir: Bool, compress: Bool) {
        let nameBytes = Array(name.utf8)
        let crc = isDir ? 0 : crc32OfData(data)
        var method: UInt16 = 0
        var payload = data
        if !isDir, compress, !data.isEmpty,
           let def = ZipWriter.rawDeflate(data), def.count < data.count {
            payload = def; method = 8
        }
        let offset = UInt32(truncatingIfNeeded: out.count)
        out.append(le32(0x04034b50))
        out.append(le16(20))                // version needed
        out.append(le16(0))                 // flags
        out.append(le16(method))
        out.append(le16(0))                 // mod time
        out.append(le16(0x21))              // mod date
        out.append(le32(crc))
        out.append(le32(UInt32(truncatingIfNeeded: payload.count)))
        out.append(le32(UInt32(truncatingIfNeeded: data.count)))
        out.append(le16(UInt16(nameBytes.count)))
        out.append(le16(0))                 // extra len
        out.append(contentsOf: nameBytes)
        out.append(payload)
        centrals.append(Central(name: name, crc: crc,
                                comp: UInt32(truncatingIfNeeded: payload.count),
                                uncomp: UInt32(truncatingIfNeeded: data.count),
                                method: method, offset: offset, isDir: isDir))
    }

    private func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
    private func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }

    private func crc32OfData(_ d: Data) -> UInt32 {
        guard !d.isEmpty else { return 0 }
        return d.withUnsafeBytes { buf in
            UInt32(truncatingIfNeeded: crc32(0, buf.bindMemory(to: Bytef.self).baseAddress, uInt(d.count)))
        }
    }

    static func rawDeflate(_ input: Data) -> Data? {
        var stream = z_stream()
        let initStatus = deflateInit2_(&stream, 6, 8 /*Z_DEFLATED*/, -15, 8,
                                       0 /*Z_DEFAULT_STRATEGY*/, zlibVersion(),
                                       Int32(MemoryLayout<z_stream>.size))
        guard initStatus == 0 else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunk = 64 * 1024
        var outBuf = [UInt8](repeating: 0, count: chunk)

        return input.withUnsafeBytes { (inPtr: UnsafeRawBufferPointer) -> Data? in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            while true {
                var ended = false
                var failed = false
                outBuf.withUnsafeMutableBufferPointer { ob in
                    stream.next_out = ob.baseAddress
                    stream.avail_out = uInt(chunk)
                    let s = deflate(&stream, 4 /*Z_FINISH*/)
                    let produced = chunk - Int(stream.avail_out)
                    if produced > 0, let base = ob.baseAddress {
                        output.append(base, count: produced)
                    }
                    if s == 1 { ended = true }        // Z_STREAM_END
                    else if s < 0 { failed = true }   // error
                }
                if failed { return nil }
                if ended { break }
            }
            return output
        }
    }
}
