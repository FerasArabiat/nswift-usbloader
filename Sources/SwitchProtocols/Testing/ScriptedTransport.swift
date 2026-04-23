// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// ScriptedTransport is a `Transport` conformance for tests: you pre-program
// the expected writes and the scripted reads, then run the protocol against
// it. The transport verifies that each write matches exactly and returns
// each scripted read in order — this lets us assert byte-exact fidelity
// against the upstream Java implementation without real USB hardware.
//
// Intended for test targets only. Kept in `Sources/` (not `Tests/`) so that
// multiple test targets can depend on the same fake.

import Foundation

public actor ScriptedTransport: Transport {
    public enum Step: Sendable, Equatable {
        /// The protocol is expected to write this exact byte sequence next.
        case expectWrite(Data, note: String = "")
        /// The protocol is expected to read at least this many bytes next;
        /// the transport returns `reply` (which may be shorter than the
        /// requested `maxBytes`, matching real USB bulk transfer semantics).
        case reply(Data, note: String = "")
    }

    public enum MismatchError: Error, CustomStringConvertible {
        case unexpectedWrite(actual: Data, expected: Step?, note: String)
        case unexpectedRead(expected: Step?, note: String)
        case scriptExhausted
        case leftover([Step])

        public var description: String {
            switch self {
            case .unexpectedWrite(let actual, let expected, let note):
                return "unexpected write (note: \(note)) actual=\(actual.hex) expected=\(String(describing: expected))"
            case .unexpectedRead(let expected, let note):
                return "unexpected read (note: \(note)) next=\(String(describing: expected))"
            case .scriptExhausted:
                return "transport script exhausted"
            case .leftover(let steps):
                return "script had unconsumed steps: \(steps)"
            }
        }
    }

    private var script: [Step]
    private(set) public var consumed: [Step] = []

    public init(_ script: [Step]) {
        self.script = script
    }

    public func write(_ data: Data, timeout: TimeInterval) async throws {
        guard !script.isEmpty else {
            throw MismatchError.unexpectedWrite(actual: data, expected: nil, note: "script empty")
        }
        let next = script.removeFirst()
        switch next {
        case .expectWrite(let expected, let note):
            guard data == expected else {
                throw MismatchError.unexpectedWrite(actual: data, expected: next, note: note)
            }
            consumed.append(next)
        case .reply:
            throw MismatchError.unexpectedWrite(actual: data, expected: next, note: "expected read, got write")
        }
    }

    public func read(maxBytes: Int, timeout: TimeInterval) async throws -> Data {
        guard !script.isEmpty else {
            throw MismatchError.unexpectedRead(expected: nil, note: "script empty")
        }
        let next = script.removeFirst()
        switch next {
        case .reply(let data, _):
            consumed.append(next)
            // Device can always send less than the buffer size; clip to maxBytes.
            return data.count <= maxBytes ? data : data.prefix(maxBytes)
        case .expectWrite(_, let note):
            throw MismatchError.unexpectedRead(expected: next, note: "expected write, got read: \(note)")
        }
    }

    /// Call from tests after the protocol run to assert the script was
    /// fully consumed.
    public func assertDone() throws {
        if !script.isEmpty {
            throw MismatchError.leftover(script)
        }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
