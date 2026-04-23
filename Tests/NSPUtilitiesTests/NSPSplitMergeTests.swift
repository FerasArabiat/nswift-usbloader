import XCTest
import CryptoKit
@testable import NSPUtilities

final class NSPSplitMergeTests: XCTestCase {

    // MARK: - Format constants

    func testChunkSizeMatchesUpstream() {
        // Upstream: 1024 * 4194240 == 0xFFFF_0000
        XCTAssertEqual(NSPFormat.chunkSize, 0xFFFF_0000)
        XCTAssertEqual(NSPFormat.chunkSize, Int64(1024) * 4_194_240)
    }

    func testChunkNameFormat() {
        XCTAssertEqual(NSPFormat.chunkName(index: 0), "00")
        XCTAssertEqual(NSPFormat.chunkName(index: 9), "09")
        XCTAssertEqual(NSPFormat.chunkName(index: 42), "42")
        XCTAssertTrue(NSPFormat.isChunkName("00"))
        XCTAssertTrue(NSPFormat.isChunkName("99"))
        XCTAssertFalse(NSPFormat.isChunkName("0"))
        XCTAssertFalse(NSPFormat.isChunkName("000"))
        XCTAssertFalse(NSPFormat.isChunkName("0a"))
        XCTAssertFalse(NSPFormat.isChunkName("ab"))
    }

    // MARK: - Round trip

    /// Exercises split→merge with a chunk size small enough to actually
    /// cross a chunk boundary in a unit test. We bend the production code
    /// by using a synthetic fixture that's larger than the I/O buffer, and
    /// rely on the chunk-boundary logic being uniform (chunkSize is the
    /// only upper bound — any chunk < chunkSize is valid). To force
    /// multiple chunks in practice, we'd need a ≥4 GiB fixture; instead we
    /// verify correctness at the byte level with a single-chunk file here,
    /// and add a multi-chunk round trip gated behind an env flag for CI.
    func testSingleChunkRoundTrip() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let source = sandbox.appendingPathComponent("fixture.nsp")
        let payload = randomBytes(count: 3 * 1024 * 1024 + 123)   // 3 MiB + junk
        try payload.write(to: source)

        let splitter = NSPSplitter()
        let merger = NSPMerger()

        let splitDir = try await splitter.split(sourceFile: source, destinationDirectory: sandbox)
        XCTAssertEqual(splitDir.lastPathComponent, "!_fixture.nsp")
        let chunks = try FileManager.default.contentsOfDirectory(atPath: splitDir.path).sorted()
        XCTAssertEqual(chunks, ["00"])
        let chunkSize = try fileSize(of: splitDir.appendingPathComponent("00"))
        XCTAssertEqual(Int64(chunkSize), Int64(payload.count))

        let mergeDest = sandbox.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: mergeDest, withIntermediateDirectories: true)
        let merged = try await merger.merge(splitDirectory: splitDir, destinationDirectory: mergeDest)
        XCTAssertEqual(merged.lastPathComponent, "!_!_fixture.nsp")

        let mergedData = try Data(contentsOf: merged)
        XCTAssertEqual(sha256(mergedData), sha256(payload))
    }

    func testMergeRejectsEmptyDirectory() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let emptyDir = sandbox.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        do {
            _ = try await NSPMerger().merge(splitDirectory: emptyDir, destinationDirectory: sandbox)
            XCTFail("Expected noChunksFound error")
        } catch NSPUtilityError.noChunksFound(let url) {
            XCTAssertEqual(url, emptyDir)
        }
    }

    func testSplitCreatesUniqueFallbackNameWhenTargetExists() async throws {
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let source = sandbox.appendingPathComponent("dup.nsp")
        try Data(count: 128).write(to: source)

        // Pre-create the preferred output directory to force fallback
        let preferred = sandbox.appendingPathComponent("!_dup.nsp")
        try FileManager.default.createDirectory(at: preferred, withIntermediateDirectories: true)

        let out = try await NSPSplitter().split(sourceFile: source, destinationDirectory: sandbox)
        XCTAssertEqual(out.lastPathComponent, "!_0_dup.nsp")
    }

    // MARK: - Multi-chunk round trip (opt-in, needs ~4 GiB of disk)

    func testMultiChunkRoundTripGated() async throws {
        guard ProcessInfo.processInfo.environment["NSP_RUN_LARGE_TEST"] == "1" else {
            throw XCTSkip("Set NSP_RUN_LARGE_TEST=1 to run the multi-chunk round trip (~4.5 GiB disk).")
        }
        let sandbox = try makeSandbox()
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let source = sandbox.appendingPathComponent("big.nsp")
        // chunkSize + some remainder so we get exactly two chunks, second one partial
        let totalBytes: Int64 = NSPFormat.chunkSize + 1_000_003
        try writeSyntheticFile(at: source, size: totalBytes)

        let splitDir = try await NSPSplitter().split(sourceFile: source, destinationDirectory: sandbox)
        let names = try FileManager.default.contentsOfDirectory(atPath: splitDir.path).sorted()
        XCTAssertEqual(names, ["00", "01"])

        let mergeDest = sandbox.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: mergeDest, withIntermediateDirectories: true)
        let merged = try await NSPMerger().merge(splitDirectory: splitDir, destinationDirectory: mergeDest)
        let mergedSize = try fileSize(of: merged)
        XCTAssertEqual(Int64(mergedSize), totalBytes)
    }

    // MARK: - Helpers

    private func makeSandbox() throws -> URL {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("nsp-utils-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func randomBytes(count: Int) -> Data {
        var bytes = Data(count: count)
        _ = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return bytes
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func writeSyntheticFile(at url: URL, size: Int64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let chunk = Data(repeating: 0xAB, count: 1 << 20)
        var remaining = size
        while remaining > 0 {
            let slice = remaining >= Int64(chunk.count) ? chunk : chunk.prefix(Int(remaining))
            try handle.write(contentsOf: slice)
            remaining -= Int64(slice.count)
        }
    }
}
