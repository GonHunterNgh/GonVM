import Foundation

// Computes the minimal bounding box of changed pixel tiles between two BGRA/XRGB8888 framebuffers.
public enum FrameDiffBox {
    public static func compute(
        previous: UnsafeRawBufferPointer,
        current: UnsafeRawBufferPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        tileSize: Int = 32
    ) -> DisplayRegion? {
        guard width > 0, height > 0, tileSize > 0, bytesPerRow >= width * 4 else { return nil }
        let requiredBytes = (height - 1) * bytesPerRow + width * 4
        guard previous.count == current.count, previous.count >= requiredBytes else { return nil }
        guard let prevBase = previous.baseAddress, let currBase = current.baseAddress else { return nil }

        var minX = width
        var minY = height
        var maxX = 0
        var maxY = 0

        for tileY in stride(from: 0, to: height, by: tileSize) {
            let yEnd = min(tileY + tileSize, height)
            for tileX in stride(from: 0, to: width, by: tileSize) {
                let xEnd = min(tileX + tileSize, width)
                let rowBytes = (xEnd - tileX) * 4
                let xOffset = tileX * 4
                var differs = false
                for y in tileY..<yEnd {
                    let rowOffset = y * bytesPerRow + xOffset
                    if memcmp(prevBase + rowOffset, currBase + rowOffset, rowBytes) != 0 {
                        differs = true
                        break
                    }
                }
                if differs {
                    if tileX < minX { minX = tileX }
                    if tileY < minY { minY = tileY }
                    if xEnd > maxX { maxX = xEnd }
                    if yEnd > maxY { maxY = yEnd }
                }
            }
        }

        guard maxX > minX, maxY > minY else { return nil }
        return DisplayRegion(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public static func compute(
        previous: Data,
        current: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        tileSize: Int = 32
    ) -> DisplayRegion? {
        previous.withUnsafeBytes { prev in
            current.withUnsafeBytes { curr in
                compute(
                    previous: prev, current: curr, width: width, height: height, bytesPerRow: bytesPerRow,
                    tileSize: tileSize)
            }
        }
    }
}
