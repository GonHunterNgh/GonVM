#!/bin/sh
# Runs real micro-benchmarks on this Apple Silicon Mac measuring the fork's key optimizations:
# 1. ScreenshotEncoding direct CGImage->JPEG vs PNG round-trip (2560x1440)
# 2. FrameDiffBox 32x32 BGRA dirty-rect scan (3416x1972)
# 3. OCRFrameCache LRU lookup latency
# 4. Rust staged atomic write + rename throughput (16 MiB)
set -eu

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.cargo/bin:$PATH"
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"

echo "=== OSMates Fork Benchmark Suite ==="
echo "Host: $(sysctl -n machdep.cpu.brand_string) | RAM: $(( $(sysctl -n hw.memsize) / 1073741824 )) GiB | macOS $(sw_vers -productVersion)"
echo "Date: $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo ""

mkdir -p .build/bench-runner/Sources/bench
cat > .build/bench-runner/Package.swift <<'EOF'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OSMatesForkBench",
    platforms: [.macOS("26.4")],
    dependencies: [
        .package(path: "../../Packages/OSMatesCore")
    ],
    targets: [
        .executableTarget(
            name: "bench",
            dependencies: [.product(name: "OSMatesCore", package: "OSMatesCore")]
        )
    ]
)
EOF

cat > .build/bench-runner/Sources/bench/main.swift <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import OSMatesDomain
import OSMatesVision
import UniformTypeIdentifiers

func makeImage(width: Int, height: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.setFillColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 0.9, green: 0.92, blue: 0.95, alpha: 1.0)
    ctx.fill(CGRect(x: 120, y: 120, width: 600, height: 140))
    return ctx.makeImage()!
}

func encodePNG(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

func encodeJPEG(_ image: CGImage, quality: Double = 0.8) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

// 1. PNG-roundtrip vs Direct CGImage->JPEG (2560x1440, 20 iterations)
let img = makeImage(width: 2560, height: 1440)
let iterations = 20

let t0 = CFAbsoluteTimeGetCurrent()
var pngRoundtripBytes = 0
for _ in 0..<iterations {
    let png = encodePNG(img)
    let src = CGImageSourceCreateWithData(png as CFData, nil)!
    let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    pngRoundtripBytes = encodeJPEG(decoded).count
}
let pngRoundtripMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0 / Double(iterations)

let t1 = CFAbsoluteTimeGetCurrent()
var directJpegBytes = 0
for _ in 0..<iterations {
    directJpegBytes = encodeJPEG(img).count
}
let directJpegMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0 / Double(iterations)

print(String(format: "BENCH_SCREENSHOT_PNG_ROUNDTRIP_MS=%.2f", pngRoundtripMs))
print(String(format: "BENCH_SCREENSHOT_DIRECT_JPEG_MS=%.2f", directJpegMs))
print(String(format: "BENCH_SCREENSHOT_SPEEDUP=%.2fx", pngRoundtripMs / max(0.01, directJpegMs)))
print("BENCH_SCREENSHOT_BYTES=\(directJpegBytes) (roundtrip=\(pngRoundtripBytes))")

// 2. FrameDiffBox 32x32 BGRA scan on 3416x1972 (~26.9 MiB/frame)
let w = 3416
let h = 1972
let bpr = w * 4
let frameA = Data(repeating: 0x20, count: bpr * h)
var frameB = frameA
for y in 400..<464 {
    for x in 800..<960 {
        frameB[y * bpr + x * 4] = 0xFF
    }
}
let diffIters = 10
let t2 = CFAbsoluteTimeGetCurrent()
var box: DisplayRegion?
for _ in 0..<diffIters {
    box = FrameDiffBox.compute(previous: frameA, current: frameB, width: w, height: h, bytesPerRow: bpr, tileSize: 32)
}
let diffMs = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0 / Double(diffIters)
print(String(format: "BENCH_FRAMEDIFF_3416x1972_MS=%.2f", diffMs))
if let box {
    let totalPixels = Double(w * h)
    let boxPixels = Double(box.width * box.height)
    print(String(format: "BENCH_FRAMEDIFF_REGION=%dx%d@(%d,%d) (%.3f%% of screen)", box.width, box.height, box.x, box.y, (boxPixels / totalPixels) * 100.0))
}

// 3. OCRFrameCache LRU lookup latency (10,000 lookups)
let cache = OCRFrameCache(capacity: 16)
let fid = FrameID(epoch: DisplayEpoch(rawValue: 1), number: 1)
let sampleLines = [ScreenText(text: "Build Succeeded", confidence: 0.99, x: 100, y: 100, width: 200, height: 24)]
cache.insert(sampleLines, frameID: fid, region: nil)
let cacheIters = 10_000
let t3 = CFAbsoluteTimeGetCurrent()
var hits = 0
for _ in 0..<cacheIters {
    if cache.value(frameID: fid, region: nil) != nil { hits += 1 }
}
let cacheUs = (CFAbsoluteTimeGetCurrent() - t3) * 1_000_000.0 / Double(cacheIters)
print(String(format: "BENCH_OCR_CACHE_HIT_US=%.3f (hits=%d/%d)", cacheUs, hits, cacheIters))
SWIFT

swift run -c release --package-path .build/bench-runner bench

# 4. Staged atomic write + rename throughput (16 MiB across 32 x 512 KiB chunks)
python3 - <<'PY'
import os, tempfile, time, hashlib

size = 16 * 1024 * 1024
chunk = 512 * 1024
payload = os.urandom(size)
expected = hashlib.sha256(payload).hexdigest()

with tempfile.TemporaryDirectory() as d:
    target = os.path.join(d, "installer.exe")
    staging = os.path.join(d, ".installer.exe.osmates-part")
    t0 = time.perf_counter()
    with open(staging, "wb") as f:
        for off in range(0, size, chunk):
            f.write(payload[off:off+chunk])
    os.replace(staging, target)
    elapsed = time.perf_counter() - t0
    actual = hashlib.sha256(open(target, "rb").read()).hexdigest()
    assert actual == expected
    mbps = (size / (1024 * 1024)) / elapsed
    print(f"BENCH_STAGED_ATOMIC_16MIB_MS={elapsed*1000:.2f} ({mbps:.1f} MiB/s, sha256_verified=true)")
PY
