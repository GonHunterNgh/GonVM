import Foundation
import OSMatesDomain

// Reads the text on a machine's screen on the Mac, so that agents need not read it from pixels (ADR-0036), and a
// worker can read Windows' update and stop screens (ADR-0060).
public protocol TextRecognizer: Sendable {
    func recognizeText(in png: Data) async throws -> [ScreenText]
    func recognizeText(in png: Data, frame: FrameID?, region: DisplayRegion?) async throws -> [ScreenText]
    // Readies the recognizer before the first read that must be quick.
    func prepare() async
}

extension TextRecognizer {
    public func recognizeText(in png: Data, frame: FrameID?, region: DisplayRegion?) async throws -> [ScreenText] {
        let lines = try await recognizeText(in: png)
        guard let region else { return lines }
        return lines.filter { line in
            line.x >= region.x && line.y >= region.y
                && line.x + line.width <= region.x + region.width
                && line.y + line.height <= region.y + region.height
        }
    }

    public func prepare() async {}
}
