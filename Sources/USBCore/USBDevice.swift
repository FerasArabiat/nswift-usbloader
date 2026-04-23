// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Real-hardware `Transport` implementation on top of the legacy IOKit USB
// plugin interface (IOUSBLib). IOUSBHost (the modern Objective-C wrapper)
// would be cleaner but bridges to Swift poorly, and IOUSBLib is what libusb
// itself uses on macOS — stable, well documented, and its `ReadPipeTO` /
// `WritePipeTO` entry points map 1:1 onto the `Transport.read`/`write`
// semantics (single bulk transfer, per-call timeout).
//
// Shape:
//   • `open(locationID:)` looks up the device by IOKit locationID, claims the
//     first interface (the Switch exposes a single vendor-specific interface
//     with one bulk IN and one bulk OUT endpoint), and latches the two pipe
//     references.
//   • `read` / `write` block on a dedicated serial queue — IOUSBLib's TO
//     methods are synchronous, and we do not want to stall a cooperative
//     task executor or the protocol actor. Continuations bridge back to
//     async/await.
//   • `close()` is idempotent; no `deinit` because dispatching onto a queue
//     during teardown captures self and Swift 6 forbids that.

import Foundation
import IOKit
import IOKit.usb
import IOKit.usb.IOUSBLib

// `void *self` gets imported as `UnsafeMutableRawPointer?`; the USB pipe
// function pointers take the interface double-pointer here.

/// IOKit's plugin/interface UUIDs are defined as `CFUUIDGetConstantUUIDWithBytes`
/// macros which Swift can't see. Reconstruct them at runtime from the same
/// byte sequences the headers use. Computed (not stored) because `CFUUID`
/// isn't `Sendable`, but CFUUID allocation is cheap and only happens during
/// open/close.
private enum USBUUID {
    static var cfPlugIn: CFUUID { make(0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                       0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F) }
    static var deviceUserClient: CFUUID { make(0x9D, 0xC7, 0xB7, 0x80, 0x9E, 0xC0, 0x11, 0xD4,
                                               0xA5, 0x4F, 0x00, 0x0A, 0x27, 0x05, 0x28, 0x61) }
    static var interfaceUserClient: CFUUID { make(0x2D, 0x97, 0x86, 0xC6, 0x9E, 0xF3, 0x11, 0xD4,
                                                  0xAD, 0x51, 0x00, 0x0A, 0x27, 0x05, 0x28, 0x61) }
    static var deviceInterface500: CFUUID { make(0xA3, 0x3C, 0xF0, 0x47, 0x4B, 0x5B, 0x48, 0xE2,
                                                 0xB5, 0x7D, 0x02, 0x07, 0xFC, 0xEA, 0xE1, 0x3B) }
    static var interfaceInterface500: CFUUID { make(0x6C, 0x0D, 0x38, 0xC3, 0xB0, 0x93, 0x4E, 0xA7,
                                                    0x80, 0x9B, 0x09, 0xFB, 0x5D, 0xDD, 0xAC, 0x16) }

    private static func make(_ b: UInt8...) -> CFUUID {
        CFUUIDCreateWithBytes(kCFAllocatorDefault,
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])
    }
}

/// `kIOUSBTransactionTimeout` is defined as a macro that Swift can't import.
/// The value is `iokit_usb_err(0x51)` = `sys_iokit | sub_iokit_usb | 0x51`.
/// See IOReturn.h and USB.h; this constant is stable and documented.
private let kUSBTransactionTimeoutValue: IOReturn = IOReturn(bitPattern: 0xE0004051)

public final class USBDevice: Transport, @unchecked Sendable {

    // Function-pointer tables (double-pointers). All state here is only
    // touched on `ioQueue`; the class is `@unchecked Sendable` to opt out of
    // automatic Sendable checking on these non-Sendable pointer fields.
    private typealias DeviceRef =
        UnsafeMutablePointer<UnsafeMutablePointer<IOUSBDeviceInterface500>?>
    private typealias InterfaceRef =
        UnsafeMutablePointer<UnsafeMutablePointer<IOUSBInterfaceInterface500>?>
    private typealias PluginRef =
        UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>

    private let ioQueue: DispatchQueue
    private var device: DeviceRef?
    private var iface: InterfaceRef?
    private var inPipeRef: UInt8 = 0
    private var outPipeRef: UInt8 = 0
    private var isOpen = false

    public let info: USBDeviceInfo

    private init(info: USBDeviceInfo, device: DeviceRef, iface: InterfaceRef,
                 inPipeRef: UInt8, outPipeRef: UInt8) {
        self.info = info
        self.device = device
        self.iface = iface
        self.inPipeRef = inPipeRef
        self.outPipeRef = outPipeRef
        self.isOpen = true
        self.ioQueue = DispatchQueue(label: "com.nswiftusbloader.usbdevice.\(info.locationID)",
                                     qos: .utility)
    }

