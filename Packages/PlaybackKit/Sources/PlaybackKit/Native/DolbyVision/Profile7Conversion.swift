import Foundation

/// Dolby Vision profile 7 → 8.1 on the fly, one HEVC access unit at a time: the enhancement layer
/// (`UNSPEC63` units) is dropped and every RPU (`UNSPEC62`) is rewritten by
/// `DolbyVisionRPU.convertToProfile81()`. The base layer's units pass through untouched, so the
/// picture is the HDR10 base layer shaped by the converted Dolby Vision metadata, which is what
/// other players (and dovi_tool's mode 2) produce.
enum Profile7Conversion {
    struct Output {
        var bytes: [UInt8]
        /// RPUs that couldn't be parsed or converted. They are dropped: a profile 7 RPU must not
        /// reach a profile 8 decoder.
        var failedRPUs: Int
    }

    /// The access unit with its enhancement layer removed and its RPU converted. Nil when its NAL
    /// lengths don't add up (`VideoFormat` then drops the packet and counts it as a failed RPU).
    static func convert(_ accessUnit: UnsafeRawBufferPointer, nalLengthSize: Int) -> Output? {
        guard (1...4).contains(nalLengthSize) else { return nil }
        var output: [UInt8] = []
        output.reserveCapacity(accessUnit.count)
        var failed = 0
        var position = 0
        while position < accessUnit.count {
            guard position + nalLengthSize <= accessUnit.count else { return nil }
            var length = 0
            for index in 0..<nalLengthSize { length = length << 8 | Int(accessUnit[position + index]) }
            let start = position + nalLengthSize
            guard length >= 2, start + length <= accessUnit.count else { return nil }
            let unit = UnsafeRawBufferPointer(rebasing: accessUnit[start..<(start + length)])
            position = start + length

            switch (unit[0] >> 1) & 0x3F {
            case DolbyVisionRPU.enhancementLayerNALType:
                continue
            case DolbyVisionRPU.rpuNALType:
                do {
                    var rpu = try DolbyVisionRPU(nalUnit: unit)
                    try rpu.convertToProfile81()
                    let converted = rpu.nalUnit()
                    guard let prefix = lengthPrefix(converted.count, size: nalLengthSize) else {
                        failed += 1
                        continue
                    }
                    output += prefix
                    output += converted
                } catch {
                    failed += 1
                }
            default:
                output.append(contentsOf: accessUnit[(start - nalLengthSize)..<position])
            }
        }
        return Output(bytes: output, failedRPUs: failed)
    }

    static func lengthPrefix(_ length: Int, size: Int) -> [UInt8]? {
        guard length < 1 << (8 * size) else { return nil }
        return (0..<size).reversed().map { UInt8(truncatingIfNeeded: length >> (8 * $0)) }
    }
}
