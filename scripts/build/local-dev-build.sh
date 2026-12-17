#!/bin/sh
# Builds the local ad-hoc signed fork of GonVM:
#   sh scripts/build/local-dev-build.sh               # Full Xcode app build + inside-out ad-hoc signing
#   sh scripts/build/local-dev-build.sh --bundle-app  # Pure-SwiftPM Release GonVM.app bundler (no xcodebuild)
#   sh scripts/build/local-dev-build.sh --headless-cli # Headless SwiftPM CLI + 3-platform Rust guest agents (no xcodebuild)
set -eu

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.cargo/bin:$PATH"
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"

MODE="${1:-full}"
CONFIGURATION="${CONFIGURATION:-Debug}"
DERIVED_DATA="${DERIVED_DATA:-.build/xcode-local}"
APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/OSMates.app"

if [ ! -d Packages/OSMatesKit/Frameworks/CLibTPMS.xcframework ]; then
    make libtpms
fi
if [ ! -d Packages/OSMatesKit/Frameworks/CVirgl.xcframework ] || \
   [ ! -d Packages/OSMatesKit/Frameworks/libdxmt-native.xcframework ]; then
    sh scripts/build/bootstrap-local-frameworks.sh
fi

sign_bin() {
    codesign --force --sign - --timestamp=none "$@"
}

plist_set() {
    plist="$1"
    key="$2"
    type="$3"
    val="$4"
    plutil -replace "$key" "-$type" "$val" "$plist"
}

if [ "$MODE" = "--bundle-app" ]; then
    # Use a clean ASCII path when the workspace path has spaces or non-ASCII characters.
    case "$root" in
        *[!A-Za-z0-9._/-]*)
            ln -sfn "$root" /tmp/osmates-ws
            WS_ROOT="/tmp/osmates-ws"
            ;;
        *)
            WS_ROOT="$root"
            ;;
    esac
    cd "$WS_ROOT"

    VERSION=$(sed -n 's/^MARKETING_VERSION *= *//p' Configs/Shared.xcconfig | head -n 1)
    COPYRIGHT=$(sed -n 's/^OSMATES_COPYRIGHT *= *//p' Configs/Shared.xcconfig | head -n 1)
    [ -n "$VERSION" ] || VERSION="0.6.0"
    [ -n "$COPYRIGHT" ] || COPYRIGHT="Copyright © 2026 Nguyen Thoai (GonHunterNgh). Released under the MIT License."

    echo "local-dev-build: ensuring Sparkle 2.10.1 xcframework..."
    SPARKLE_CACHE="$WS_ROOT/.build/sparkle"
    if [ ! -d "$SPARKLE_CACHE/Sparkle.xcframework" ]; then
        mkdir -p "$SPARKLE_CACHE"
        curl -fsSL -L \
            "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip" \
            -o "$SPARKLE_CACHE/Sparkle.zip"
        ditto -xk "$SPARKLE_CACHE/Sparkle.zip" "$SPARKLE_CACHE"
        rm -f "$SPARKLE_CACHE/Sparkle.zip"
    fi
    if [ ! -d "$SPARKLE_CACHE/Sparkle.xcframework" ]; then
        echo "error: Sparkle.xcframework missing after extraction in $SPARKLE_CACHE" >&2
        exit 1
    fi

    echo "local-dev-build: building 3-platform Rust guest agents..."
    bash "$WS_ROOT/scripts/build/build-guest-agent.sh" "$WS_ROOT/.build/agent"

    write_if_changed() {
        dest="$1"
        tmp="$dest.tmp.$$"
        cat > "$tmp"
        if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then
            rm -f "$tmp"
        else
            mv "$tmp" "$dest"
        fi
    }

    BUILDER="$WS_ROOT/.build/app-builder"
    mkdir -p "$BUILDER/Sources"
    for pair in \
        "OSMates:OSMatesMain" \
        "OSMatesWorker:OSMatesWorker" \
        "OSMatesDaemon:OSMatesDaemon" \
        "OSMatesCLI:OSMatesCLI" \
        "OSMatesRemoteHelper:OSMatesRemoteHelper" \
        "OSMatesAppLauncher:OSMatesAppLauncher"; do
        src_name="${pair%%:*}"
        dst_name="${pair##*:}"
        dst_link="$BUILDER/Sources/$dst_name"
        src_path="$WS_ROOT/$src_name"
        if [ ! -L "$dst_link" ] || [ "$(readlink "$dst_link")" != "$src_path" ]; then
            ln -sfn "$src_path" "$dst_link"
        fi
    done

    write_if_changed "$BUILDER/osmatesd-Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.osmates.OSMates.Daemon</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
