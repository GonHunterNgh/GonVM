import Foundation
import OSMatesDomain
import Testing

@testable import OSMatesDomain

@Suite struct FrameDiffBoxTests {
    @Test func returnsNilForIdenticalOrMismatchedBuffers() {
        let width = 64
        let height = 64
        let bytesPerRow = width * 4
        let buffer = Data(repeating: 0xAA, count: height * bytesPerRow)

        #expect(
            FrameDiffBox.compute(
                previous: buffer, current: buffer, width: width, height: height, bytesPerRow: bytesPerRow) == nil)
        #expect(
            FrameDiffBox.compute(
                previous: buffer, current: Data(repeating: 0xAA, count: 100), width: width, height: height,
                bytesPerRow: bytesPerRow) == nil)
        #expect(
            FrameDiffBox.compute(previous: buffer, current: buffer, width: 0, height: height, bytesPerRow: bytesPerRow)
                == nil)
    }

    @Test func alignsChangedPixelsToTileBoundingBox() {
        let width = 128
        let height = 128
        let bytesPerRow = width * 4
        let previous = Data(count: height * bytesPerRow)
        var current = previous

        // Mutate one pixel in tile (2, 3) -> pixel (70, 100).
        let offset = 100 * bytesPerRow + 70 * 4
        current[offset] = 0xFF

        let singleTile = FrameDiffBox.compute(
            previous: previous, current: current, width: width, height: height, bytesPerRow: bytesPerRow)
        #expect(singleTile == DisplayRegion(x: 64, y: 96, width: 32, height: 32))

        // Mutate another pixel in tile (0, 1) -> pixel (3, 40); bounding box covers tiles (0..2, 1..3).
        current[40 * bytesPerRow + 3 * 4] = 0x42
        let spanned = FrameDiffBox.compute(
            previous: previous, current: current, width: width, height: height, bytesPerRow: bytesPerRow)
        #expect(spanned == DisplayRegion(x: 0, y: 32, width: 96, height: 96))
    }

    @Test func clampsEdgeTilesToDisplayBounds() {
        let width = 100
        let height = 80
        let bytesPerRow = width * 4
        let previous = Data(count: height * bytesPerRow)
        var current = previous

        // Pixel (99, 79) lies inside partial tile starting at (96, 64), clamped to 100x80 -> 4x16.
        current[79 * bytesPerRow + 99 * 4 + 2] = 1
        let clamped = FrameDiffBox.compute(
            previous: previous, current: current, width: width, height: height, bytesPerRow: bytesPerRow)
        #expect(clamped == DisplayRegion(x: 96, y: 64, width: 4, height: 16))
    }

    @Test func frameChangeTracksLastChangedRegion() {
        var change = FrameChange()
        let width = 64
        let height = 64
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)

        let baselineChanged = pixels.withUnsafeBytes {
            change.update($0, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        #expect(!baselineChanged)
        #expect(change.lastChangedRegion == nil)

        pixels[35 * bytesPerRow + 40 * 4] = 9
        let changed = pixels.withUnsafeBytes {
            change.update($0, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        #expect(changed)
        #expect(change.lastChangedRegion == DisplayRegion(x: 32, y: 32, width: 32, height: 32))

        let repeatedChanged = pixels.withUnsafeBytes {
            change.update($0, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        #expect(!repeatedChanged)
        #expect(change.lastChangedRegion == DisplayRegion(x: 32, y: 32, width: 32, height: 32))

        pixels[0] = 3
        let nextChanged = pixels.withUnsafeBytes {
            change.update($0, width: width, height: height, bytesPerRow: bytesPerRow)
        }
        #expect(nextChanged)
        #expect(change.lastChangedRegion == DisplayRegion(x: 0, y: 0, width: 32, height: 32))
    }
}
