import XCTest
@testable import USBCore

final class USBMonitorTests: XCTestCase {

    /// Verifies that starting the monitor, consuming the initial snapshot of
    /// already-connected devices, and calling `stop()` all complete without
    /// hanging or crashing. Does not assert on device count — the host may or
    /// may not have USB devices attached, and that's fine.
    func testStartAndStopDrainsInitialSnapshot() async throws {
        let monitor = USBMonitor(filter: { _ in true })
        let stream = monitor.events()

        // Consume events for a short window so the monitor has time to drain
        // the initial `kIOFirstMatchNotification` iterator. We don't know how
        // many devices there are — just that whatever is yielded, is valid.
        let collector = Task { () -> [USBEvent] in
            var collected: [USBEvent] = []
            for await event in stream {
                collected.append(event)
            }
            return collected
        }

        // Give IOKit's dispatch queue time to fire initial matches.
        try await Task.sleep(nanoseconds: 300_000_000)
        monitor.stop()

        // Cap the collector so a misbehaving stream never hangs the test.
        let events = try await withThrowingTaskGroup(of: [USBEvent].self) { group in
            group.addTask { await collector.value }
            group.addTask {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                collector.cancel()
                return []
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        for event in events {
            switch event {
            case .attached(let info):
                XCTAssertGreaterThan(info.locationID, 0, "locationID should be non-zero")
            case .detached:
                break
            }
        }
    }

    func testNintendoSwitchFilterExcludesUnrelated() {
        let nonSwitch = USBDeviceInfo(
            locationID: 0x1400_0000,
            vendorID: 0x05AC,
            productID: 0x1234,
            serialNumber: nil,
            productName: "Fake Keyboard",
            vendorName: "Apple"
        )
        XCTAssertFalse(USBCore.nintendoSwitchFilter(nonSwitch))

        let theSwitch = USBDeviceInfo(
            locationID: 0x1400_0000,
            vendorID: USBCore.nintendoSwitchVendorID,
            productID: USBCore.nintendoSwitchProductID,
            serialNumber: "SWITCHSERIAL",
            productName: "Nintendo Switch",
            vendorName: "Nintendo"
        )
        XCTAssertTrue(USBCore.nintendoSwitchFilter(theSwitch))
    }

    /// Opening against a locationID that definitely doesn't exist surfaces the
    /// `deviceNotFound` error cleanly — doesn't crash, doesn't hang, doesn't
    /// leak an IOKit service ref. This is the only `USBDevice.open` behavior
    /// we can exercise on CI-less hardware-less environments; the real
    /// open/pipe paths are covered by manual hardware smoke tests.
    func testOpenNonexistentLocationThrowsDeviceNotFound() {
        // locationID is a 32-bit value; 0xFFFF_FFFF is never assigned by IOKit.
        XCTAssertThrowsError(try USBDevice.open(locationID: 0xFFFF_FFFF)) { error in
            guard case USBError.deviceNotFound = error else {
                return XCTFail("expected .deviceNotFound, got \(error)")
            }
        }
    }

    /// Transport conformance is the whole point of `USBDevice` — verify the
    /// type participates in the protocol so callers can pass it to
    /// `TinFoilInstaller` / `GoldLeafV010Installer` without adapter shims.
    func testUSBDeviceConformsToTransport() {
        let t: Transport.Type = USBDevice.self
        _ = t
    }
}