</dict>
</plist>
EOF

    write_if_changed "$BUILDER/osmates-Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.osmates.OSMates.CLI</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>GonVM connects ssh in your terminal and editor to your machines.</string>
</dict>
</plist>
EOF

    write_if_changed "$BUILDER/osmates-remoted-Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.osmates.OSMates.Remote</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
</dict>
</plist>
EOF

    ARG_PARSER_DEP='.package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")'
    if [ -d "$WS_ROOT/.build/xcode-local/SourcePackages/checkouts/swift-argument-parser" ]; then
        ARG_PARSER_DEP='.package(path: "../xcode-local/SourcePackages/checkouts/swift-argument-parser")'
    fi

    write_if_changed "$BUILDER/Package.swift" <<EOF
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GonVMAppBuilder",
    platforms: [.macOS("26.4")],
    dependencies: [
        .package(path: "../../Packages/OSMatesCore"),
        .package(path: "../../Packages/OSMatesKit"),
        .package(path: "../../Packages/OSMatesEdition"),
        $ARG_PARSER_DEP,
    ],
    targets: [
        .binaryTarget(
            name: "Sparkle",
            path: "../sparkle/Sparkle.xcframework"
        ),
        .executableTarget(
            name: "OSMatesMain",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "OSMatesPresentation", package: "OSMatesKit"),
                .product(name: "OSMatesSBOM", package: "OSMatesKit"),
                .product(name: "OSMatesReports", package: "OSMatesKit"),
                .product(name: "OSMatesInterface", package: "OSMatesKit"),
                .product(name: "OSMatesVideo", package: "OSMatesKit"),
                .product(name: "OSMatesACP", package: "OSMatesKit"),
                .product(name: "OSMatesLanguageModel", package: "OSMatesKit"),
                "Sparkle",
            ],
            exclude: [
                "AppShortcuts.xcstrings",
                "Assets.xcassets",
                "Credits.rtf",
                "Info.plist",
                "Localizable.xcstrings",
                "OSMates.entitlements",
                "OSMatesOfficial.entitlements",
            ],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ]
        ),
        .executableTarget(
            name: "OSMatesWorker",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "OSMatesVirtualization", package: "OSMatesKit"),
                .product(name: "OSMatesGuestAgent", package: "OSMatesKit"),
                .product(name: "OSMatesHypervisor", package: "OSMatesKit"),
                .product(name: "OSMatesFUSE", package: "OSMatesKit"),
                .product(name: "OSMatesPresentation", package: "OSMatesKit"),
                .product(name: "OSMatesAudio", package: "OSMatesKit"),
                .product(name: "OSMatesVideo", package: "OSMatesKit"),
                .product(name: "OSMatesEgress", package: "OSMatesKit"),
                .product(name: "OSMatesInterface", package: "OSMatesKit"),
                .product(name: "OSMatesVirgl", package: "OSMatesKit"),
                .product(name: "OSMatesAccessories", package: "OSMatesKit"),
                .product(name: "OSMatesSecurityKey", package: "OSMatesKit"),
                .product(name: "OSMatesSeamlessHost", package: "OSMatesKit"),
                .product(name: "OSMatesSeamlessWire", package: "OSMatesKit"),
            ],
            exclude: [
                "Info.plist",
                "Localizable.xcstrings",
                "OSMatesWorker.entitlements",
                "OSMatesWorkerLocal.entitlements",
            ],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ]
        ),
        .executableTarget(
            name: "OSMatesDaemon",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "OSMatesImages", package: "OSMatesKit"),
                .product(name: "OSMatesLaunchers", package: "OSMatesKit"),
                .product(name: "OSMatesCredentialProxy", package: "OSMatesKit"),
                .product(name: "OSMatesEdition", package: "OSMatesEdition"),
            ],
            exclude: [
                "OSMatesDaemon.entitlements",
                "com.osmates.OSMates.Daemon.plist",
                "com.osmates.OSMates.Login.plist",
            ],
            swiftSettings: [
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "$BUILDER/osmatesd-Info.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "OSMatesCLI",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            exclude: ["OSMatesCLI.entitlements"],
            swiftSettings: [
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "$BUILDER/osmates-Info.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "OSMatesRemoteHelper",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "OSMatesRemote", package: "OSMatesKit"),
            ],
            exclude: [
                "OSMatesRemoteHelper.entitlements",
                "com.osmates.OSMates.Remote.plist",
            ],
            swiftSettings: [
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "$BUILDER/osmates-remoted-Info.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "OSMatesAppLauncher",
            dependencies: [
                .product(name: "OSMatesSeamlessHost", package: "OSMatesKit"),
                .product(name: "OSMatesSeamlessWire", package: "OSMatesKit"),
            ],
            exclude: [
                "Info.plist",
                "Localizable.xcstrings",
                "OSMatesAppLauncher.entitlements",
            ],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ]
        ),
    ]
)
EOF

    JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
    echo "local-dev-build: compiling all 6 Release targets via SwiftPM ($JOBS parallel threads, -DOSMATES_LOCAL_ADHOC)..."
    swift build -c release -j "$JOBS" --package-path "$BUILDER" -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$JOBS"
    BIN=$(swift build -c release -j "$JOBS" --package-path "$BUILDER" -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$JOBS" --show-bin-path)

    ICON_PNG="$WS_ROOT/.build/gonvm-1024.png"
    ICONSET="$WS_ROOT/.build/GonVM.iconset"
    ICNS="$WS_ROOT/.build/GonVM.icns"
    if [ ! -s "$ICNS" ] || [ "$WS_ROOT/.github/images/gonvm-icon.svg" -nt "$ICNS" ]; then
        echo "local-dev-build: generating GonVM.icns from .github/images/gonvm-icon.svg..."
        rm -rf "$ICONSET" "$ICON_PNG" "$ICNS"
        mkdir -p "$ICONSET"
        swift - "$WS_ROOT/.github/images/gonvm-icon.svg" "$ICON_PNG" <<'SWIFT_EOF'
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3, let image = NSImage(contentsOfFile: args[1]) else {
    fputs("error: failed to load SVG icon\n", stderr)
    exit(1)
}
let size = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("error: failed to allocate bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()
image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .sourceOver, fraction: 1.0)
NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("error: failed to encode PNG\n", stderr)
    exit(1)
}
try png.write(to: URL(fileURLWithPath: args[2]))
SWIFT_EOF
        sips -z 16 16     "$ICON_PNG" --out "$ICONSET/icon_16x16.png" >/dev/null
        sips -z 32 32     "$ICON_PNG" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
        sips -z 32 32     "$ICON_PNG" --out "$ICONSET/icon_32x32.png" >/dev/null
        sips -z 64 64     "$ICON_PNG" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
        sips -z 128 128   "$ICON_PNG" --out "$ICONSET/icon_128x128.png" >/dev/null
        sips -z 256 256   "$ICON_PNG" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
        sips -z 256 256   "$ICON_PNG" --out "$ICONSET/icon_256x256.png" >/dev/null
        sips -z 512 512   "$ICON_PNG" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
        sips -z 512 512   "$ICON_PNG" --out "$ICONSET/icon_512x512.png" >/dev/null
        cp "$ICON_PNG"    "$ICONSET/icon_512x512@2x.png"
        iconutil -c icns -o "$ICNS" "$ICONSET"
    fi

    echo "local-dev-build: assembling .build/GON VM.app..."
    BUNDLE="$WS_ROOT/.build/GON VM.app"
    WORKER="$BUNDLE/Contents/Helpers/OSMatesWorker.app"
    LAUNCHER="$BUNDLE/Contents/Helpers/OSMates App.app"
    rm -rf "$BUNDLE" "$WS_ROOT/.build/GonVM.app"
    mkdir -p \
        "$BUNDLE/Contents/MacOS" \
        "$BUNDLE/Contents/Frameworks" \
        "$BUNDLE/Contents/Helpers" \
        "$BUNDLE/Contents/Library/LaunchAgents" \
        "$BUNDLE/Contents/Resources" \
        "$WORKER/Contents/MacOS" \
        "$WORKER/Contents/Frameworks" \
        "$WORKER/Contents/Helpers" \
        "$WORKER/Contents/Resources/vulkan/icd.d" \
        "$LAUNCHER/Contents/MacOS" \
        "$LAUNCHER/Contents/Resources"

    printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"
    printf 'APPL????' > "$WORKER/Contents/PkgInfo"
    printf 'APPL????' > "$LAUNCHER/Contents/PkgInfo"

    # Executables
    cp "$BIN/OSMatesMain" "$BUNDLE/Contents/MacOS/OSMates"
    cp "$BIN/OSMatesWorker" "$WORKER/Contents/MacOS/OSMatesWorker"
    cp "$BIN/OSMatesAppLauncher" "$LAUNCHER/Contents/MacOS/OSMates App"
    cp "$BIN/OSMatesDaemon" "$BUNDLE/Contents/Helpers/osmatesd"
    cp "$BIN/OSMatesCLI" "$BUNDLE/Contents/Helpers/osmates"
    cp "$BIN/OSMatesRemoteHelper" "$BUNDLE/Contents/Helpers/osmates-remoted"

    # Frameworks and Worker GPU/Vulkan runtime libraries
    cp "$BIN/libOSMatesCore.dylib" "$BUNDLE/Contents/Frameworks/libOSMatesCore.dylib"
    SPARKLE_SRC=$(find "$SPARKLE_CACHE/Sparkle.xcframework" -name Sparkle.framework -type d 2>/dev/null | head -n 1 || true)
    if [ -z "$SPARKLE_SRC" ] && [ -d /Applications/OSMates.app/Contents/Frameworks/Sparkle.framework ]; then
        SPARKLE_SRC="/Applications/OSMates.app/Contents/Frameworks/Sparkle.framework"
    fi
    if [ -z "$SPARKLE_SRC" ] || [ ! -d "$SPARKLE_SRC" ]; then
        echo "error: Sparkle.framework not found after swift build" >&2
        exit 1
    fi
    SPARKLE_FW="$BUNDLE/Contents/Frameworks/Sparkle.framework"
    ditto "$SPARKLE_SRC" "$SPARKLE_FW"
    rm -rf \
        "$SPARKLE_FW/Headers" "$SPARKLE_FW/PrivateHeaders" "$SPARKLE_FW/Modules" \
        "$SPARKLE_FW/Versions/B/Headers" "$SPARKLE_FW/Versions/B/PrivateHeaders" "$SPARKLE_FW/Versions/B/Modules" \
        "$SPARKLE_FW/Versions/Current/Headers" "$SPARKLE_FW/Versions/Current/PrivateHeaders" "$SPARKLE_FW/Versions/Current/Modules"
    cp Packages/OSMatesKit/Frameworks/libEGL.xcframework/macos-arm64/libEGL.dylib "$WORKER/Contents/Frameworks/"
    cp Packages/OSMatesKit/Frameworks/libGLESv2.xcframework/macos-arm64/libGLESv2.dylib "$WORKER/Contents/Frameworks/"
    cp Packages/OSMatesKit/Frameworks/libdxmt-native.xcframework/macos-arm64/libdxmt-native.dylib "$WORKER/Contents/Frameworks/"
    cp Packages/OSMatesKit/Frameworks/libvulkan.xcframework/macos-arm64/libvulkan.1.dylib "$WORKER/Contents/Frameworks/"
    cp Packages/OSMatesKit/Frameworks/libvulkan_kosmickrisp.xcframework/macos-arm64/libvulkan_kosmickrisp.dylib "$WORKER/Contents/Frameworks/"
    cp Packages/OSMatesKit/Frameworks/RenderServer/virgl_render_server "$WORKER/Contents/Helpers/virgl_render_server"
    cp Packages/OSMatesKit/Frameworks/RenderServer/kosmickrisp_icd.json "$WORKER/Contents/Resources/vulkan/icd.d/kosmickrisp_icd.json"

    # Configure @rpath so every executable locates libOSMatesCore.dylib and embedded frameworks
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE/Contents/MacOS/OSMates" 2>/dev/null || true
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE/Contents/Helpers/osmatesd" 2>/dev/null || true
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE/Contents/Helpers/osmates" 2>/dev/null || true
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE/Contents/Helpers/osmates-remoted" 2>/dev/null || true
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$WORKER/Contents/MacOS/OSMatesWorker" 2>/dev/null || true
    install_name_tool -add_rpath "@executable_path/../../../../Frameworks" "$WORKER/Contents/MacOS/OSMatesWorker" 2>/dev/null || true

    # Strip local/debug symbols from Release binaries to reduce footprint and load time
    for bin in \
        "$BUNDLE/Contents/MacOS/OSMates" \
        "$WORKER/Contents/MacOS/OSMatesWorker" \
        "$LAUNCHER/Contents/MacOS/OSMates App" \
        "$BUNDLE/Contents/Helpers/osmatesd" \
        "$BUNDLE/Contents/Helpers/osmates" \
        "$BUNDLE/Contents/Helpers/osmates-remoted" \
        "$BUNDLE/Contents/Frameworks/libOSMatesCore.dylib"; do
        xcrun strip -x "$bin"
    done

    # LaunchAgents
    cp OSMatesDaemon/com.osmates.OSMates.Daemon.plist "$BUNDLE/Contents/Library/LaunchAgents/"
    cp OSMatesDaemon/com.osmates.OSMates.Login.plist "$BUNDLE/Contents/Library/LaunchAgents/"
    cp OSMatesRemoteHelper/com.osmates.OSMates.Remote.plist "$BUNDLE/Contents/Library/LaunchAgents/"

    # Icons, Credits, Guest Agents, Assets, Drivers, Acknowledgments
    cp "$ICNS" "$BUNDLE/Contents/Resources/GonVM.icns"
    cp "$ICNS" "$WORKER/Contents/Resources/GonVM.icns"
    cp OSMates/Credits.rtf "$BUNDLE/Contents/Resources/Credits.rtf"
    cp "$WS_ROOT/.build/agent/GuestAgents.json" "$BUNDLE/Contents/Resources/"
    cp "$WS_ROOT/.build/agent/osmates-agent-linux-arm64" "$BUNDLE/Contents/Resources/"
    cp "$WS_ROOT/.build/agent/osmates-agent-windows-arm64.exe" "$BUNDLE/Contents/Resources/"
    ditto "$WS_ROOT/.build/agent/MacGuestTools" "$BUNDLE/Contents/Resources/MacGuestTools"

    if [ -f /Applications/OSMates.app/Contents/Resources/Assets.car ]; then
        cp /Applications/OSMates.app/Contents/Resources/Assets.car "$BUNDLE/Contents/Resources/Assets.car"
        cp /Applications/OSMates.app/Contents/Resources/Assets.car "$WORKER/Contents/Resources/Assets.car"
    fi
    if [ -d /Applications/OSMates.app/Contents/Resources/WindowsDrivers ]; then
        ditto /Applications/OSMates.app/Contents/Resources/WindowsDrivers "$BUNDLE/Contents/Resources/WindowsDrivers"
    fi
    if [ -d /Applications/OSMates.app/Contents/Resources/Acknowledgments ]; then
        ditto /Applications/OSMates.app/Contents/Resources/Acknowledgments "$BUNDLE/Contents/Resources/Acknowledgments"
    fi

    # Bundle OSMatesKit_OSMatesInterface.bundle for Bundle.module in app and worker
    if [ -d "$BIN/OSMatesKit_OSMatesInterface.bundle" ]; then
        ditto "$BIN/OSMatesKit_OSMatesInterface.bundle" "$BUNDLE/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"
        ditto "$BIN/OSMatesKit_OSMatesInterface.bundle" "$WORKER/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"
    else
        IFACE_BUNDLE="$WS_ROOT/.build/OSMatesKit_OSMatesInterface.bundle"
        rm -rf "$IFACE_BUNDLE"
        mkdir -p "$IFACE_BUNDLE/Contents/Resources"
        cat > "$IFACE_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleIdentifier</key>
    <string>com.osmates.OSMatesKit.OSMatesInterface</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>OSMatesKit_OSMatesInterface</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
