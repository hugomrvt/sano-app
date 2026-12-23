import Foundation
import IOKit

/// Read-only AppleSMC client specialised for the fan key family.
///
/// Reads `FNum` (fan count) and, per fan index `n`, `F{n}Ac` (current RPM),
/// `F{n}Mn`/`F{n}Mx` (min/max RPM), `F{n}Sf` (firmware safe minimum), `F{n}Tg`
/// (commanded target) and the `FS!` manual/auto bitmask — projecting them into
/// `FanInfo` values.
///
/// Strictly READ-ONLY. It never issues a write selector: committing a fan target
/// needs root via a signed privileged helper (see `PrivilegedHelperXPC.swift`),
/// not this in-process client. Built on the same Apple-Silicon-proven IOKit
/// user-client pattern as `SMCSensorReader` (kernel method index `2`, the SMC
/// command in `data8`).
///
/// `@unchecked Sendable`: `io_connect_t` is a process-wide handle and the
/// `GetKeyInfo → ReadKey` pair must not interleave, so every entry point
/// serialises on an `NSLock`. Never invoke on `@MainActor` — blocking syscalls.
final class SMCFanReader: @unchecked Sendable {

    // MARK: SMC wire structures (mirror the AppleSMC.kext layout)

    private struct SMCVersion {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyInfoData {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    private struct SMCParamStruct {
        var key: UInt32 = 0
        var vers = SMCVersion()
        var pLimitData = SMCLimitData()
        var keyInfo = SMCKeyInfoData()
        // The kernel struct is 80 bytes: C pads `keyInfo` to 12. Swift would pack
        // `result` into that tail padding (→ 76 bytes, kIOReturnBadArgument).
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: SMCBytes =
            (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)
    }

    /// SMC command bytes (placed in `data8`, NOT the IOConnect selector).
    private enum Command: UInt8 {
        case readKey    = 5
        case getKeyInfo = 9
    }

    /// The ONLY kernel method index for AppleSMC user-client struct calls.
    private static let kernelIndexSMC: UInt32 = 2

    private let lock = NSLock()
    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            return nil
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    // MARK: Public API (lock-serialized)

    /// Read every fan into a `FanInfo`. Returns `[]` when `FNum` is unreadable or
    /// zero (fanless machines), or when the SMC could not be opened.
    func readFans() -> [FanInfo] {
        lock.lock(); defer { lock.unlock() }

        guard let countRaw = readDoubleLocked("FNum"), countRaw.isFinite else { return [] }
        let count = Int(countRaw)
        guard count > 0, count <= 16 else { return [] }   // sanity cap

        // FS! is a per-fan manual/auto bitmask: bit n set ⇒ fan n is in manual.
        let fsBits = readBitmaskLocked("FS! ") ?? readBitmaskLocked("FS!")

        var fans: [FanInfo] = []
        fans.reserveCapacity(count)
        for n in 0..<count {
            let actual = readDoubleLocked("F\(n)Ac") ?? 0
            let minRPM = readDoubleLocked("F\(n)Mn") ?? 0
            let maxRPM = readDoubleLocked("F\(n)Mx") ?? 0
            let safeRPM = readDoubleLocked("F\(n)Sf") ?? 0
            let target = readDoubleLocked("F\(n)Tg")

            // Apple Silicon has no `FS!` bitmask: each fan has its own `F{n}Md`
            // mode byte (0 = auto, 1 = manual).
            let isManual = fsBits.map { ($0 >> n) & 0x1 == 1 }
                ?? readDoubleLocked("F\(n)Md").map { $0 != 0 }
                ?? false
            let mode: FanMode = isManual ? .manual : .auto

            fans.append(
                FanInfo(id: n,
                        currentRPM: actual.isFinite ? actual : 0,
                        minRPM: minRPM.isFinite ? minRPM : 0,
                        maxRPM: maxRPM.isFinite ? maxRPM : 0,
                        safeRPM: safeRPM.isFinite ? safeRPM : 0,
                        targetRPM: (target?.isFinite ?? false) ? target : nil,
                        mode: mode)
            )
        }
        return fans
    }

    // MARK: Read + decode (caller holds lock)

