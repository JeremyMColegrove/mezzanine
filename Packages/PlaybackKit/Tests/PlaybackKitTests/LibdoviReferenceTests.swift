import Foundation
import Libdovi
import Testing
@testable import PlaybackKit

/// The Swift RPU port against the reference: libdovi (quietvoid's `dolby_vision`, the C API of the
/// copy MPVKit bundles). Not used for playback — its unimplemented paths panic, which would abort
/// the app — but every converted RPU must be byte-identical to what it writes.
@Suite struct LibdoviReferenceTests {
    /// libdovi's mode 2: profile 8.1, mapping set to identity for FEL.
    static func reference(_ unit: [UInt8], mode: UInt8?) throws -> [UInt8] {
        let rpu = try #require(unit.withUnsafeBufferPointer { dovi_parse_unspec62_nalu($0.baseAddress, $0.count) })
        defer { dovi_rpu_free(rpu) }
        if let error = dovi_rpu_get_error(rpu) { Issue.record("libdovi: \(String(cString: error))") }
        if let mode { try #require(dovi_convert_rpu_with_mode(rpu, mode) == 0) }
        let data = try #require(dovi_write_unspec62_nalu(rpu))
        defer { dovi_data_free(data) }
        return Array(UnsafeBufferPointer(start: data.pointee.data, count: Int(data.pointee.len)))
    }

    @Test func roundTripMatchesLibdovi() throws {
        for (index, unit) in try DolbyVisionRPUTests.artRPUs().enumerated() {
            #expect(try DolbyVisionRPU(nalUnit: unit).nalUnit() == (try Self.reference(unit, mode: nil)), "RPU \(index)")
        }
    }

    @Test func profile81ConversionMatchesLibdovi() throws {
        for (index, unit) in try DolbyVisionRPUTests.artRPUs().enumerated() {
            var rpu = try DolbyVisionRPU(nalUnit: unit)
            try rpu.convertToProfile81()
            #expect(rpu.nalUnit() == (try Self.reference(unit, mode: 2)), "RPU \(index)")
        }
    }

    /// The same RPUs made MEL-like (NLQ zeroed by libdovi's mode 1), so the curve-preserving branch
    /// is compared too.
    @Test func melConversionMatchesLibdovi() throws {
        for unit in try DolbyVisionRPUTests.artRPUs().prefix(24) {
            let mel = try Self.reference(unit, mode: 1)
            var rpu = try DolbyVisionRPU(nalUnit: mel)
            #expect(rpu.enhancementLayer == .minimal)
            try rpu.convertToProfile81()
            #expect(rpu.nalUnit() == (try Self.reference(mel, mode: 2)))
        }
    }
}