    /// Convenience for the `USBMonitor` → open pipeline: given an info record
    /// just observed from the monitor's event stream, look the device back up
    /// by its locationID and claim it.
    public static func open(info: USBDeviceInfo) throws -> USBDevice {
        try open(locationID: info.locationID)
    }

    /// Find + claim the USB device with the given IOKit locationID and return
    /// a ready-to-use Transport.
    ///
    /// We enumerate every `IOUSBDevice` match and pick the one with the
    /// matching `locationID` rather than embedding the locationID in the
    /// matching dictionary: on modern macOS the Switch registers as
    /// `IOUSBHostDevice` (visible via class aliasing to
    /// `IOServiceAddMatchingNotification`, which is how `USBMonitor` finds it),
    /// but a `locationID`-filtered `IOServiceGetMatchingService` on the legacy
    /// class name returns zero services. Enumerating + filtering in Swift
    /// mirrors the monitor's discovery path exactly and sidesteps that quirk.
    public static func open(locationID: UInt32) throws -> USBDevice {
        guard let matching = IOServiceMatching(kIOUSBDeviceClassName) else {
            throw USBError.ioKitFailure(KERN_FAILURE, "IOServiceMatching returned nil")
        }

        var iter: io_iterator_t = 0
        let mrc = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter)
        guard mrc == KERN_SUCCESS else {
            throw USBError.ioKitFailure(mrc, "IOServiceGetMatchingServices")
        }
        defer { IOObjectRelease(iter) }

        var matched: io_service_t = 0
        var matchedInfo: USBDeviceInfo?
        while case let candidate = IOIteratorNext(iter), candidate != 0 {
            if matched != 0 {
                IOObjectRelease(candidate)
                continue
            }
            if let info = USBMonitor.readDeviceInfo(service: candidate),
               info.locationID == locationID {
                matched = candidate
                matchedInfo = info
            } else {
                IOObjectRelease(candidate)
            }
        }
        guard matched != 0, let info = matchedInfo else {
            throw USBError.deviceNotFound
        }
        let service = matched
        defer { IOObjectRelease(service) }

        let device = try queryDeviceInterface(for: service)
        var claimed = false
        defer {
            if !claimed {
                _ = device.pointee?.pointee.Release(UnsafeMutableRawPointer(device))
            }
        }

        var rc = device.pointee!.pointee.USBDeviceOpen(UnsafeMutableRawPointer(device))
        if rc == kIOReturnExclusiveAccess {
            throw USBError.ioKitFailure(rc, "USBDeviceOpen (exclusive access held by another process)")
        }
        if rc != kIOReturnSuccess {
            throw USBError.ioKitFailure(rc, "USBDeviceOpen")
        }
        // `defer`-style cleanup if subsequent steps fail.
        var closedDevice = false
        defer {
            if !closedDevice && !claimed {
                _ = device.pointee?.pointee.USBDeviceClose(UnsafeMutableRawPointer(device))
            }
        }

        // Switch uses configuration value 1 (only one configuration). Setting
        // it again is harmless and mirrors what upstream's UsbConnect does.
        rc = device.pointee!.pointee.SetConfiguration(UnsafeMutableRawPointer(device), 1)
        if rc != kIOReturnSuccess && rc != kIOReturnNotResponding {
            throw USBError.ioKitFailure(rc, "SetConfiguration")
        }

        let (iface, inPipe, outPipe) = try openFirstBulkInterface(device: device)

