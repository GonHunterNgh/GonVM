import Foundation
import OSMatesDomain
import Synchronization

// Bounded LRU cache of OCR results keyed by `(frameID, region)` so repeated `screen_text` calls on the same frame
// return immediately without re-running Vision.
public final class OCRFrameCache: Sendable {
    public struct Key: Hashable, Sendable {
        public var frameID: FrameID
        public var region: DisplayRegion?
        public var imageDigest: Data?

        public init(frameID: FrameID, region: DisplayRegion? = nil, imageDigest: Data? = nil) {
            self.frameID = frameID
            self.region = region
            self.imageDigest = imageDigest
        }
    }

    private struct State {
        var entries: [Key: [ScreenText]] = [:]
        var order: [Key] = []
    }

    public let capacity: Int
    private let state = Mutex(State())

    public init(capacity: Int = 16) {
        self.capacity = max(0, capacity)
    }

    public var count: Int {
        state.withLock { $0.entries.count }
    }

    public func value(for key: Key) -> [ScreenText]? {
        state.withLock { state in
            guard let lines = state.entries[key] else { return nil }
            if let index = state.order.firstIndex(of: key) {
                state.order.remove(at: index)
                state.order.append(key)
            }
            return lines
        }
    }

    public func value(frameID: FrameID, region: DisplayRegion? = nil) -> [ScreenText]? {
        value(for: Key(frameID: frameID, region: region))
    }

    public func insert(_ lines: [ScreenText], for key: Key) {
        guard capacity > 0 else { return }
        state.withLock { state in
            if let index = state.order.firstIndex(of: key) {
                state.order.remove(at: index)
            }
            state.entries[key] = lines
            state.order.append(key)
            while state.order.count > capacity {
                let evicted = state.order.removeFirst()
                state.entries.removeValue(forKey: evicted)
            }
        }
    }

    public func insert(_ lines: [ScreenText], frameID: FrameID, region: DisplayRegion? = nil) {
        insert(lines, for: Key(frameID: frameID, region: region))
    }

    public func clear() {
        state.withLock { state in
            state.entries.removeAll()
            state.order.removeAll()
        }
    }
}
