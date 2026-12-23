import Foundation
import IOKit

/// Minimal Apple System Management Controller (SMC) client.
///
/// Used for sensors the IORegistry does not expose cleanly — primarily the
/// battery temperature (`TB0T`) and live power rails (`PPBR`, `PDTR`, `PSTR`).
/// Implemented with the documented `kSMCReadKey` struct call.
final class SMCReader {

    // MARK: - SMC data structures (mirrors AppleSMC.kext layout)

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
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)
    }

    private enum Selector: UInt32 {
        case kSMCHandleYPCEvent = 2
        case kSMCReadKey = 5
        case kSMCGetKeyInfo = 9
    }

    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let openResult = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard openResult == kIOReturnSuccess else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    // MARK: - Key encoding

    /// Encode a four-character SMC key into its UInt32 representation.
    private func encode(_ key: String) -> UInt32 {
        var result: UInt32 = 0
        for char in key.utf8.prefix(4) {
            result = (result << 8) + UInt32(char)
        }
        return result
    }

    private func call(_ selector: Selector, _ input: inout SMCParamStruct) -> SMCParamStruct? {
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        let inputSize = MemoryLayout<SMCParamStruct>.stride

        let result = withUnsafeMutablePointer(to: &output) { outPtr -> kern_return_t in
            withUnsafePointer(to: &input) { inPtr in
                IOConnectCallStructMethod(
                    connection,
                    selector.rawValue,
                    inPtr, inputSize,
                    outPtr, &outputSize
                )
            }
        }
        guard result == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    // MARK: - Reading

    private func keyInfo(_ key: UInt32) -> SMCKeyInfoData? {
        var input = SMCParamStruct()
        input.key = key
        input.data8 = Selector.kSMCGetKeyInfo.rawValue.toUInt8OrZero
        guard let out = call(.kSMCGetKeyInfo, &input) else { return nil }
        return out.keyInfo
    }

    /// Read a key whose value is an `sp78` or `flt` float (temperatures, power).
    func readFloat(_ keyString: String) -> Double? {
        let key = encode(keyString)
        guard let info = keyInfo(key) else { return nil }

        var input = SMCParamStruct()
        input.key = key
        input.keyInfo = info
        input.data8 = Selector.kSMCReadKey.rawValue.toUInt8OrZero
        guard let out = call(.kSMCReadKey, &input) else { return nil }

        let size = Int(info.dataSize)
        let type = decode(info.dataType)
        let b = out.bytes

        switch type {
        case "flt ", "flt":
            // little-endian 32-bit float
            let raw = UInt32(b.0) | (UInt32(b.1) << 8) | (UInt32(b.2) << 16) | (UInt32(b.3) << 24)
            return Double(Float(bitPattern: raw))
        case "sp78":
            // signed fixed-point, 7 integer + 8 fraction bits (big-endian)
            let value = Int16(bitPattern: UInt16(b.0) << 8 | UInt16(b.1))
            return Double(value) / 256.0
        case "ui8", "ui16", "ui32":
            var value: UInt32 = 0
            let bytes = [b.0, b.1, b.2, b.3]
            for i in 0..<min(size, 4) {
                value |= UInt32(bytes[i]) << (8 * (size - 1 - i))
            }
            return Double(value)
        default:
            return nil
        }
    }

    private func decode(_ type: UInt32) -> String {
        let bytes = [
            UInt8((type >> 24) & 0xff),
            UInt8((type >> 16) & 0xff),
            UInt8((type >> 8) & 0xff),
            UInt8(type & 0xff)
        ]
        return String(decoding: bytes, as: UTF8.self)
    }
}

private extension UInt32 {
    /// SMC `data8` carries the selector byte; clamp safely.
    var toUInt8OrZero: UInt8 { self <= 255 ? UInt8(self) : 0 }
}