    /// Read the `FS!` bitmask as an unsigned integer (its data type is typically a
    /// 2-byte big-endian integer / `hex_`).
    private func readBitmaskLocked(_ key: String) -> UInt32? {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        guard let info = call(.getKeyInfo, &input) else { return nil }
        input.keyInfo = info.keyInfo
        guard let out = call(.readKey, &input) else { return nil }
        let size = Int(info.keyInfo.dataSize)
        guard size > 0 else { return nil }
        let b = out.bytes
        let a = [b.0, b.1, b.2, b.3]
        var v: UInt32 = 0
        for i in 0..<min(size, 4) { v = (v << 8) | UInt32(a[i]) }
        return v
    }

    private func readDoubleLocked(_ key: String) -> Double? {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        guard let info = call(.getKeyInfo, &input) else { return nil }
        input.keyInfo = info.keyInfo
        guard let out = call(.readKey, &input) else { return nil }
        return decode(
            type: fourCCToString(info.keyInfo.dataType),
            size: Int(info.keyInfo.dataSize),
            bytes: out.bytes
        )
    }

    /// Generic fixed-point / float / integer decoder (matches `SMCSensorReader`).
    private func decode(type: String, size: Int, bytes: SMCBytes) -> Double? {
        guard size > 0 else { return nil }
        let a = [bytes.0, bytes.1, bytes.2, bytes.3,
                 bytes.4, bytes.5, bytes.6, bytes.7]
        let t = type.trimmingCharacters(in: .whitespaces)

        switch t {
        case "flt":
            guard size >= 4 else { return nil }
            let raw = UInt32(a[0]) | (UInt32(a[1]) << 8) | (UInt32(a[2]) << 16) | (UInt32(a[3]) << 24)
            return Double(Float(bitPattern: raw))

        case "ui8", "ui16", "ui32", "ui64", "si8", "si16", "si32", "si64":
            var v: UInt64 = 0
            for i in 0..<min(size, 8) { v = (v << 8) | UInt64(a[i]) }
            if t.hasPrefix("si") {
                let bits = min(size, 8) * 8
                if bits == 64 { return Double(Int64(bitPattern: v)) }
                let shift = 64 - bits
                return Double((Int64(bitPattern: v << shift)) >> shift)
            }
            return Double(v)

        default:
            // [s|f]p<intHex><fracHex>: fpe2 (unsigned 14.2, /4) is the common fan type.
            guard t.count == 4,
                  let lead = t.first, lead == "s" || lead == "f",
                  let frac = UInt8(String(Array(t)[3]), radix: 16) else { return nil }
            var raw: UInt32 = 0
            for i in 0..<min(size, 4) { raw = (raw << 8) | UInt32(a[i]) }
            let value: Double
            if lead == "s" {
                let bits = min(size, 4) * 8
                let shift = 32 - bits
                value = Double((Int32(bitPattern: raw << shift)) >> shift)
            } else {
                value = Double(raw)
            }
            return value / Double(1 << frac)
        }
    }

    // MARK: IOKit call (caller holds lock)

    private func call(_ command: Command, _ input: inout SMCParamStruct) -> SMCParamStruct? {
        assert(MemoryLayout<SMCParamStruct>.stride == 80, "SMC struct must match the 80-byte kernel layout")
        input.data8 = command.rawValue
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        let inputSize = MemoryLayout<SMCParamStruct>.stride

        let kr = withUnsafeMutablePointer(to: &output) { outPtr -> kern_return_t in
            withUnsafePointer(to: &input) { inPtr in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelIndexSMC,
                    inPtr, inputSize,
                    outPtr, &outputSize
                )
            }
        }
        guard kr == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    // MARK: FourCC helpers

    private func fourCC(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) + UInt32($1) }
    }

    private func fourCCToString(_ v: UInt32) -> String {
        String(decoding: [UInt8(truncatingIfNeeded: v >> 24),
                          UInt8(truncatingIfNeeded: v >> 16),
                          UInt8(truncatingIfNeeded: v >> 8),
                          UInt8(truncatingIfNeeded: v)], as: UTF8.self)
    }
}
