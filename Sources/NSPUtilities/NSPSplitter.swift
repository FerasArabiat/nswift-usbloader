// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import Foundation

public struct NSPSplitter: Sendable {
    public init() {}

    /// Split `sourceFile` into FAT32-friendly chunks under `destinationDirectory`.
    ///
    /// Creates a directory `!_<sourceName>` (falling back to `!_<n>_<sourceName>`
    /// if the preferred name is taken) and writes chunks `00`, `01`, … inside it.
    /// Returns the URL of the created split directory.
    ///
    /// Progress events are yielded to `progress` if provided. Honors
    /// `Task.checkCancellation()` between chunk writes.
    public func split(
        sourceFile: URL,
        destinationDirectory: URL,
        progress: ((NSPProgress) -> Void)? = nil
    ) async throws -> URL {
        let fm = FileManager.default

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceFile.path, isDirectory: &isDir), !isDir.boolValue else {
            throw NSPUtilityError.sourceNotFound(sourceFile)
        }
        let totalBytes = try Int64(fileSize(of: sourceFile))
        let outputDir = try createUniqueOutputDirectory(for: sourceFile.lastPathComponent, in: destinationDirectory)

        do {
            try await writeChunks(from: sourceFile, into: outputDir, totalBytes: totalBytes, progress: progress)
            try validateChunks(in: outputDir, expectedTotal: totalBytes)
            return outputDir
        } catch {
            // Best-effort cleanup on failure / cancellation
            try? fm.removeItem(at: outputDir)
            throw error
        }
    }

    private func writeChunks(
        from source: URL,
        into outputDir: URL,
        totalBytes: Int64,
        progress: ((NSPProgress) -> Void)?
    ) async throws {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }

        var completed: Int64 = 0
        var chunkIndex = 0
        progress?(NSPProgress(totalBytes: totalBytes, completedBytes: 0))

        while completed < totalBytes {
            try Task.checkCancellation()

            let chunkURL = outputDir.appendingPathComponent(NSPFormat.chunkName(index: chunkIndex))
            guard FileManager.default.createFile(atPath: chunkURL.path, contents: nil) else {
                throw NSPUtilityError.destinationNotWritable(chunkURL)
            }
            let writer = try FileHandle(forWritingTo: chunkURL)
            defer { try? writer.close() }

            var chunkWritten: Int64 = 0
            while chunkWritten < NSPFormat.chunkSize {
                try Task.checkCancellation()

                let remainingInChunk = NSPFormat.chunkSize - chunkWritten
                let toRead = Int(min(Int64(NSPFormat.ioBufferSize), remainingInChunk))
                guard let data = try reader.read(upToCount: toRead), !data.isEmpty else {
                    // EOF — source fully consumed
                    try writer.close()
                    progress?(NSPProgress(totalBytes: totalBytes, completedBytes: completed))
                    return
                }
                try writer.write(contentsOf: data)
                chunkWritten += Int64(data.count)
                completed += Int64(data.count)
                progress?(NSPProgress(totalBytes: totalBytes, completedBytes: completed))
            }
            try writer.close()
            chunkIndex += 1
        }
    }

    private func createUniqueOutputDirectory(for sourceName: String, in parent: URL) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSPUtilityError.destinationNotWritable(parent)
        }

        let base = parent.appendingPathComponent("\(NSPFormat.resultPrefix)\(sourceName)")
        if !fm.fileExists(atPath: base.path) {
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            return base
        }
        for i in 0..<50 {
            let candidate = parent.appendingPathComponent("\(NSPFormat.resultPrefix)\(i)_\(sourceName)")
            if !fm.fileExists(atPath: candidate.path) {
                try fm.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            }
        }
        throw NSPUtilityError.cannotCreateUniqueOutput(base)
    }

    private func validateChunks(in dir: URL, expectedTotal: Int64) throws {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: dir.path).filter(NSPFormat.isChunkName).sorted()
        var total: Int64 = 0
        for name in names {
            total += try Int64(fileSize(of: dir.appendingPathComponent(name)))
        }
        if total != expectedTotal {
            throw NSPUtilityError.sizeMismatch(expected: expectedTotal, actual: total)
        }
    }
}

func fileSize(of url: URL) throws -> UInt64 {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attrs[.size] as? NSNumber)?.uint64Value ?? 0
}