</dict>
</plist>
EOF
        xcrun xcstringstool compile \
            Packages/OSMatesKit/Sources/OSMatesInterface/Resources/Localizable.xcstrings \
            --output-directory "$IFACE_BUNDLE/Contents/Resources"
        ditto "$IFACE_BUNDLE" "$BUNDLE/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"
        ditto "$IFACE_BUNDLE" "$WORKER/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"
    fi

    # Compile app/worker/launcher String Catalogs
    xcrun xcstringstool compile OSMates/Localizable.xcstrings --output-directory "$BUNDLE/Contents/Resources"
    xcrun xcstringstool compile OSMates/AppShortcuts.xcstrings --output-directory "$BUNDLE/Contents/Resources"
    xcrun xcstringstool compile OSMatesWorker/Localizable.xcstrings --output-directory "$WORKER/Contents/Resources"
    xcrun xcstringstool compile OSMatesAppLauncher/Localizable.xcstrings --output-directory "$LAUNCHER/Contents/Resources"

    # Main App Info.plist (GON VM branding, no CFBundleIconName so GonVM.icns wins, Sparkle disabled)
    cp OSMates/Info.plist "$BUNDLE/Contents/Info.plist"
    MAIN_PLIST="$BUNDLE/Contents/Info.plist"
    plist_set "$MAIN_PLIST" CFBundleDevelopmentRegion string en
    plist_set "$MAIN_PLIST" CFBundleDisplayName string "GON VM"
    plist_set "$MAIN_PLIST" CFBundleName string "GON VM"
    plist_set "$MAIN_PLIST" CFBundleExecutable string OSMates
    plist_set "$MAIN_PLIST" CFBundleIdentifier string com.osmates.OSMates
    plist_set "$MAIN_PLIST" CFBundleInfoDictionaryVersion string 6.0
    plist_set "$MAIN_PLIST" CFBundlePackageType string APPL
    plist_set "$MAIN_PLIST" CFBundleShortVersionString string "$VERSION"
    plist_set "$MAIN_PLIST" CFBundleVersion string "$VERSION"
    plist_set "$MAIN_PLIST" CFBundleIconFile string GonVM
    /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$MAIN_PLIST" >/dev/null 2>&1 || true
    plist_set "$MAIN_PLIST" LSApplicationCategoryType string public.app-category.developer-tools
    plist_set "$MAIN_PLIST" LSMinimumSystemVersion string 26.4
    plist_set "$MAIN_PLIST" NSHumanReadableCopyright string "$COPYRIGHT"
    plist_set "$MAIN_PLIST" NSLocalNetworkUsageDescription string "GON VM connects ssh in your terminal and editor to your machines, and connects to the Macs you pair with this one."
    plist_set "$MAIN_PLIST" NSRemovableVolumesUsageDescription string "GON VM reads and writes the machines and downloaded images you keep on this drive."
    plist_set "$MAIN_PLIST" SUEnableAutomaticChecks bool false
    plist_set "$MAIN_PLIST" SUFeedURL string ""
    plist_set "$MAIN_PLIST" SUPublicEDKey string ""
    plist_set "$MAIN_PLIST" OSMatesReleaseChannel string ""
    plist_set "$MAIN_PLIST" OSMatesReleaseDate string ""
    plist_set "$MAIN_PLIST" OSMatesReportsURL string ""
    sh "$WS_ROOT/scripts/build/engine-revision.sh" --write "$MAIN_PLIST" "$WS_ROOT"

    # Worker Info.plist
    cp OSMatesWorker/Info.plist "$WORKER/Contents/Info.plist"
    WORKER_PLIST="$WORKER/Contents/Info.plist"
    plist_set "$WORKER_PLIST" CFBundleDevelopmentRegion string en
    plist_set "$WORKER_PLIST" CFBundleDisplayName string "GON VM"
    plist_set "$WORKER_PLIST" CFBundleName string OSMatesWorker
    plist_set "$WORKER_PLIST" CFBundleExecutable string OSMatesWorker
    plist_set "$WORKER_PLIST" CFBundleIdentifier string com.osmates.OSMates.Worker
    plist_set "$WORKER_PLIST" CFBundleInfoDictionaryVersion string 6.0
    plist_set "$WORKER_PLIST" CFBundlePackageType string APPL
    plist_set "$WORKER_PLIST" CFBundleShortVersionString string "$VERSION"
    plist_set "$WORKER_PLIST" CFBundleVersion string "$VERSION"
    plist_set "$WORKER_PLIST" CFBundleIconFile string GonVM
    /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$WORKER_PLIST" >/dev/null 2>&1 || true
    plist_set "$WORKER_PLIST" LSMinimumSystemVersion string 26.4
    plist_set "$WORKER_PLIST" LSUIElement bool true
    plist_set "$WORKER_PLIST" NSPrincipalClass string NSApplication
    plist_set "$WORKER_PLIST" NSHumanReadableCopyright string "$COPYRIGHT"
    plist_set "$WORKER_PLIST" NSCameraUsageDescription string "A machine sees your Mac’s camera only when you turn its camera on."
    plist_set "$WORKER_PLIST" NSMicrophoneUsageDescription string "A machine records from your Mac’s microphone only when you turn its microphone on."
    plist_set "$WORKER_PLIST" NSNetworkVolumesUsageDescription string "GON VM reads the disc images and shared folders you keep on this network volume."
    plist_set "$WORKER_PLIST" NSRemovableVolumesUsageDescription string "GON VM runs the machines and reads the disc images and shared folders you keep on this drive."
    plist_set "$WORKER_PLIST" OSMatesReleaseChannel string ""

    # App Launcher Info.plist (empty OSMatesTeam so ad-hoc seamless launchers work)
    cp OSMatesAppLauncher/Info.plist "$LAUNCHER/Contents/Info.plist"
    LAUNCHER_PLIST="$LAUNCHER/Contents/Info.plist"
    plist_set "$LAUNCHER_PLIST" CFBundleDevelopmentRegion string en
    plist_set "$LAUNCHER_PLIST" CFBundleDisplayName string "GON VM App"
    plist_set "$LAUNCHER_PLIST" CFBundleName string "OSMates App"
    plist_set "$LAUNCHER_PLIST" CFBundleExecutable string "OSMates App"
    plist_set "$LAUNCHER_PLIST" CFBundleIdentifier string com.osmates.OSMates.App
    plist_set "$LAUNCHER_PLIST" CFBundleInfoDictionaryVersion string 6.0
    plist_set "$LAUNCHER_PLIST" CFBundlePackageType string APPL
    plist_set "$LAUNCHER_PLIST" CFBundleShortVersionString string "$VERSION"
    plist_set "$LAUNCHER_PLIST" CFBundleVersion string "$VERSION"
    plist_set "$LAUNCHER_PLIST" LSMinimumSystemVersion string 26.4
    plist_set "$LAUNCHER_PLIST" NSPrincipalClass string NSApplication
    plist_set "$LAUNCHER_PLIST" NSHumanReadableCopyright string "$COPYRIGHT"
    plist_set "$LAUNCHER_PLIST" OSMatesTeam string ""

    # Strip any provisioning profiles or AppleDouble files before signing
    find "$BUNDLE" -name 'embedded.provisionprofile' -delete
    find "$BUNDLE" -name '._*' -delete
    xattr -cr "$BUNDLE" 2>/dev/null || true

    echo "local-dev-build: ad-hoc signing GON VM.app inside-out..."
    sign_bin "$BUNDLE/Contents/Frameworks/libOSMatesCore.dylib"

    SPARKLE_FW="$BUNDLE/Contents/Frameworks/Sparkle.framework"
    for xpc in "$SPARKLE_FW"/Versions/B/XPCServices/*.xpc; do
        [ -e "$xpc" ] && sign_bin "$xpc"
    done
    [ -d "$SPARKLE_FW/Versions/B/Updater.app" ] && sign_bin "$SPARKLE_FW/Versions/B/Updater.app"
    [ -e "$SPARKLE_FW/Versions/B/Autoupdate" ] && sign_bin "$SPARKLE_FW/Versions/B/Autoupdate"
    sign_bin "$SPARKLE_FW"

    for lib in "$WORKER"/Contents/Frameworks/*.dylib; do
        [ -e "$lib" ] && sign_bin "$lib"
    done
    sign_bin "$WORKER/Contents/Helpers/virgl_render_server"
    sign_bin --identifier com.osmates.OSMates.Worker \
        --entitlements OSMatesWorker/OSMatesWorkerLocal.entitlements "$WORKER"

    sign_bin --identifier com.osmates.OSMates.App \
        --entitlements OSMatesAppLauncher/OSMatesAppLauncher.entitlements "$LAUNCHER"

    sign_bin --identifier com.osmates.OSMates.Remote \
        --entitlements OSMatesRemoteHelper/OSMatesRemoteHelper.entitlements "$BUNDLE/Contents/Helpers/osmates-remoted"
    sign_bin --identifier com.osmates.OSMates.CLI \
        --entitlements OSMatesCLI/OSMatesCLI.entitlements "$BUNDLE/Contents/Helpers/osmates"
    sign_bin --identifier com.osmates.OSMates.Daemon \
        --entitlements OSMatesDaemon/OSMatesDaemon.entitlements "$BUNDLE/Contents/Helpers/osmatesd"

    sign_bin --identifier com.osmates.OSMates \
        --entitlements OSMates/OSMates.entitlements "$BUNDLE"

    codesign --verify --deep --strict --verbose=2 "$BUNDLE"
    ln -sfn "GON VM.app" "$WS_ROOT/.build/GonVM.app"
    echo "local-dev-build: built and ad-hoc signed $BUNDLE"
    exit 0
fi

if [ "$MODE" = "--headless-cli" ]; then
    bash scripts/build/build-guest-agent.sh .build/agent
    mkdir -p .build/cli-runner/Sources
    ln -sfn "$root/OSMatesCLI" .build/cli-runner/Sources/osmates
    VERSION=$(sed -n 's/^MARKETING_VERSION *= *//p' Configs/Shared.xcconfig | head -n 1)
    cat > .build/cli-runner/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.osmates.OSMates.CLI</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
