import XCTest
@testable import SwitchProtocols

/// Byte-exact verification of the TinFoil/Awoo protocol port against the
/// upstream Java implementation. The script was constructed by reading
/// `com/usb/TinFoil.java` and mirroring the wire format it emits. If a
/// future upstream change breaks these assertions, re-derive the script
/// from the updated Java source before "fixing" the Swift side.
final class TinFoilInstallerTests: XCTestCase {

    func testFullInstallOfSingleFile() async throws {
        // Fixture payload: 100 distinct bytes (0x00, 0x01, …, 0x63)
        let payload = Data((0..<100).map { UInt8($0) })
        let source = InMemoryNSPSource(data: payload)

        let fileName = "test.nsp"
        let fileList = Data("\(fileName)\n".utf8)

        // Expected wire exchange ----------------------------------------------
        //
        // [PC→NS] handshake/file-list
        //   TUL0
        //   fileList.count as LE i32 (4 bytes)
        //   8 zero bytes
        //   fileList
        //
        // [NS→PC] TUC0 | cmd_type(4) | cmd=FILE_RANGE_DEFAULT (at byte 8) | pad to >=12
        // [NS→PC] size(LE u64) | offset(LE u64)   = 16 bytes
        // [NS→PC] fileName bytes (UTF-8)
        //
        // [PC→NS] STANDARD_REPLY (12)
        // [PC→NS] size bytes (8) — echoed from request
        // [PC→NS] 12 zero bytes
        // [PC→NS] file payload (single 100-byte chunk, < 8 MiB)
        //
        // [NS→PC] TUC0 | cmd=EXIT (byte 8 = 0x00)

        let fileRangeCommand = Data(
            [0x54, 0x55, 0x43, 0x30,    // 'TUC0'
             0x00, 0x00, 0x00, 0x00,    // cmd type
             0x01,                       // CMD_FILE_RANGE_DEFAULT at byte 8
             0x00, 0x00, 0x00]           // padding to 12 bytes
        )
        let fileRangeHeader =
            le64(UInt64(payload.count))      // size
            + le64(0)                         // offset
        let exitCommand = Data(
            [0x54, 0x55, 0x43, 0x30,
             0x00, 0x00, 0x00, 0x00,
             0x00,                       // CMD_EXIT
             0x00, 0x00, 0x00]
        )

        let script: [ScriptedTransport.Step] = [
            .expectWrite(Data("TUL0".utf8), note: "handshake"),
            .expectWrite(le32(Int32(fileList.count)), note: "file list size"),
            .expectWrite(Data(count: 8), note: "padding"),
            .expectWrite(fileList, note: "file list"),

            .reply(fileRangeCommand, note: "NS: file range request"),
            .reply(fileRangeHeader, note: "NS: size + offset"),
            .reply(Data(fileName.utf8), note: "NS: file name"),

            .expectWrite(TinFoilProtocol.standardReply, note: "PC: standard reply"),
            .expectWrite(le64(UInt64(payload.count)), note: "PC: echoed size"),
            .expectWrite(Data(count: 12), note: "PC: trailing zeros"),
            .expectWrite(payload, note: "PC: file payload"),

            .reply(exitCommand, note: "NS: exit"),
        ]

        let transport = ScriptedTransport(script)
        let installer = TinFoilInstaller(
            transport: transport,
            files: [(fileName, source)]
        )
        let result = try await installer.run()
        XCTAssertEqual(result, .uploaded)
        try await transport.assertDone()
    }

    func testReplyWithoutTUC0MagicIsIgnored() async throws {
        // Garbage from the device (no TUC0 magic) should be dropped; once a
        // valid EXIT arrives, the installer returns cleanly with no files.
        let script: [ScriptedTransport.Step] = [
            .expectWrite(Data("TUL0".utf8)),
            .expectWrite(le32(0)),
            .expectWrite(Data(count: 8)),
            .expectWrite(Data()),                 // empty file list
            .reply(Data(repeating: 0xFF, count: 16), note: "noise"),
            .reply(Data("XXXX".utf8) + Data(count: 12), note: "wrong magic"),
            .reply(Data("TUC0".utf8) + Data(count: 8), note: "TUC0 + EXIT"),
        ]
        let transport = ScriptedTransport(script)
        let installer = TinFoilInstaller(transport: transport, files: [])
        let result = try await installer.run()
        XCTAssertEqual(result, .uploaded)
        try await transport.assertDone()
    }

    // MARK: - Helpers

    private func le32(_ v: Int32) -> Data {
        var value = v.littleEndian
        return Data(bytes: &value, count: 4)
    }

    private func le64(_ v: UInt64) -> Data {
        var value = v.littleEndian
        return Data(bytes: &value, count: 8)
    }
}

// MARK: - Test-only NSPSource backed by in-memory Data

final class InMemoryNSPSource: NSPSource, @unchecked Sendable {
    let data: Data
    var totalSize: Int64 { Int64(data.count) }
    init(data: Data) { self.data = data }
    func read(offset: Int64, length: Int) throws -> Data {
        let start = Int(offset)
        let end = start + length
        guard start >= 0, end <= data.count else {
            throw NSPSourceError.outOfRange(offset: offset, length: length, size: totalSize)
        }
        return data.subdata(in: start..<end)
    }
}
