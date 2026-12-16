import CoreGraphics
import Foundation
import ImageIO
import OSMatesDomain
import Synchronization
import Testing

@testable import OSMatesVision

@Suite struct OCRFrameCacheTests {
    private static func blankPNG(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func line(_ text: String, x: Int = 0, y: Int = 0, width: Int = 40, height: Int = 16) -> ScreenText {
        ScreenText(text: text, confidence: 0.9, x: x, y: y, width: width, height: height)
    }

    @Test func lruEvictsLeastRecentlyUsedEntry() {
        let cache = OCRFrameCache(capacity: 2)
        let epoch = DisplayEpoch(rawValue: 0x1234)
        let frame1 = FrameID(epoch: epoch, number: 1)
        let frame2 = FrameID(epoch: epoch, number: 2)
        let frame3 = FrameID(epoch: epoch, number: 3)

        cache.insert([Self.line("one")], frameID: frame1)
        cache.insert([Self.line("two")], frameID: frame2)
        // Touch frame1 so frame2 becomes the least recently used entry.
        #expect(cache.value(frameID: frame1) == [Self.line("one")])

        cache.insert([Self.line("three")], frameID: frame3)

        #expect(cache.count == 2)
        #expect(cache.value(frameID: frame1) == [Self.line("one")])
        #expect(cache.value(frameID: frame2) == nil)
        #expect(cache.value(frameID: frame3) == [Self.line("three")])
    }

    @Test func distinguishesKeysByFrameIDAndRegion() {
        let cache = OCRFrameCache(capacity: 4)
        let epoch = DisplayEpoch(rawValue: 0x5678)
        let frame1 = FrameID(epoch: epoch, number: 1)
        let frame2 = FrameID(epoch: epoch, number: 2)
        let topLeft = DisplayRegion(x: 0, y: 0, width: 100, height: 100)
        let bottomRight = DisplayRegion(x: 100, y: 100, width: 100, height: 100)

        cache.insert([Self.line("full")], frameID: frame1, region: nil)
        cache.insert([Self.line("top-left")], frameID: frame1, region: topLeft)
        cache.insert([Self.line("bottom-right")], frameID: frame1, region: bottomRight)

        #expect(cache.value(frameID: frame1, region: nil) == [Self.line("full")])
        #expect(cache.value(frameID: frame1, region: topLeft) == [Self.line("top-left")])
        #expect(cache.value(frameID: frame1, region: bottomRight) == [Self.line("bottom-right")])
        #expect(cache.value(frameID: frame2, region: topLeft) == nil)

        cache.clear()
        #expect(cache.count == 0)
        #expect(cache.value(frameID: frame1, region: nil) == nil)
    }

    @Test func cropsBeforeRecognitionRemapsCoordinatesAndCachesHits() async throws {
        let cache = OCRFrameCache(capacity: 8)
        let png = try Self.blankPNG(width: 800, height: 400)
        let frame1 = FrameID(epoch: DisplayEpoch(rawValue: 0x9999), number: 1)
        let region = DisplayRegion(x: 120, y: 80, width: 200, height: 100)
        let seenSizes = Mutex<[(width: Int, height: Int)]>([])

        let recognizer = VisionTextRecognizer(
            deadline: .seconds(5), clock: ContinuousClock(), cache: cache
        ) { image in
            seenSizes.withLock { $0.append((image.width, image.height)) }
            return [ScreenText(text: "Save", confidence: 0.95, x: 10, y: 20, width: 50, height: 18)]
        }

        let first = try await recognizer.recognizeText(in: png, frame: frame1, region: region)
        let second = try await recognizer.recognizeText(in: png, frame: frame1, region: region)

        let expected = [ScreenText(text: "Save", confidence: 0.95, x: 130, y: 100, width: 50, height: 18)]
        #expect(first == expected)
        #expect(second == expected)
        #expect(seenSizes.withLock { $0.count } == 1)
        #expect(seenSizes.withLock { $0.first?.width == 200 && $0.first?.height == 100 })

        // Same frame with another region misses the cache and crops to the second region.
        let otherRegion = DisplayRegion(x: 10, y: 10, width: 64, height: 32)
        let other = try await recognizer.recognizeText(in: png, frame: frame1, region: otherRegion)
        #expect(other == [ScreenText(text: "Save", confidence: 0.95, x: 20, y: 30, width: 50, height: 18)])
        #expect(seenSizes.withLock { $0.count } == 2)
        #expect(seenSizes.withLock { $0.last?.width == 64 && $0.last?.height == 32 })

        // Out-of-bounds region returns empty without calling recognition.
        let empty = try await recognizer.recognizeText(
            in: png, frame: frame1, region: DisplayRegion(x: 900, y: 0, width: 50, height: 50))
        #expect(empty.isEmpty)
        #expect(seenSizes.withLock { $0.count } == 2)

        // Different captured pixels under the same sampled FrameID must NOT return stale cached OCR.
        let alteredPng = try Self.blankPNG(width: 801, height: 400)
        _ = try await recognizer.recognizeText(in: alteredPng, frame: frame1, region: region)
        #expect(seenSizes.withLock { $0.count } == 3)
    }
}
