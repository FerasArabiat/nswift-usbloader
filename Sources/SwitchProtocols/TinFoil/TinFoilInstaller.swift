// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Port of upstream `com/usb/TinFoil.java`. Speaks the Awoo USB installer
// protocol: announce a list of files, then respond to file-range requests
// from the console until it sends a CMD_EXIT. Upstream file is the ground
// truth for byte-level behavior — keep this in sync if upstream changes.

import Foundation

public actor TinFoilInstaller {

    public enum Result: Sendable, Equatable {
        case uploaded
        case cancelled
    }

    private let transport: any Transport
    private let files: [(name: String, source: any NSPSource)]
    private let progress: (@Sendable (TransferProgress) -> Void)?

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
        try await sendListOfFiles()
        return try await commandLoop()
    }

    // MARK: - Step 1: announce files

    private func sendListOfFiles() async throws {
        let fileList = buildFileList()
        let sizeBytes = ByteOrder.int32LE(Int32(fileList.count))

        try await writeRetryingTimeout(TinFoilProtocol.tul0)          // [1/4] handshake
        try await writeRetryingTimeout(sizeBytes)                     // [2/4] list length
        try await writeRetryingTimeout(TinFoilProtocol.eightZeroBytes) // [3/4] padding
        try await writeRetryingTimeout(fileList)                      // [4/4] list itself
    }

    private func buildFileList() -> Data {
        var builder = ""
        for file in files {
            builder.append(file.name)
            builder.append("\n")
        }
        return Data(builder.utf8)
    }

    // MARK: - Step 2: respond to commands

    private func commandLoop() async throws -> Result {
        while true {
            try Task.checkCancellation()
            let reply = try await readRetryingTimeout(max: TinFoilProtocol.readBufferSize)

            // Must have TUC0 magic and at least 9 bytes (so `reply[8]` is valid).
            guard reply.count >= 12 else { continue }
            guard reply.prefix(4) == TinFoilProtocol.tuc0 else { continue }

            guard let command = TinFoilProtocol.Command(rawValue: reply[reply.startIndex + 8]) else {
                continue
            }

            switch command {
            case .exit:
                return .uploaded
            case .fileRangeDefault, .fileRangeAlternative:
                try await handleFileRange()
            }
        }
    }

    private func handleFileRange() async throws {
        let header = try await readRetryingTimeout(max: TinFoilProtocol.readBufferSize)
        guard header.count >= 16 else {
            throw TinFoilError.deviceSentShortHeader(header.count)
        }
        let sizeBytes = header.subdata(in: header.startIndex ..< header.startIndex + 8)
        let size = try ByteOrder.readUInt64LE(header, at: 0)
        let offset = try ByteOrder.readUInt64LE(header, at: 8)

        let nameBytes = try await readRetryingTimeout(max: TinFoilProtocol.readBufferSize)
        let fileName = String(data: nameBytes, encoding: .utf8) ?? ""

        guard let source = files.first(where: { $0.name == fileName })?.source else {
            throw TinFoilError.unknownFile(fileName)
        }

        // Respond with: STANDARD_REPLY (12) | size (8, echoed) | 12 zero bytes.
        try await writeRetryingTimeout(TinFoilProtocol.standardReply)
        try await writeRetryingTimeout(sizeBytes)
        try await writeRetryingTimeout(TinFoilProtocol.twelveZeroBytes)

        try await sendFileRange(source: source, fileName: fileName, size: Int64(size), startOffset: Int64(offset))
    }

    private func sendFileRange(source: any NSPSource, fileName: String, size: Int64, startOffset: Int64) async throws {
        let chunkSize = Int64(TinFoilProtocol.fileChunkSize)
        var sent: Int64 = 0
        progress?(TransferProgress(fileName: fileName, totalBytes: size, completedBytes: 0))

        while sent < size {
            try Task.checkCancellation()
            let remaining = size - sent
            let take = min(chunkSize, remaining)
            let data: Data
            do {
                data = try source.read(offset: startOffset + sent, length: Int(take))
            } catch {
                throw TinFoilError.fileReadFailed("\(error)")
            }
            try await writeRetryingTimeout(data)
            sent += Int64(data.count)
            progress?(TransferProgress(fileName: fileName, totalBytes: size, completedBytes: sent))
        }
    }

    // MARK: - I/O helpers

    /// Mirrors upstream's `writeUsb`: on `USBError.transferTimeout`, retry
    /// indefinitely until cancellation. Any other USB error bubbles out.
    private func writeRetryingTimeout(_ data: Data) async throws {
        while true {
            try Task.checkCancellation()
            do {
                try await transport.write(data, timeout: TinFoilProtocol.writeTimeout)
                return
            } catch USBError.transferTimeout {
                continue
            }
        }
    }

    private func readRetryingTimeout(max: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            do {
                return try await transport.read(maxBytes: max, timeout: TinFoilProtocol.readTimeout)
            } catch USBError.transferTimeout {
                continue
            }
        }
    }
}
