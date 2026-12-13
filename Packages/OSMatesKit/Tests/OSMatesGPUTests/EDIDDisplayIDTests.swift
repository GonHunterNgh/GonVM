import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesGPU

// The size at 120 Hz where a detailed timing cannot hold it, in a DisplayID 1.3 extension, and the one-rate layout of the
// Windows 3D driver in a DisplayID 2.0 one; `DecodedEDID` reads every block back by the standards alone (ADR-0252).
@Suite struct EDIDDisplayIDTests {
    static let linux = DisplaySpec.limits(engine: .hypervisor, system: .linux, scale: 1)
    static let windows = DisplaySpec.limits(engine: .hypervisor, system: .windows, scale: 2)

    // At scale 2 where Windows allows it, else at 1.
    static func windowsEDID(_ width: Int, _ height: Int, rates: EDID.Rates, hdr: Bool = false) -> EDID? {
        let scale = windows.contains(width: width, height: height) ? 2 : 1
        let size = DisplaySpec(width: width, height: height, scale: scale).windowsPhysicalSize
        return EDID(
            width: width, height: height,
            limits: DisplaySpec.limits(engine: .hypervisor, system: .windows, scale: scale),
            imageSize: EDID.ImageSize(width: size.width, height: size.height), rates: rates,
            highDynamicRange: hdr ? .standard : nil)
    }

    // CVT 1.2 reduced blanking v2 by the standard's steps, in kHz and lines.
    static func reducedBlankingV2(width: Int, height: Int, rate: Int) -> (clock: Int, verticalBlanking: Int) {
        let estimatedLinePeriod = (1_000_000 / Double(rate) - 460) / Double(height)
        let blanking = max(Int(460 / estimatedLinePeriod) + 1, 1 + 8 + 6)
        let hertz = Double(rate) * Double(height + blanking) * Double(width + 80)
        return (Int((hertz / 1000).rounded(.down)), blanking)
    }

    // The clock floored to the timing's steps of `step` kHz, which leaves the rate less than 0.002 Hz short.
    static func checkReducedBlankingV2(_ timing: DecodedEDID.DisplayIDTiming, rate: Int, step: Int) {
        let expected = reducedBlankingV2(width: timing.width, height: timing.height, rate: rate)
        let clock = expected.clock / step * step
        #expect(timing.pixelClockInKilohertz == clock, "\(timing.width) x \(timing.height) at \(rate) Hz")
        #expect(timing.verticalBlanking == expected.verticalBlanking, "\(timing.width) x \(timing.height)")
        #expect(timing.horizontalBlanking == 80 && timing.horizontalFrontPorch == 8 && timing.horizontalSync == 32)
        #expect(timing.verticalSync == 8 && timing.verticalBackPorch == 6 && timing.verticalFrontPorch >= 1)
        #expect(timing.horizontalSyncIsPositive && !timing.verticalSyncIsPositive && !timing.isInterlaced)
        #expect(timing.verticalBlankingTime >= 460)
        #expect((0..<0.002).contains(Double(rate) - timing.refreshRate), "\(timing.refreshRate) Hz")
    }

    // drm_mode_vrefresh: the clock over the total raster, to the closest hertz.
    static func linuxRate(_ timing: DecodedEDID.DisplayIDTiming) -> Int {
        let total = (timing.width + timing.horizontalBlanking) * (timing.height + timing.verticalBlanking)
        return (timing.pixelClockInKilohertz * 1000 + total / 2) / total
    }

    // edid-decode's CVT calculator (v4l-utils, calc-gtf-cvt.cpp) for `--cvt w=...,h=...,fps=...,rb=2`.
    @Test func matchesAnotherCVTCalculator() {
        for (width, height, rate, clock, frontPorch) in [
            (2560, 1600, 120, 536_659, 80), (2880, 1800, 120, 677_011, 92), (3024, 1964, 120, 774_385, 101),
            (1920, 1200, 120, 305_040, 57), (5120, 2880, 120, 1_902_576, 155), (2880, 1800, 60, 328_915, 38),
        ] {
            let timing = EDID.reducedBlankingV2(width: width, height: height, refreshRate: rate)
            #expect(timing.clock == clock && timing.blankingLines - 14 == frontPorch, "\(width) x \(height)")
        }
    }

