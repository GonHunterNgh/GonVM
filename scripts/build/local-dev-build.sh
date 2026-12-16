#!/bin/sh
# Builds the local ad-hoc signed fork of OSMates:
#   sh scripts/build/local-dev-build.sh               # Full Xcode app build + inside-out ad-hoc signing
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
            name: "osmates",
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

sign_bin() {
    codesign --force --sign - --timestamp=none "$@"
}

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
