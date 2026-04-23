// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Little-endian helpers. Upstream uses custom `intToArrLE` / `arrToLongLE`
// utilities; these are the Swift equivalents. Kept separate so both TinFoil
// and GoldLeaf ports can share them.

import Foundation

enum ByteOrder {
    static func uint32LE(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ])
    }

    static func int32LE(_ value: Int32) -> Data {
        uint32LE(UInt32(bitPattern: value))
    }

    static func uint64LE(_ value: UInt64) -> Data {
        var bytes = Data(count: 8)
        for i in 0..<8 {
            bytes[i] = UInt8((value >> (8 * i)) & 0xFF)
        }
        return bytes
    }

    /// Read a little-endian unsigned 64-bit integer from `data` at `offset`.
    /// Throws if there aren't 8 bytes available.
    static func readUInt64LE(_ data: Data, at offset: Int) throws -> UInt64 {
        guard data.count >= offset + 8 else {
            throw ByteOrderError.shortRead(needed: 8, available: data.count - offset)
        }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[data.startIndex + offset + i]) << (8 * i)
        }
        return value
    }
}

enum ByteOrderError: Error, Equatable {
    case shortRead(needed: Int, available: Int)
}
