import XCTest
@testable import SwitchProtocols

/// Byte-exact verification of GoldLeaf 0.10+ protocol against the upstream
/// Java implementation. Hand-derived by reading `GoldLeaf_010.java`; each
/// expected packet reflects the same framing (PACKET_SIZE=4096, "GLCO" +
/// success flag + payload, zero-padded). If upstream changes the wire
/// format, re-derive before changing Swift assertions.
final class GoldLeafV010InstallerTests: XCTestCase {

    // MARK: - Individual commands

    func testGetDriveCount() async throws {
        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 1), note: "NS: GetDriveCount"),
            .expectWrite(passPacket(appending: le32(1)), note: "PC: 1 drive"),
            .reply(glci(cmd: 0xFF), note: "NS: unknown → drives exhausted"),
            .expectWrite(GoldLeafProtocol.exceptionCaught, note: "PC: exception caught"),
        ]
        try await runUntilCancelled(script: script, files: [])
    }

    func testGetDriveInfo_VIRT_ReportsVirtualDrive() async throws {
        let files = [("game.nsp", InMemoryNSPSource(data: Data(count: 2048)))]
        var info = Data()
        info.append(le32(7)); info.append(Data("Virtual".utf8))
        info.append(le32(4)); info.append(Data("VIRT".utf8))
        info.append(Data(count: 4))                   // free space = 0
        info.append(le64(UInt64(2048)).prefix(4))     // total size low 4 bytes

        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 2, body: le32(0))),
            .expectWrite(passPacket(appending: info)),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    func testGetDriveInfo_InvalidIndexReturnsError() async throws {
        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 2, body: le32(1))),
            .expectWrite(GoldLeafProtocol.invalidIndex),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: [])
    }

    func testGetFileCount_VIRTReturnsFileCount() async throws {
        let files = [
            ("a.nsp", InMemoryNSPSource(data: Data())),
            ("b.nsp", InMemoryNSPSource(data: Data())),
            ("c.nsp", InMemoryNSPSource(data: Data())),
        ]
        let virtPath = glciStringBody("VIRT:/")
        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 4, body: virtPath)),
            .expectWrite(passPacket(appending: le32(3))),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    func testGetFile_VIRTReturnsFileNameByIndex() async throws {
        let files = [
            ("alpha.nsp", InMemoryNSPSource(data: Data())),
            ("beta.nsp",  InMemoryNSPSource(data: Data())),
        ]
        // Request body: GlString("VIRT:/") + int32 index
        var body = glciStringBody("VIRT:/")
        body.append(le32(1))
        var expected = Data()
        let nameBytes = Data("beta.nsp".utf8)
        expected.append(le32(Int32(nameBytes.count)))
        expected.append(nameBytes)

        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 5, body: body)),
            .expectWrite(passPacket(appending: expected)),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    func testStatPath_ReportsSizeForKnownFile() async throws {
        let payload = Data(count: 123456)
        let files = [("the.nsp", InMemoryNSPSource(data: payload))]
        let path = glciStringBody("VIRT:/the.nsp")

        var expected = Data()
        expected.append(GoldLeafProtocol.objectTypeFile)
        expected.append(le64(UInt64(payload.count)))

        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 3, body: path)),
            .expectWrite(passPacket(appending: expected)),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    func testReadFile_StreamsExactBytes() async throws {
        // 64-byte fixture with recognizable pattern
        let payload = Data((0..<64).map { UInt8($0) })
        let files = [("pkg.nsp", InMemoryNSPSource(data: payload))]

        // Request body layout (matches upstream ReadFile at offset 8):
        //   GlString("VIRT:/pkg.nsp") | offset(LE u64) | size(LE u64)
        var body = glciStringBody("VIRT:/pkg.nsp")
        body.append(le64(16))  // offset
        body.append(le64(32))  // size

        let expectedChunk = payload.subdata(in: 16..<48)

        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 9, body: body)),
            .expectWrite(passPacket(appending: le64(32)), note: "echo size"),
            .expectWrite(expectedChunk, note: "raw chunk"),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    func testStartEndFile_BothReturnSuccess() async throws {
        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 8)),                         // StartFile
            .expectWrite(GoldLeafProtocol.successPacket),
            .reply(glci(cmd: 11)),                        // EndFile
            .expectWrite(GoldLeafProtocol.successPacket),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: [])
    }

    func testUnsupportedCommands_ReturnFailure() async throws {
        // SelectFile → selectionCancelled
        // Create/Delete/Rename/WriteFile → exceptionCaught
        // GetDirectory / GetSpecialPath → invalidIndex
        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 17)),
            .expectWrite(GoldLeafProtocol.selectionCancelled),
            .reply(glci(cmd: 12, body: glciStringBody("HOME:/x"))),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
            .reply(glci(cmd: 7, body: glciStringBody("HOME:/y") + le32(0))),
            .expectWrite(GoldLeafProtocol.invalidIndex),
            .reply(glci(cmd: 16, body: le32(0))),
            .expectWrite(GoldLeafProtocol.invalidIndex),
            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: [])
    }

    // MARK: - End-to-end install sequence

    func testFullInstallHandshake() async throws {
        let payload = Data((0..<128).map { UInt8($0 & 0xFF) })
        let files = [("install.nsp", InMemoryNSPSource(data: payload))]

        var driveInfo = Data()
        driveInfo.append(le32(7)); driveInfo.append(Data("Virtual".utf8))
        driveInfo.append(le32(4)); driveInfo.append(Data("VIRT".utf8))
        driveInfo.append(Data(count: 4))
        driveInfo.append(le64(UInt64(payload.count)).prefix(4))

        var getFileBody = glciStringBody("VIRT:/")
        getFileBody.append(le32(0))
        var nameReply = Data()
        nameReply.append(le32(Int32("install.nsp".utf8.count)))
        nameReply.append(Data("install.nsp".utf8))

        var statReply = Data()
        statReply.append(GoldLeafProtocol.objectTypeFile)
        statReply.append(le64(UInt64(payload.count)))

        var readBody = glciStringBody("VIRT:/install.nsp")
        readBody.append(le64(0))
        readBody.append(le64(UInt64(payload.count)))

        let script: [ScriptedTransport.Step] = [
            .reply(glci(cmd: 1)),
            .expectWrite(passPacket(appending: le32(1))),

            .reply(glci(cmd: 2, body: le32(0))),
            .expectWrite(passPacket(appending: driveInfo)),

            .reply(glci(cmd: 15)),
            .expectWrite(passPacket(appending: le32(0))),

            .reply(glci(cmd: 4, body: glciStringBody("VIRT:/"))),
            .expectWrite(passPacket(appending: le32(1))),

            .reply(glci(cmd: 5, body: getFileBody)),
            .expectWrite(passPacket(appending: nameReply)),

            .reply(glci(cmd: 3, body: glciStringBody("VIRT:/install.nsp"))),
            .expectWrite(passPacket(appending: statReply)),

            .reply(glci(cmd: 8)),
            .expectWrite(GoldLeafProtocol.successPacket),

            .reply(glci(cmd: 9, body: readBody)),
            .expectWrite(passPacket(appending: le64(UInt64(payload.count)))),
            .expectWrite(payload),

            .reply(glci(cmd: 11)),
            .expectWrite(GoldLeafProtocol.successPacket),

            .reply(glci(cmd: 0xFF)),
            .expectWrite(GoldLeafProtocol.exceptionCaught),
        ]
        try await runUntilCancelled(script: script, files: files)
    }

    // MARK: - Helpers

    /// Drive the installer against `script` until it naturally drains; since
    /// the V010 protocol has no explicit "exit" from the PC's side, we append
    /// an unknown-command sentinel and cancel once the script is consumed.
    private func runUntilCancelled(
        script: [ScriptedTransport.Step],
        files: [(name: String, source: any NSPSource)]
    ) async throws {
        let transport = ScriptedTransport(script)
        let installer = GoldLeafV010Installer(transport: transport, files: files)
        let task = Task { try await installer.run() }

        // The script ends with an unknown command + exception reply; after
        // the installer writes the exception, the next read hits an empty
        // script which throws, causing the installer to propagate the error.
        // We catch it and then verify consumption.
        do {
            _ = try await task.value
        } catch {
            // Expected — script exhaustion surfaces as MismatchError.
        }
        try await transport.assertDone()
    }

    // MARK: Packet builders

    private func glci(cmd: UInt8, body: Data = Data()) -> Data {
        var p = Data(count: GoldLeafProtocol.packetSize)
        p[0] = 0x47; p[1] = 0x4C; p[2] = 0x43; p[3] = 0x49  // "GLCI"
        p[4] = cmd
        let start = 8
        let end = min(start + body.count, GoldLeafProtocol.packetSize)
        if end > start {
            p.replaceSubrange(start..<end, with: body.prefix(end - start))
        }
        return p
    }

    /// Build a GlString010 body fragment: LE u32 length + UTF-8 bytes.
    private func glciStringBody(_ s: String) -> Data {
        let bytes = Data(s.utf8)
        var out = Data()
        out.append(le32(Int32(bytes.count)))
        out.append(bytes)
        return out
    }

    private func passPacket(appending payload: Data) -> Data {
        var packet = Data(count: GoldLeafProtocol.packetSize)
        packet.replaceSubrange(0..<GoldLeafProtocol.successFlag.count, with: GoldLeafProtocol.successFlag)
        let insertStart = GoldLeafProtocol.successFlag.count
        let insertEnd = min(insertStart + payload.count, GoldLeafProtocol.packetSize)
        packet.replaceSubrange(insertStart..<insertEnd, with: payload.prefix(insertEnd - insertStart))
        return packet
    }

    private func le32(_ v: Int32) -> Data {
        var value = v.littleEndian
        return Data(bytes: &value, count: 4)
    }

    private func le64(_ v: UInt64) -> Data {
        var value = v.littleEndian
        return Data(bytes: &value, count: 8)
    }
}
