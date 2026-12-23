//
//  SMCFanWriter.swift
//  SanoFanHelper  (privileged daemon — NOT part of the default app build)
//
//  ⚠️ ROOT-ONLY. This file is compiled ONLY into the signed `SanoFanHelper`
//  launchd daemon. It is intentionally NOT a member of the SanoCore / SanoApp
//  targets and is excluded from the SPM + xcodegen build on this unsigned machine
//  (0 signing identities) — the integrator wires it in for a signed build.
//
//  It is the ONLY place in the project that issues an SMC *write* selector. The
//  in-app `SMCFanReader` is strictly read-only; all writes (commit a fan target
//  `F{n}Tg`, flip the `FS!` manual/auto bitmask) live here and run as root inside
//  the privileged helper, never inside the sandboxed app.
//
//  SAFETY: every commanded RPM is re-clamped to `[safe, max]` read FROM THE SMC
//  here — the helper never trusts bounds supplied by the caller.
//

import Foundation
import IOKit

/// Read+write AppleSMC client for the fan key family, used by the privileged
/// helper. Mirrors the proven Apple-Silicon IOKit user-client pattern of the
/// in-app `SMCFanReader` (kernel method index `2`, SMC command in `data8`,
/// `NSLock`-serialised) and adds the `writeKey` (command `6`) path.
///
/// `@unchecked Sendable`: `io_connect_t` is a process-wide handle; the
/// `GetKeyInfo → ReadKey/WriteKey` pairs must not interleave, so every entry
/// point serialises on an `NSLock`.
final class SMCFanWriter: @unchecked Sendable {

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
        case writeKey   = 6   // ← the write path; never used by the in-app reader.
        case getKeyInfo = 9
    }

    /// The ONLY kernel method index for AppleSMC user-client struct calls.
    private static let kernelIndexSMC: UInt32 = 2

    /// Hard cap on fan index: one digit, because `F{n}Tg` must stay a 4-char key
    /// (a two-digit `n` would truncate to a different, unintended key).
    private static let maxFans = 10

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

    // MARK: - Public write API (lock-serialised)

    /// Errors surfaced to the XPC layer (mapped to `NSError`).
    enum WriteError: Error {
        case noSuchFan
        case keyInfoFailed(String)
        case writeFailed(String)
        case unsupportedType(String)
    }

    /// Commit a manual RPM target for one fan:
    ///   1. server-side re-clamp into `[safe, max]` read from the SMC itself,
    ///   2. flip this fan's `FS!` manual bit,
    ///   3. write `F{n}Tg` encoded in the key's native data type.
    ///
    /// `requestedSafe` / `requestedMax` are *hints* from the caller and are
    /// IGNORED for clamping — we trust only the live SMC `F{n}Sf` / `F{n}Mx`.
    func setFanTarget(fanID: Int, rpm: Double) throws {
        lock.lock(); defer { lock.unlock() }

        guard fanID >= 0, fanID < Self.maxFans else { throw WriteError.noSuchFan }

        // Confirm the fan exists by reading its envelope.
        guard let maxRPM = readDoubleLocked("F\(fanID)Mx"), maxRPM.isFinite, maxRPM > 0 else {
            throw WriteError.noSuchFan
        }
        let minRPM = readDoubleLocked("F\(fanID)Mn") ?? 0
        let safeRPM = readDoubleLocked("F\(fanID)Sf") ?? 0
        let floor = Swift.max(minRPM.isFinite ? minRPM : 0, safeRPM.isFinite ? safeRPM : 0)
        // No readable floor ⇒ no safe value to command (some machines report
        // `F{n}Sf == 0`, leaving `F{n}Mn` as the only floor). Refuse, don't guess.
        guard floor > 0 else { throw WriteError.keyInfoFailed("F\(fanID)Mn") }

        // Authoritative clamp — the helper never commands below the firmware floor.
        let clamped: Double
        if rpm.isFinite, maxRPM >= floor {
            clamped = Swift.min(Swift.max(rpm, floor), maxRPM)
        } else {
            clamped = floor
        }

        try setManualBitLocked(fanID: fanID, manual: true)
        do {
            try writeDoubleLocked("F\(fanID)Tg", value: clamped)
        } catch {
            // Never leave the fan in manual at whatever target it held before.
            try? setManualBitLocked(fanID: fanID, manual: false)
            throw error
        }
    }

    /// Return one fan (`fanID >= 0`) or all fans (`fanID < 0`) to firmware/auto
    /// control by clearing the relevant `FS!` manual bit(s).
    func setAuto(fanID: Int) throws {
        lock.lock(); defer { lock.unlock() }

        if fanID < 0 {
            guard let countRaw = readDoubleLocked("FNum"), countRaw.isFinite else { return }
            let count = Swift.min(Int(countRaw), Self.maxFans)
            // Release every fan even if one refuses; report the first failure.
            var firstError: Error?
            for n in 0..<Swift.max(count, 0) {
                do { try setManualBitLocked(fanID: n, manual: false) }
                catch { firstError = firstError ?? error }
            }
            if let firstError { throw firstError }
        } else {
            guard fanID < Self.maxFans else { throw WriteError.noSuchFan }
            try setManualBitLocked(fanID: fanID, manual: false)
        }
    }

    // MARK: - FS! bitmask read-modify-write (caller holds lock)

    /// Set/clear fan `n`'s bit in the `FS!` manual/auto bitmask without disturbing
    /// the other fans (read-modify-write).
    private func setManualBitLocked(fanID: Int, manual: Bool) throws {
        // Apple Silicon has no `FS!` bitmask: each fan has its own `F{n}Md` mode
        // byte (0 = auto, 1 = manual). Prefer it when the SMC exposes it.
        let modeKey = "F\(fanID)Md"
        var modeProbe = SMCParamStruct()
        modeProbe.key = fourCC(modeKey)
        if call(.getKeyInfo, &modeProbe) != nil {
            try writeDoubleLocked(modeKey, value: manual ? 1 : 0)
            return
        }

        // Intel: the key is "FS! " (trailing space) on most machines; some report "FS!".
        let key = resolveBitmaskKeyLocked()
        var input = SMCParamStruct()
        input.key = fourCC(key)
        guard let info = call(.getKeyInfo, &input) else {
            throw WriteError.keyInfoFailed(key)
        }
        let size = Int(info.keyInfo.dataSize)
        guard size > 0, size <= 4 else { throw WriteError.unsupportedType("FS! size \(size)") }

        // Read current mask.
        input.keyInfo = info.keyInfo
        guard let out = call(.readKey, &input) else { throw WriteError.writeFailed(key) }
        let b = out.bytes
        let cur = [b.0, b.1, b.2, b.3]
        var mask: UInt32 = 0
        for i in 0..<min(size, 4) { mask = (mask << 8) | UInt32(cur[i]) }

        // Modify.
        if manual { mask |= (1 << UInt32(fanID)) }
        else      { mask &= ~(1 << UInt32(fanID)) }

        // Write back, big-endian into the key's byte width.
        var write = SMCParamStruct()
        write.key = fourCC(key)
        write.keyInfo = info.keyInfo
        write.bytes = bigEndianBytes(mask, width: size)
        guard let res = call(.writeKey, &write), res.result == 0 else {
            throw WriteError.writeFailed("FS! write")
        }
    }

    /// Probe whether the SMC names the bitmask "FS! " (trailing space) or "FS!".
    private func resolveBitmaskKeyLocked() -> String {
        var probe = SMCParamStruct()
        probe.key = fourCC("FS! ")
        if call(.getKeyInfo, &probe) != nil { return "FS! " }
        return "FS!"
    }

    // MARK: - Typed write of an `F{n}Tg` value (caller holds lock)

    /// Encode `value` into the key's native data type (`fpe2`/`flt`/`ui16` …) and
    /// write it. Mirrors the reader's decoder, inverted.
    private func writeDoubleLocked(_ key: String, value: Double) throws {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        guard let info = call(.getKeyInfo, &input) else { throw WriteError.keyInfoFailed(key) }
        let size = Int(info.keyInfo.dataSize)
        let type = fourCCToString(info.keyInfo.dataType).trimmingCharacters(in: .whitespaces)
        guard size > 0 else { throw WriteError.unsupportedType("\(key) size 0") }

        var write = SMCParamStruct()
        write.key = fourCC(key)
        write.keyInfo = info.keyInfo
        write.bytes = try encode(value: value, type: type, size: size)

        guard let res = call(.writeKey, &write), res.result == 0 else {
            throw WriteError.writeFailed(key)
        }
    }

    /// Encode a Double into the SMC byte layout for the given type/size.
    private func encode(value: Double, type: String, size: Int) throws -> SMCBytes {
        var raw = [UInt8](repeating: 0, count: 32)

        switch type {
        case "flt":
            guard size >= 4 else { throw WriteError.unsupportedType("flt size \(size)") }
            let bits = Float(value).bitPattern         // little-endian on the wire
            raw[0] = UInt8(truncatingIfNeeded: bits)
            raw[1] = UInt8(truncatingIfNeeded: bits >> 8)
            raw[2] = UInt8(truncatingIfNeeded: bits >> 16)
            raw[3] = UInt8(truncatingIfNeeded: bits >> 24)

        case "ui8", "ui16", "ui32", "ui64":
            let v = UInt64(Swift.max(value, 0).rounded())
            for i in 0..<min(size, 8) {
                raw[i] = UInt8(truncatingIfNeeded: v >> UInt64(8 * (size - 1 - i)))
            }

        default:
            // [s|f]p<intHex><fracHex> fixed-point — `fpe2` (unsigned 14.2, ×4) is
            // the common fan target type.
            guard type.count == 4,
                  let lead = type.first, lead == "s" || lead == "f",
                  let frac = UInt8(String(Array(type)[3]), radix: 16) else {
                throw WriteError.unsupportedType(type)
            }
            let scaled = (value * Double(1 << frac)).rounded()
            let intVal = Int64(Swift.max(scaled, 0))    // fan targets are non-negative
            let u = UInt64(bitPattern: intVal)
            for i in 0..<min(size, 4) {
                raw[i] = UInt8(truncatingIfNeeded: u >> UInt64(8 * (size - 1 - i)))
            }
        }

        return bytesTuple(raw)
    }

    // MARK: - Read helpers (caller holds lock) — for the server-side clamp only

    private func readDoubleLocked(_ key: String) -> Double? {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        guard let info = call(.getKeyInfo, &input) else { return nil }
        input.keyInfo = info.keyInfo
        guard let out = call(.readKey, &input) else { return nil }
        return decode(type: fourCCToString(info.keyInfo.dataType),
                      size: Int(info.keyInfo.dataSize),
                      bytes: out.bytes)
    }

    private func decode(type: String, size: Int, bytes: SMCBytes) -> Double? {
        guard size > 0 else { return nil }
        let a = [bytes.0, bytes.1, bytes.2, bytes.3,
                 bytes.4, bytes.5, bytes.6, bytes.7]
        let t = type.trimmingCharacters(in: .whitespaces)

        switch t {
        case "flt":
            guard size >= 4 else { return nil }
            let r = UInt32(a[0]) | (UInt32(a[1]) << 8) | (UInt32(a[2]) << 16) | (UInt32(a[3]) << 24)
            return Double(Float(bitPattern: r))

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

    // MARK: - IOKit call (caller holds lock)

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
        // `result != 0` is the SMC's own verdict (0x84 = no such key, write refused…).
        guard kr == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    // MARK: - Byte / FourCC helpers

    private func bigEndianBytes(_ v: UInt32, width: Int) -> SMCBytes {
        var raw = [UInt8](repeating: 0, count: 32)
        for i in 0..<min(width, 4) {
            raw[i] = UInt8(truncatingIfNeeded: v >> UInt32(8 * (width - 1 - i)))
        }
        return bytesTuple(raw)
    }

    private func bytesTuple(_ a: [UInt8]) -> SMCBytes {
        precondition(a.count >= 32)
        return (a[0],a[1],a[2],a[3],a[4],a[5],a[6],a[7],
                a[8],a[9],a[10],a[11],a[12],a[13],a[14],a[15],
                a[16],a[17],a[18],a[19],a[20],a[21],a[22],a[23],
                a[24],a[25],a[26],a[27],a[28],a[29],a[30],a[31])
    }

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