</dict>
</plist>
EOF
    ARG_PARSER_DEP='.package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")'
    if [ -d .build/xcode-local/SourcePackages/checkouts/swift-argument-parser ]; then
        ARG_PARSER_DEP='.package(path: "../xcode-local/SourcePackages/checkouts/swift-argument-parser")'
    fi
    cat > .build/cli-runner/Package.swift <<EOF
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OSMatesCLIRunner",
    platforms: [.macOS("26.4")],
    dependencies: [
        .package(path: "../../Packages/OSMatesCore"),
        $ARG_PARSER_DEP,
    ],
    targets: [
        .executableTarget(
            name: "OSMatesCLI",
            dependencies: [
                .product(name: "OSMatesCore", package: "OSMatesCore"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            exclude: ["OSMatesCLI.entitlements"],
            swiftSettings: [.define("OSMATES_LOCAL_ADHOC")],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "$root/.build/cli-runner/Info.plist",
                ])
            ]
        )
    ]
)
EOF
    swift build --package-path .build/cli-runner
    BIN=$(swift build --package-path .build/cli-runner --show-bin-path)
    CLI_APP=".build/cli-runner/OSMates.app"
    rm -rf "$CLI_APP"
    mkdir -p "$CLI_APP/Contents/Helpers" "$CLI_APP/Contents/Frameworks" "$CLI_APP/Contents/MacOS"
    cp .build/cli-runner/Info.plist "$CLI_APP/Contents/Info.plist"
    cp "$BIN/osmates" "$CLI_APP/Contents/Helpers/osmates"
    cp "$BIN/libOSMatesCore.dylib" "$CLI_APP/Contents/Frameworks/libOSMatesCore.dylib"
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$CLI_APP/Contents/Helpers/osmates" 2>/dev/null || true
    codesign --force --sign - --timestamp=none "$CLI_APP/Contents/Frameworks/libOSMatesCore.dylib"
    codesign --force --sign - --timestamp=none --identifier com.osmates.OSMates.CLI \
        --entitlements OSMatesCLI/OSMatesCLI.entitlements "$CLI_APP/Contents/Helpers/osmates"
    echo "local-dev-build: headless CLI built at $CLI_APP/Contents/Helpers/osmates"
    exit 0
