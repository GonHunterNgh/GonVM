#!/bin/sh
# Builds the local ad-hoc signed fork of OSMates.app with virtualization + hypervisor entitlements
# (without requiring team D7HJ5TFYCU or USB provisioning profile).
set -eu

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.cargo/bin:$PATH"
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"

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

xcodebuild -project OSMates.xcodeproj -scheme OSMates -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA" -destination "platform=macOS,arch=arm64" \
    -onlyUsePackageVersionsFromResolvedFile \
    -xcconfig Configs/LocalFork.xcconfig \
    CODE_SIGN_ALLOWED=YES CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" CODE_SIGN_STYLE=Manual \
    EXCLUDED_ARCHS="x86_64 arm64e.x1" -quiet build

# Re-sign worker with local ad-hoc virtualization + hypervisor entitlements (no USB profile required).
WORKER="$APP/Contents/Helpers/OSMatesWorker.app"
if [ -d "$WORKER" ]; then
    codesign --force --sign - --entitlements OSMatesWorker/OSMatesWorkerLocal.entitlements "$WORKER"
fi

echo "local-dev-build: built $APP"
