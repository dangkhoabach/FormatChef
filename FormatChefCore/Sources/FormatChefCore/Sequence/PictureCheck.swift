import Foundation
import zlib

/// Finds pictures that are cut off or written over, where macOS says nothing and paints what is missing grey or not at all.
enum PictureCheck {
    /// Goes through the blocks of a PNG: each has a sum of its own, and the last one says that it is the last.
    static func isWholePNG(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var position = 8
            while position + 12 <= bytes.count {
                let length = Int(number(bytes, at: position)), end = position + 12 + length
                guard end <= bytes.count, let block = bytes.baseAddress?.advanced(by: position + 4) else { return false }
                let sum = crc32(0, block.assumingMemoryBound(to: UInt8.self), uInt(length + 4))
                guard UInt32(truncatingIfNeeded: sum) == number(bytes, at: end - 4) else { return false }
                if number(bytes, at: position + 4) == 0x4945_4E44 { return true }
                position = end
            }
            return false
        }
    }

    /// HEIC and AVIF are boxes after each other, each with its length: none may reach over the end.
    static func hasWholeBoxes(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let end = try? handle.seekToEnd() else { return false }
        defer { try? handle.close() }
        var position: UInt64 = 0
        while position < end {
            guard (try? handle.seek(toOffset: position)) != nil, let head = try? handle.read(upToCount: 16), head.count >= 8 else { return false }
            let length: UInt64? = head.withUnsafeBytes { bytes in
                switch number(bytes, at: 0) {
                // Until the end of the file.
                case 0: end - position
                // Too long for four bytes: eight more follow the name.
                case 1: bytes.count == 16 ? UInt64(number(bytes, at: 8)) << 32 | UInt64(number(bytes, at: 12)) : nil
                case let length: UInt64(length)
                }
            }
            guard let length, length >= 8, length <= end - position else { return false }
            position += length
        }
        return true
    }

    private static func number(_ bytes: UnsafeRawBufferPointer, at position: Int) -> UInt32 {
        UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: position, as: UInt32.self))
    }
}
