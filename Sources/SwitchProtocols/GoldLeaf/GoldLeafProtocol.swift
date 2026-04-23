// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Wire constants for GoldLeaf 0.10+ protocol. Derived from upstream
// `com/usb/gl/GoldLeaf_010.java` and `GoldleafCmd.java`. Every packet on
// the wire is exactly PACKET_SIZE = 4096 bytes, zero-padded.
//
// Framing:
//   • Device → PC:   "GLCI" | cmd(u8) | pad(3) | arguments…
//   • PC → Device (PASS): "GLCO" | 0x00000000(u32) | payload…
//   • PC → Device (FAIL): "GLCO" | error magic at [6..8] | zero padding
//
// Strings on the wire use the `GlString010` format: length (LE u32) then
// UTF-8 bytes (no null terminator).

import Foundation

public enum GoldLeafProtocol {
    public static let packetSize = 4096

    /// Magic bytes at offset 0 in each command packet from the device.
    public static let glciMagic = Data("GLCI".utf8)
    /// Magic bytes at offset 0 in each response packet from the PC.
    public static let glcoMagic = Data("GLCO".utf8)

    /// Prefix for a successful response: "GLCO" | 0x0000_0000 (LE u32).
    public static let successFlag = Data([0x47, 0x4C, 0x43, 0x4F, 0x00, 0x00, 0x00, 0x00])

    /// Full success packet: `successFlag` + zero-padded to `packetSize`.
    public static let successPacket: Data = {
        var p = Data(count: packetSize)
        p.replaceSubrange(0..<successFlag.count, with: successFlag)
        return p
    }()

    /// Failure packets — one per error class. Match upstream's byte layout
    /// exactly: "GLCO" at [0..4], error magic at [6..8], rest zero.
    public static let exceptionCaught: Data = errorPacket(markerHigh: 0xF1, markerLow: 0xBA)
    public static let invalidIndex: Data = errorPacket(markerHigh: 0xF2, markerLow: 0xBA)
    public static let selectionCancelled: Data = errorPacket(markerHigh: 0xF4, markerLow: 0xBA)

    private static func errorPacket(markerHigh: UInt8, markerLow: UInt8) -> Data {
        var p = Data(count: packetSize)
        p[0] = 0x47; p[1] = 0x4C; p[2] = 0x43; p[3] = 0x4F   // "GLCO"
        p[4] = 0x00; p[5] = 0x00
        p[6] = markerHigh; p[7] = markerLow
        return p
    }

    /// Object-type tags in StatPath response (LE u32).
    public static let objectTypeFile: Data = Data([0x01, 0x00, 0x00, 0x00])
    public static let objectTypeDir:  Data = Data([0x02, 0x00, 0x00, 0x00])

    public static let readTimeout: TimeInterval = 1.000
    public static let writeTimeout: TimeInterval = 1.000

    public enum Command: UInt8 {
        case getDriveCount = 1
        case getDriveInfo = 2
        case statPath = 3
        case getFileCount = 4
        case getFile = 5
        case getDirectoryCount = 6
        case getDirectory = 7
        case startFile = 8
        case readFile = 9
        case writeFile = 10
        case endFile = 11
        case create = 12
        case delete = 13
        case rename = 14
        case getSpecialPathCount = 15
        case getSpecialPath = 16
        case selectFile = 17
    }

    /// Parse a `GlString010` — 4 byte LE length, then UTF-8 bytes — from
    /// `packet` starting at `offset`. Returns (string, bytesConsumed =
    /// 4 + utf8ByteCount).
    public static func readString(in packet: Data, at offset: Int) throws -> (value: String, bytesConsumed: Int) {
        guard packet.count >= offset + 4 else {
            throw GoldLeafError.malformedPacket("string length field out of range at \(offset)")
        }
        let lengthU32 = UInt32(packet[packet.startIndex + offset])
            | (UInt32(packet[packet.startIndex + offset + 1]) << 8)
            | (UInt32(packet[packet.startIndex + offset + 2]) << 16)
            | (UInt32(packet[packet.startIndex + offset + 3]) << 24)
        let length = Int(lengthU32)
        guard length >= 0, packet.count >= offset + 4 + length else {
            throw GoldLeafError.malformedPacket("string body out of range at \(offset) length \(length)")
        }
        let start = packet.startIndex + offset + 4
        let bytes = packet.subdata(in: start ..< start + length)
        let value = String(data: bytes, encoding: .utf8) ?? ""
        return (value, 4 + length)
    }
}

public enum GoldLeafError: Error, Equatable {
    case malformedPacket(String)
    case unsupportedCommand(UInt8)
}