        let handle = USBDevice(info: info, device: device, iface: iface,
                               inPipeRef: inPipe, outPipeRef: outPipe)
        claimed = true
        closedDevice = true
        return handle
    }

    /// Idempotent. Releases the pipe, closes the interface + device, and
    /// drops the plugin refcounts. Safe to call from any thread.
    public func close() {
        ioQueue.sync { self.closeOnQueue() }
    }

    /// Abort any in-flight bulk transfers so a blocked `read` or `write`
    /// returns with `USBError.transferCancelled` immediately. Intended to be
    /// called from a task cancellation handler on a thread other than the
    /// one running I/O — if we dispatched onto `ioQueue` we would deadlock
    /// against the blocking pipe call we are trying to abort.
    ///
    /// Invariant: `iface` is set once in init and cleared only by `close()`
    /// via `ioQueue.sync`, so it is still valid while a pipe is blocked.
    public func abortPipes() {
        guard let iface = iface else { return }
        _ = iface.pointee?.pointee.AbortPipe(UnsafeMutableRawPointer(iface), inPipeRef)
        _ = iface.pointee?.pointee.AbortPipe(UnsafeMutableRawPointer(iface), outPipeRef)
    }

    private func closeOnQueue() {
        guard isOpen else { return }
        isOpen = false
        if let iface = iface {
            _ = iface.pointee?.pointee.USBInterfaceClose(UnsafeMutableRawPointer(iface))
            _ = iface.pointee?.pointee.Release(UnsafeMutableRawPointer(iface))
            self.iface = nil
        }
        if let device = device {
            _ = device.pointee?.pointee.USBDeviceClose(UnsafeMutableRawPointer(device))
            _ = device.pointee?.pointee.Release(UnsafeMutableRawPointer(device))
            self.device = nil
        }
    }

    // MARK: - Transport

    public func write(_ data: Data, timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            ioQueue.async { [self] in
                do {
                    try self.writeSync(data: data, timeout: timeout)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func read(maxBytes: Int, timeout: TimeInterval) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            ioQueue.async { [self] in
                do {
                    let data = try self.readSync(maxBytes: maxBytes, timeout: timeout)
                    cont.resume(returning: data)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Synchronous pipe I/O (on ioQueue)

    /// Runs on `ioQueue`. `timeout` seconds maps to milliseconds for both the
    /// no-data and completion timeouts; upstream passes a single timeout to
    /// libusb's `bulk_transfer`, so using the same value for both matches.
    private func writeSync(data: Data, timeout: TimeInterval) throws {
        guard isOpen, let iface = iface else { throw USBError.notOpen }
        let millis = timeoutMillis(timeout)
        let rc: IOReturn = data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnSuccess }
            return iface.pointee!.pointee.WritePipeTO(
                UnsafeMutableRawPointer(iface),
                outPipeRef,
                UnsafeMutableRawPointer(mutating: base),
                UInt32(buf.count),
                millis, millis
            )
        }
        try Self.mapPipeResult(rc, op: "WritePipeTO")
    }

    private func readSync(maxBytes: Int, timeout: TimeInterval) throws -> Data {
        guard isOpen, let iface = iface else { throw USBError.notOpen }
        let millis = timeoutMillis(timeout)
        var buffer = Data(count: maxBytes)
        var sizeInOut = UInt32(maxBytes)
        let rc: IOReturn = buffer.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) -> IOReturn in
            guard let base = buf.baseAddress else { return kIOReturnSuccess }
            return iface.pointee!.pointee.ReadPipeTO(
                UnsafeMutableRawPointer(iface),
                inPipeRef,
                base,
                &sizeInOut,
                millis, millis
            )
        }
        try Self.mapPipeResult(rc, op: "ReadPipeTO")
        return buffer.prefix(Int(sizeInOut))
    }

    private func timeoutMillis(_ seconds: TimeInterval) -> UInt32 {
        let clamped = max(0, min(seconds, Double(UInt32.max) / 1000.0))
        return UInt32(clamped * 1000.0)
    }

    private static func mapPipeResult(_ rc: IOReturn, op: String) throws {
        switch rc {
        case kIOReturnSuccess:
            return
        case kIOReturnTimeout, kUSBTransactionTimeoutValue:
            throw USBError.transferTimeout
        case kIOReturnAborted:
            throw USBError.transferCancelled
        case kIOReturnNotOpen, kIOReturnNoDevice, kIOReturnNotAttached:
            throw USBError.deviceUnavailable
        default:
            throw USBError.transferFailed(rc)
        }
    }

    // MARK: - IOKit plumbing (static helpers)

    /// Obtains `IOUSBDeviceInterface500` from an `io_service_t` by going
    /// through the CFPlugin machinery. The caller owns the returned
    /// double-pointer and MUST `Release` it (plus close the device first).
    private static func queryDeviceInterface(for service: io_service_t) throws -> DeviceRef {
        var plugin: PluginRef?
        var score: Int32 = 0
        let rc = IOCreatePlugInInterfaceForService(
            service,
            USBUUID.deviceUserClient,
            USBUUID.cfPlugIn,
            &plugin,
            &score
        )
        guard rc == KERN_SUCCESS, let plug = plugin else {
            throw USBError.ioKitFailure(rc, "IOCreatePlugInInterfaceForService(device)")
        }
        defer { _ = plug.pointee?.pointee.Release(UnsafeMutableRawPointer(plug)) }

        var raw: LPVOID?
        let qrc = plug.pointee!.pointee.QueryInterface(
            UnsafeMutableRawPointer(plug),
            CFUUIDGetUUIDBytes(USBUUID.deviceInterface500),
            &raw
        )
        guard qrc == S_OK, let raw = raw else {
            throw USBError.ioKitFailure(Int32(qrc), "QueryInterface(kIOUSBDeviceInterfaceID500)")
        }
        return raw.assumingMemoryBound(to: Optional<UnsafeMutablePointer<IOUSBDeviceInterface500>>.self)
    }

    /// Enumerates interfaces, opens the first one, and locates a bulk IN and
    /// bulk OUT pipe. The Switch exposes exactly one interface with one pair,
    /// so we don't bother searching past the first candidate.
    private static func openFirstBulkInterface(device: DeviceRef)
        throws -> (iface: InterfaceRef, inPipe: UInt8, outPipe: UInt8)
    {
        var req = IOUSBFindInterfaceRequest(
            bInterfaceClass: UInt16(kIOUSBFindInterfaceDontCare),
            bInterfaceSubClass: UInt16(kIOUSBFindInterfaceDontCare),
            bInterfaceProtocol: UInt16(kIOUSBFindInterfaceDontCare),
            bAlternateSetting: UInt16(kIOUSBFindInterfaceDontCare)
        )
        var iter: io_iterator_t = 0
        let rc = device.pointee!.pointee.CreateInterfaceIterator(
            UnsafeMutableRawPointer(device), &req, &iter
        )
        guard rc == kIOReturnSuccess else {
            throw USBError.ioKitFailure(rc, "CreateInterfaceIterator")
        }
        defer { IOObjectRelease(iter) }

        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            do {
                let iface = try queryInterfaceInterface(for: service)
                var claimed = false
                defer {
                    if !claimed {
                        _ = iface.pointee?.pointee.Release(UnsafeMutableRawPointer(iface))
                    }
                }

                let orc = iface.pointee!.pointee.USBInterfaceOpen(UnsafeMutableRawPointer(iface))
                if orc != kIOReturnSuccess {
                    // Some interfaces are claimed by a kernel driver; skip.
                    continue
                }
                var closedIface = false
                defer {
                    if !closedIface && !claimed {
                        _ = iface.pointee?.pointee.USBInterfaceClose(UnsafeMutableRawPointer(iface))
                    }
                }

                if let (inPipe, outPipe) = try findBulkPipePair(in: iface) {
                    claimed = true
                    closedIface = true
                    return (iface, inPipe, outPipe)
                }
            } catch {
                continue
            }
        }
        throw USBError.interfaceNotFound
    }

    private static func queryInterfaceInterface(for service: io_service_t) throws -> InterfaceRef {
        var plugin: PluginRef?
        var score: Int32 = 0
        let rc = IOCreatePlugInInterfaceForService(
            service,
            USBUUID.interfaceUserClient,
            USBUUID.cfPlugIn,
            &plugin,
            &score
        )
        guard rc == KERN_SUCCESS, let plug = plugin else {
            throw USBError.ioKitFailure(rc, "IOCreatePlugInInterfaceForService(interface)")
        }
        defer { _ = plug.pointee?.pointee.Release(UnsafeMutableRawPointer(plug)) }

        var raw: LPVOID?
        let qrc = plug.pointee!.pointee.QueryInterface(
            UnsafeMutableRawPointer(plug),
            CFUUIDGetUUIDBytes(USBUUID.interfaceInterface500),
            &raw
        )
        guard qrc == S_OK, let raw = raw else {
            throw USBError.ioKitFailure(Int32(qrc), "QueryInterface(kIOUSBInterfaceInterfaceID500)")
        }
        return raw.assumingMemoryBound(to: Optional<UnsafeMutablePointer<IOUSBInterfaceInterface500>>.self)
    }

    /// Walk pipe refs 1…N and return the first (IN, OUT) bulk pair.
    /// Pipe 0 is always the default control endpoint; bulk pipes start at 1.
    private static func findBulkPipePair(in iface: InterfaceRef) throws -> (inPipe: UInt8, outPipe: UInt8)? {
        var count: UInt8 = 0
        let rc = iface.pointee!.pointee.GetNumEndpoints(UnsafeMutableRawPointer(iface), &count)
        guard rc == kIOReturnSuccess else { return nil }

        var inPipe: UInt8? = nil
        var outPipe: UInt8? = nil
        for pipeRef in 1...count {
            var direction: UInt8 = 0
            var number: UInt8 = 0
            var transferType: UInt8 = 0
            var maxPacketSize: UInt16 = 0
            var interval: UInt8 = 0
            let prc = iface.pointee!.pointee.GetPipeProperties(
                UnsafeMutableRawPointer(iface),
                pipeRef,
                &direction, &number, &transferType, &maxPacketSize, &interval
            )
            guard prc == kIOReturnSuccess else { continue }
            guard transferType == UInt8(kUSBBulk) else { continue }
            if direction == UInt8(kUSBIn), inPipe == nil { inPipe = pipeRef }
            if direction == UInt8(kUSBOut), outPipe == nil { outPipe = pipeRef }
            if let i = inPipe, let o = outPipe { return (i, o) }
        }
        return nil
    }
}