fi

xcodebuild -project OSMates.xcodeproj -scheme OSMates -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" -destination "platform=macOS,arch=arm64" \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    -xcconfig Configs/LocalFork.xcconfig \
    CODE_SIGNING_ALLOWED=NO \
    EXCLUDED_ARCHS="x86_64 arm64e.x1" build

# Sync localized strings before sealing bundles so codesign --verify --deep --strict stays valid.
scripts/build/sync-strings.sh "$DERIVED_DATA" "$CONFIGURATION"

for fw in "$APP"/Contents/Frameworks/*.framework; do
    [ -e "$fw" ] && sign_bin "$fw"
done

WORKER="$APP/Contents/Helpers/OSMatesWorker.app"
if [ -d "$WORKER" ]; then
    for lib in "$WORKER"/Contents/Frameworks/*.dylib; do
        [ -e "$lib" ] && sign_bin "$lib"
    done
    [ -e "$WORKER/Contents/Helpers/virgl_render_server" ] && \
        sign_bin "$WORKER/Contents/Helpers/virgl_render_server"
    sign_bin --identifier com.osmates.OSMates.Worker \
        --entitlements OSMatesWorker/OSMatesWorkerLocal.entitlements "$WORKER"
fi

[ -d "$APP/Contents/Helpers/OSMates App.app" ] && \
    sign_bin --entitlements OSMatesAppLauncher/OSMatesAppLauncher.entitlements "$APP/Contents/Helpers/OSMates App.app"
[ -x "$APP/Contents/Helpers/osmates-remoted" ] && \
    sign_bin --identifier com.osmates.OSMates.Remote \
        --entitlements OSMatesRemoteHelper/OSMatesRemoteHelper.entitlements "$APP/Contents/Helpers/osmates-remoted"
[ -x "$APP/Contents/Helpers/osmates" ] && \
    sign_bin --identifier com.osmates.OSMates.CLI \
        --entitlements OSMatesCLI/OSMatesCLI.entitlements "$APP/Contents/Helpers/osmates"
[ -x "$APP/Contents/Helpers/osmatesd" ] && \
    sign_bin --identifier com.osmates.OSMates.Daemon \
        --entitlements OSMatesDaemon/OSMatesDaemon.entitlements "$APP/Contents/Helpers/osmatesd"

sign_bin --identifier com.osmates.OSMates --entitlements OSMates/OSMates.entitlements "$APP"

GONVM_APP="$(dirname "$APP")/GonVM.app"
ln -sfn OSMates.app "$GONVM_APP"
echo "local-dev-build: built and ad-hoc signed $APP (linked as $GONVM_APP)"