    @Test func offersLinux120HzPastADetailedTiming() throws {
        for (width, height, aspect) in [
            (2880, 1800, 5), (2568, 1904, 8), (3024, 1964, 8), (3456, 2160, 5), (4000, 2500, 5), (4088, 2555, 5),
            (3840, 2160, 4), (3200, 2400, 2), (3000, 2000, 8),
        ] {
            let edid = try #require(
                EDID(width: width, height: height, limits: Self.linux, rates: .offeringHighRefresh(displayID: true)))
            #expect(edid.highRefreshRate == nil && edid.displayIDRefreshRate == 120)
            let bytes = edid.bytes
            let decoded = try DecodedEDID(bytes)
            #expect(bytes.count == 256 && decoded.extensionTags == [0x70], "\(width) x \(height)")
            let preferred = try #require(decoded.preferred)
            #expect(preferred.width == width && preferred.height == height && preferred.refreshRate < 60.01)
            // libdisplay-info before 0.2 drops an EDID with a DisplayID 2.0 section, and Linux before 5.18 reads no
            // Type VII timing.
            let section = try #require(decoded.displayIDs.first)
            #expect(section.version == 0x13 && section.productType == 3 && section.extensionCount == 0)
            #expect(section.dataBlocks.map(\.tag) == [0x03] && section.dataBlocks[0].revision == 0)
            let timing = try #require(section.timings.first)
            #expect(section.timings.count == 1 && timing.width == width && timing.height == height)
            #expect(!timing.isPreferred, "Linux keeps the 60 Hz timing first")
            #expect(timing.aspectRatio == aspect, "\(width) x \(height)")
            Self.checkReducedBlankingV2(timing, rate: 120, step: 10)
            #expect(Self.linuxRate(timing) == 120, "\(width) x \(height)")
            let without = try #require(
                EDID(width: width, height: height, limits: Self.linux, rates: .offeringHighRefresh(displayID: false)))
            #expect((0..<128).filter { bytes[$0] != without.bytes[$0] } == [126, 127], "only the extension count")
        }
    }

    // A size a detailed timing holds at 120 Hz has it in the CTA-861 extension, with no DisplayID one, as before.
    @Test func keepsTheCTAExtensionWhereADetailedTimingHolds() throws {
        for (width, height) in [(1280, 800), (1920, 1200), (2560, 1600), (2880, 1696)] {
            let with = try #require(
                EDID(width: width, height: height, limits: Self.linux, rates: .offeringHighRefresh(displayID: true)))
            let without = try #require(
                EDID(width: width, height: height, limits: Self.linux, rates: .offeringHighRefresh(displayID: false)))
            #expect(with.bytes == without.bytes && with.displayIDRefreshRate == nil, "\(width) x \(height)")
        }
    }

    // With HDR the CTA-861 extension stays block 1, and the DisplayID one follows it.
    @Test func hdrKeepsItsBlocksBeforeTheDisplayID() throws {
        let hdr = try #require(
            EDID(
                width: 2880, height: 1800, limits: Self.linux, rates: .offeringHighRefresh(displayID: true),
                highDynamicRange: .standard))
        let decoded = try DecodedEDID(hdr.bytes)
        #expect(hdr.bytes.count == 384 && decoded.extensionTags == [0x02, 0x70])
        let cta = try #require(decoded.extensions.first)
        #expect(try cta.staticMetadata()?.smpteST2084 == true && cta.timings.isEmpty)
        let plain = try #require(
            EDID(
                width: 2880, height: 1800, limits: Self.linux, rates: .offeringHighRefresh(displayID: false),
                highDynamicRange: .standard))
        #expect(Array(hdr.bytes[128..<256]) == Array(plain.bytes[128..<256]))
    }

    static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    // What a Windows 11 guest kept of the 2D GPU's EDID at 2880 x 1800, scale 2, before this layout (research
    // 2026-12-13, round 3).
    @Test func the2DWindowsEDIDKeepsItsBytes() throws {
        let seen = Self.bytes(
            "00ffffffffffff003e6d01000000000000240104a022157806ee91a3544c99260f505421080081c081009500a9c0b300d1c0d100"
                + "0101ef8340a0b00834703020360050d21000001a000000fc004f534d617465730a20202020200000001000000000000000000000"
                + "0000000000000010000000000000000000000000000000c6")
        let edid = try #require(Self.windowsEDID(2880, 1800, rates: .offeringHighRefresh(displayID: false)))
        #expect(edid.bytes == seen)
    }

    // MARK: - The Windows 3D driver

    // Its rate for every mode: the first detailed timing of the base block, or else the first Type I or Type VII
    // timing of a DisplayID extension in the blocks the base block counts, as pixel clock over total raster, snapped
    // to whole hertz within 0.05 Hz.
    static func driverRate(_ bytes: [UInt8]) -> (numerator: Int, denominator: Int)? {
        var clock = 0
        var total = 0
        for index in 0..<4 {
            let d = Array(bytes[(54 + 18 * index)..<(72 + 18 * index)])
            let pixelClock = Int(d[0]) | Int(d[1]) << 8
            guard pixelClock != 0 else { continue }
            let width = Int(d[2]) | Int(d[4] >> 4) << 8
            let horizontalBlanking = Int(d[3]) | Int(d[4] & 0x0F) << 8
            let height = Int(d[5]) | Int(d[7] >> 4) << 8
            let verticalBlanking = Int(d[6]) | Int(d[7] & 0x0F) << 8
            clock = pixelClock * 10_000
            total = (width + horizontalBlanking) * (height + verticalBlanking)
            break
        }
        var block = 1
        while clock == 0, block <= Int(bytes[126]), (block + 1) * 128 <= bytes.count {
            let did = Array(bytes[(block * 128)..<(block * 128 + 128)])
            block += 1
            guard did[0] == 0x70 else { continue }
            let isVersion2 = did[1] >= 0x20
            let end = min(5 + Int(did[2]), 127)
            var offset = 5
            while offset + 3 <= end, offset + 3 + Int(did[offset + 2]) <= end {
                if did[offset] == (isVersion2 ? 0x22 : 0x03), did[offset + 2] >= 20 {
                    let t = Array(did[(offset + 3)..<(offset + 23)])
                    func field(_ index: Int) -> Int { (Int(t[index]) | Int(t[index + 1]) << 8) + 1 }
                    clock = ((Int(t[0]) | Int(t[1]) << 8 | Int(t[2]) << 16) + 1) * (isVersion2 ? 1000 : 10_000)
                    total = (field(4) + field(6)) * (field(12) + field(14))
                    break
                }
                offset += 3 + Int(did[offset + 2])
            }
        }
        guard clock != 0, total != 0 else { return nil }
        let millihertz = (clock * 1000 + total / 2) / total
        let hertz = (millihertz + 500) / 1000
        return abs(millihertz - hertz * 1000) <= 50 ? (hertz, 1) : (millihertz, 1000)
    }

    // What the driver hands Windows: its own 1024 x 768 preferred timing, then the base block's display descriptors
    // other than dummies, the extensions before the first DisplayID one, no image size, and a new checksum.
    static func windowsView(_ bytes: [UInt8]) -> [UInt8] {
        var base = Array(bytes[0..<128])
        let dummy: [UInt8] = [0, 0, 0, 0x10] + [UInt8](repeating: 0, count: 14)
        var descriptors: [[UInt8]] = [
            [0x64, 0x19, 0x00, 0x40, 0x41, 0x00, 0x26, 0x30, 0x18, 0x88, 0x36, 0, 0, 0, 0, 0, 0, 0x18]
        ]
        for index in 0..<4 {
            let d = Array(base[(54 + 18 * index)..<(72 + 18 * index)])
            if d[0] == 0, d[1] == 0, d[3] != 0x10, descriptors.count < 4 {
                descriptors.append(d)
            }
        }
        while descriptors.count < 4 { descriptors.append(dummy) }
        base.replaceSubrange(54..<126, with: descriptors.flatMap(\.self))
        var kept = 0
        while kept < Int(bytes[126]), (kept + 2) * 128 <= bytes.count, bytes[(kept + 1) * 128] != 0x70 {
            kept += 1
        }
        base[126] = UInt8(kept)
        base[21] = 0
        base[22] = 0
        base[127] = 0 &- base[0..<127].reduce(0, &+)
        return base + Array(bytes[128..<(128 * (kept + 1))])
    }

    static let windowsSizes = [
        (1920, 1200), (2048, 1440), (2560, 1600), (2880, 1800), (3024, 1964), (3456, 2234), (4480, 2520),
        (5120, 2880), (5120, 3200), (5456, 3064), (8184, 2048),
    ]

    @Test func givesTheDriverOneTimingAtItsRate() throws {
        for (width, height) in Self.windowsSizes {
            for rate in [60, 120] {
                for hdr in [false, true] {
                    let edid = try #require(Self.windowsEDID(width, height, rates: .single(rate), hdr: hdr))
                    let decoded = try DecodedEDID(edid.bytes)
                    #expect(decoded.extensionTags == [0x02, 0x70], "\(width) x \(height)")
                    #expect(decoded.descriptors.allSatisfy { if case .display = $0 { true } else { false } })
                    let section = try #require(decoded.displayIDs.first)
                    let timing = try #require(section.timings.first)
                    #expect(section.timings.count == 1 && timing.isPreferred)
                    #expect(timing.width == width && timing.height == height)
                    Self.checkReducedBlankingV2(timing, rate: rate, step: 1)
                    let read = try #require(Self.driverRate(edid.bytes))
                    #expect(read.numerator == rate && read.denominator == 1, "\(width) x \(height) at \(rate) Hz")
                }
            }
        }
    }

    // Every size a Windows display may have at scale 1 and 2, around each boundary: the driver reads exactly the rate.
    @Test func everyWindowsSizeGivesTheDriverItsRate() throws {
        for scale in DisplaySpec.scales {
            let limits = DisplaySpec.limits(engine: .hypervisor, system: .windows, scale: scale)
            for width in stride(from: limits.widths.lowerBound, through: limits.widths.upperBound, by: 104) {
                for height in [1440, 1600, 1696, 1697, 1800, 1964, 2160, 2234, 2880, 3200, 4095] {
                    guard limits.contains(width: width, height: height) else { continue }
                    for rate in [60, 120] {
                        let edid = try #require(
                            EDID(width: width, height: height, limits: limits, rates: .single(rate)))
                        let read = try #require(Self.driverRate(edid.bytes))
                        #expect(read.numerator == rate && read.denominator == 1, "\(width) x \(height) at \(rate) Hz")
                    }
                }
            }
        }
    }

    // Windows reads the bytes it read before: the driver replaces the base block's timings and drops the DisplayID
    // extension. Where the 60 Hz layout had no extension, Windows now finds an empty CTA-861 one.
    @Test func windowsReadsWhatItReadBefore() throws {
        for (width, height) in Self.windowsSizes {
            for hdr in [false, true] {
                let before = try #require(
                    Self.windowsEDID(width, height, rates: .offeringHighRefresh(displayID: false), hdr: hdr))
                for rate in [60, 120] {
                    let after = try #require(Self.windowsEDID(width, height, rates: .single(rate), hdr: hdr))
                    let seen = Self.windowsView(after.bytes)
                    if before.bytes.count == 256 {
                        #expect(seen == Self.windowsView(before.bytes), "\(width) x \(height)")
                    } else {
                        let earlier = Self.windowsView(before.bytes)
                        #expect(seen.count == 256 && seen[126] == 1 && earlier[126] == 0)
                        #expect((0..<128).filter { seen[$0] != earlier[$0] } == [126, 127], "\(width) x \(height)")
                        let native: UInt8 = after.timingWidth == width ? 1 : 0
                        #expect(Array(seen[128..<132]) == [0x02, 0x03, 0x04, native])
                    }
                }
            }
        }
    }

    // What the same guest kept of the 3D GPU's EDID at 2560 x 1600, scale 2, after the driver rewrote it.
    @Test func windowsKeepsTheMonitorItHad() throws {
        let seen = Self.bytes(
            "00ffffffffffff003e6d01000000000000240104a000007806ee91a3544c99260f505421080081c081009500a9c0b300d1c0d100"
                + "0101641900404100263018883600000000000018000000fc004f534d617465730a20202020200000001000000000000000000000"
                + "00000000000000100000000000000000000000000000013a02030402ebd700a0a0405e60302036002aba1000001a000000000000"
                + "00000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"
                + "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000061")
        for rate in [60, 120] {
            let edid = try #require(Self.windowsEDID(2560, 1600, rates: .single(rate)))
            #expect(Self.windowsView(edid.bytes) == seen)
        }
    }

    // The driver takes block 1 for CTA-861 and reads its bytes from 4 to d - 2 as VICs: without HDR there are none,
    // and the DisplayID extension is never block 1.
    @Test func theDriverFindsNoVideoCodes() throws {
        for (width, height) in Self.windowsSizes {
            let bytes = try #require(Self.windowsEDID(width, height, rates: .single(120))).bytes
            #expect(bytes[128] == 0x02 && bytes[130] == 4, "\(width) x \(height)")
        }
    }

    @Test func refusesARateNoTimingHolds() {
        #expect(EDID(width: 2880, height: 1800, limits: Self.windows, rates: .single(0)) == nil)
        #expect(EDID(width: 8184, height: 2048, limits: Self.windows, rates: .single(1000)) == nil)
    }
}
