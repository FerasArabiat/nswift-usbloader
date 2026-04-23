// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// GoldLeaf 0.10+ USB installer — port of upstream `com/usb/gl/GoldLeaf_010.java`.
//
// Scope:
//   • Implements the VIRT:/ drive commands needed to install NSPs from the
//     PC onto the Switch via GoldLeaf's "Remote PC" feature.
//   • Declares a single drive (VIRT) — no HOME:/ (user home browsing) or
//     SPEC:/ (file chooser) support. Unsupported commands return the
//     upstream EXCEPTION_CAUGHT or INVALID_INDEX packets, which is exactly
//     what GoldLeaf expects when those features are disabled. This keeps
//     the port small and removes the dependency on a file-chooser UI.
//
// All wire bytes are verified against the upstream Java source; changes
// must be mirrored there before "fixing" the Swift side.

import Foundation

public actor GoldLeafV010Installer {

    public enum Result: Sendable, Equatable {
        case completed
        case cancelled
    }

    private let transport: any Transport
    private let files: [(name: String, source: any NSPSource)]
    private let progress: (@Sendable (TransferProgress) -> Void)?

    private var virtDriveSize: Int64 {
        files.reduce(0) { $0 + $1.source.totalSize }
    }

    public init(
        transport: any Transport,
        files: [(name: String, source: any NSPSource)],
        progress: (@Sendable (TransferProgress) -> Void)? = nil
    ) {
        self.transport = transport
        self.files = files
        self.progress = progress
    }

    public func run() async throws -> Result {
        while true {
            try Task.checkCancellation()
            let packet = try await readRetryingTimeout()

            // Device-to-PC packets always start with GLCI. Ignore anything else.
            guard packet.count >= 5, packet.prefix(4) == GoldLeafProtocol.glciMagic else {
                continue
            }
            guard let command = GoldLeafProtocol.Command(rawValue: packet[packet.startIndex + 4]) else {
                try await write(GoldLeafProtocol.exceptionCaught)
                continue
            }

            switch command {
            case .getDriveCount:      try await handleGetDriveCount()
            case .getDriveInfo:       try await handleGetDriveInfo(packet: packet)
            case .getSpecialPathCount: try await handleGetSpecialPathCount()
            case .getSpecialPath:     try await write(GoldLeafProtocol.invalidIndex)
            case .getDirectoryCount:  try await handleGetDirectoryCount(packet: packet)
            case .getFileCount:       try await handleGetFileCount(packet: packet)
            case .getDirectory:       try await write(GoldLeafProtocol.invalidIndex)
            case .getFile:            try await handleGetFile(packet: packet)
            case .statPath:           try await handleStatPath(packet: packet)
            case .readFile:           try await handleReadFile(packet: packet)
            case .startFile, .endFile:
                try await write(GoldLeafProtocol.successPacket)
            case .selectFile:
                try await write(GoldLeafProtocol.selectionCancelled)
            case .create, .delete, .rename, .writeFile:
                try await write(GoldLeafProtocol.exceptionCaught)
            }
        }
    }

    // MARK: - Command handlers

    private func handleGetDriveCount() async throws {
        try await writePass(appending: ByteOrder.int32LE(1))
    }

    private func handleGetDriveInfo(packet: Data) async throws {
        let driveNo = Int(readInt32LE(packet, at: 8))
        guard driveNo == 0 else {
            try await write(GoldLeafProtocol.invalidIndex)
            return
        }
        let label = Data("Virtual".utf8)
        let letter = Data("VIRT".utf8)
        let totalFree = Data(count: 4)  // 0 free space — VIRT is read-only
        // total size: upstream truncates `long` to the low 4 bytes; do the same
        let totalSize = ByteOrder.uint64LE(UInt64(bitPattern: virtDriveSize)).prefix(4)

        var payload = Data()
        payload.append(ByteOrder.int32LE(Int32(label.count)))
        payload.append(label)
        payload.append(ByteOrder.int32LE(Int32(letter.count)))
        payload.append(letter)
        payload.append(totalFree)
        payload.append(totalSize)
        try await writePass(appending: payload)
    }

    private func handleGetSpecialPathCount() async throws {
        try await writePass(appending: ByteOrder.int32LE(0))
    }

    private func handleGetDirectoryCount(packet: Data) async throws {
        let (path, _) = try GoldLeafProtocol.readString(in: packet, at: 8)
        if path == "VIRT:/" {
            // VIRT has no subdirectories — report zero, omit a count payload to
            // match upstream's `writeGL_PASS("…")` variant that sends only the
            // success flag.
            try await write(GoldLeafProtocol.successPacket)
            return
        }
        try await write(GoldLeafProtocol.exceptionCaught)
    }

    private func handleGetFileCount(packet: Data) async throws {
        let (path, _) = try GoldLeafProtocol.readString(in: packet, at: 8)
        guard path == "VIRT:/" else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        try await writePass(appending: ByteOrder.int32LE(Int32(files.count)))
    }

    private func handleGetFile(packet: Data) async throws {
        let (path, consumed) = try GoldLeafProtocol.readString(in: packet, at: 8)
        guard path == "VIRT:/" else {
            try await write(GoldLeafProtocol.invalidIndex)
            return
        }
        let subIdx = Int(readInt32LE(packet, at: 8 + consumed))
        guard subIdx >= 0, subIdx < files.count else {
            try await write(GoldLeafProtocol.invalidIndex)
            return
        }
        let nameBytes = Data(files[subIdx].name.utf8)
        var payload = Data()
        payload.append(ByteOrder.int32LE(Int32(nameBytes.count)))
        payload.append(nameBytes)
        try await writePass(appending: payload)
    }

    private func handleStatPath(packet: Data) async throws {
        let (fullPath, _) = try GoldLeafProtocol.readString(in: packet, at: 8)
        guard fullPath.hasPrefix("VIRT:/") else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        let name = String(fullPath.dropFirst("VIRT:/".count))
        guard let file = files.first(where: { $0.name == name }) else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        var payload = Data()
        payload.append(GoldLeafProtocol.objectTypeFile)
        payload.append(ByteOrder.uint64LE(UInt64(bitPattern: file.source.totalSize)))
        try await writePass(appending: payload)
    }

    private func handleReadFile(packet: Data) async throws {
        let (fullPath, consumed) = try GoldLeafProtocol.readString(in: packet, at: 8)
        guard fullPath.hasPrefix("VIRT:/") else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        // offset and size are LE u64 following the path string
        let offsetStart = 8 + consumed
        let sizeStart   = offsetStart + 8
        guard packet.count >= sizeStart + 8 else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        // NOTE: upstream orders these (offset, size) but reads
        //   readFile(…, offset = arrToLongLE(readByte, 12+glString1.length()),
        //             size   = arrToLongLE(readByte, 12+glString1.length()+8));
        // so in layout terms: string … offset(8) … size(8). Mirror that.
        let offset = try ByteOrder.readUInt64LE(packet, at: offsetStart)
        let size   = try ByteOrder.readUInt64LE(packet, at: sizeStart)

        let name = String(fullPath.dropFirst("VIRT:/".count))
        guard let file = files.first(where: { $0.name == name }) else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }

        let chunk: Data
        do {
            chunk = try file.source.read(offset: Int64(offset), length: Int(size))
        } catch {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }
        guard chunk.count == Int(size) else {
            try await write(GoldLeafProtocol.exceptionCaught)
            return
        }

        // Two-packet reply: (1) pass + 8-byte size echo, (2) raw chunk (no framing)
        try await writePass(appending: ByteOrder.uint64LE(size))
        try await write(chunk)

        progress?(TransferProgress(
            fileName: name,
            totalBytes: file.source.totalSize,
            completedBytes: min(file.source.totalSize, Int64(offset) + Int64(size))
        ))
    }

    // MARK: - Framing helpers

    /// Build a PASS packet: success flag + payload, zero-padded to PACKET_SIZE.
    private func writePass(appending payload: Data) async throws {
        var packet = Data(count: GoldLeafProtocol.packetSize)
        packet.replaceSubrange(0..<GoldLeafProtocol.successFlag.count, with: GoldLeafProtocol.successFlag)
        let insertStart = GoldLeafProtocol.successFlag.count
        let insertEnd   = min(insertStart + payload.count, GoldLeafProtocol.packetSize)
        let slice = payload.prefix(insertEnd - insertStart)
        packet.replaceSubrange(insertStart..<insertEnd, with: slice)
        try await write(packet)
    }

    // MARK: - I/O

    private func write(_ data: Data) async throws {
        while true {
            try Task.checkCancellation()
            do {
                try await transport.write(data, timeout: GoldLeafProtocol.writeTimeout)
                return
            } catch USBError.transferTimeout {
                continue
            }
        }
    }

    private func readRetryingTimeout() async throws -> Data {
        while true {
            try Task.checkCancellation()
            do {
                return try await transport.read(maxBytes: GoldLeafProtocol.packetSize, timeout: GoldLeafProtocol.readTimeout)
            } catch USBError.transferTimeout {
                continue
            }
        }
    }

    // MARK: - Local helpers

    private func readInt32LE(_ data: Data, at offset: Int) -> Int32 {
        let u = UInt32(data[data.startIndex + offset])
            | (UInt32(data[data.startIndex + offset + 1]) << 8)
            | (UInt32(data[data.startIndex + offset + 2]) << 16)
            | (UInt32(data[data.startIndex + offset + 3]) << 24)
        return Int32(bitPattern: u)
    }
}
