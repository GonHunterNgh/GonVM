#!/bin/sh
# Builds the local ad-hoc signed fork of GonVM:
#   sh scripts/build/local-dev-build.sh                                # Full Xcode app build + inside-out ad-hoc signing
#   sh scripts/build/local-dev-build.sh --bundle-app [options]         # Pure-SwiftPM Release GON VM.app bundler (no xcodebuild)
#     --skip-agent    Skip build-guest-agent.sh when .build/agent/GuestAgents.json already exists
#     --worker-only   Rebuild only OSMatesWorker (+ OSMatesCore) and update OSMatesWorker.app in place
#     --install       Stop osmatesd, sync into /Applications/GON VM.app, refresh CLI symlinks, and register daemon
#   sh scripts/build/local-dev-build.sh --headless-cli [--skip-agent]  # Headless SwiftPM CLI + 3-platform Rust guest agents
set -eu

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.cargo/bin:$PATH"
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"

MODE="full"
SKIP_AGENT=0
WORKER_ONLY=0
DO_INSTALL=0

while [ $# -gt 0 ]; do
    case "$1" in
        --bundle-app|--headless-cli)
            MODE="$1"
            ;;
        --skip-agent)
            SKIP_AGENT=1
            ;;
        --worker-only)
            WORKER_ONLY=1
            ;;
        --install)
            DO_INSTALL=1
            ;;
        -h|--help)
            cat <<'USAGE'
Usage:
  sh scripts/build/local-dev-build.sh                               # Full Xcode app build + ad-hoc signing
  sh scripts/build/local-dev-build.sh --bundle-app [options]        # Pure-SwiftPM Release GON VM.app bundler
  sh scripts/build/local-dev-build.sh --headless-cli [--skip-agent] # Headless SwiftPM CLI + guest agents

Options for --bundle-app:
  --skip-agent    Skip build-guest-agent.sh when .build/agent/GuestAgents.json already exists
  --worker-only   Compile only OSMatesWorker (+ OSMatesCore) and update OSMatesWorker.app in place
  --install       Stop osmatesd, sync atomically into /Applications/GON VM.app, verify codesign,
                  refresh ~/.local/bin/{gonvm,osmates}, and run --register-daemon
USAGE
            exit 0
            ;;
        *)
            echo "error: unknown option '$1' (run with --help for usage)" >&2
            exit 64
            ;;
    esac
    shift
done

if [ "$MODE" = "full" ] && [ $((SKIP_AGENT + WORKER_ONLY + DO_INSTALL)) -gt 0 ]; then
    echo "error: --skip-agent, --worker-only, and --install require --bundle-app (or --skip-agent with --headless-cli)" >&2
    exit 64
fi
if [ "$MODE" = "--headless-cli" ] && [ $((WORKER_ONLY + DO_INSTALL)) -gt 0 ]; then
    echo "error: --worker-only and --install require --bundle-app" >&2
    exit 64
fi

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
    _plist="$1"
    _key="$2"
    _type="$3"
    _val="$4"
    plutil -replace "$_key" "-$_type" "$_val" "$_plist"
}

resolve_ws_root() {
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
}

init_parallelism() {
    _ncpu=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
    SWIFT_THREADS="${SWIFT_THREADS:-2}"
    if [ "$SWIFT_THREADS" -gt 4 ]; then
        SWIFT_THREADS=4
    elif [ "$SWIFT_THREADS" -lt 1 ]; then
        SWIFT_THREADS=1
    fi
    _max_jobs=$((20 / SWIFT_THREADS))
    if [ "$_max_jobs" -lt 1 ]; then
        _max_jobs=1
    fi
    if [ -n "${BUILD_JOBS:-}" ]; then
        JOBS="$BUILD_JOBS"
    elif [ "$_ncpu" -gt "$_max_jobs" ]; then
        JOBS="$_max_jobs"
    else
        JOBS="$_ncpu"
    fi
}

write_if_changed() {
    _dest="$1"
    _tmp="$_dest.tmp.$$"
    cat > "$_tmp"
    if [ -f "$_dest" ] && cmp -s "$_tmp" "$_dest"; then
        rm -f "$_tmp"
    else
        mv "$_tmp" "$_dest"
    fi
}

write_if_changed_flag() {
    _dest="$1"
    _tmp="$_dest.tmp.$$"
    cat > "$_tmp"
    if [ -f "$_dest" ] && cmp -s "$_tmp" "$_dest"; then
        rm -f "$_tmp"
        return 1
    else
        mv "$_tmp" "$_dest"
        return 0
    fi
}

stamp_matches() {
    _stamp_file="$1"
    _expected="$2"
    [ -f "$_stamp_file" ] && [ "$(cat "$_stamp_file" 2>/dev/null || true)" = "$_expected" ]
}

copy_if_different() {
    _src="$1"
    _dst="$2"
    if [ ! -f "$_dst" ] || [ "$(stat -f%m:%z "$_src")" != "$(stat -f%m:%z "$_dst")" ]; then
        rm -f "$_dst"
        cp -cp "$_src" "$_dst"
        return 0
    fi
    return 1
}

sync_dir_changed() {
    _src="$1"
    _dst="$2"
    mkdir -p "$_dst"
    _changed=$(rsync -a --delete --itemize-changes "$_src/" "$_dst/")
    if [ -n "$_changed" ]; then
        return 0
    fi
    return 1
}

compile_xcstrings_if_changed() {
    _src="$1"
    _out_dir="$2"
    _stamp="$STAMPS/$3.meta"
    _meta=$(stat -f%m:%z "$_src")
    if ! stamp_matches "$_stamp" "$_meta"; then
        xcrun xcstringstool compile "$_src" --output-directory "$_out_dir"
        printf '%s\n' "$_meta" > "$_stamp"
        return 0
    fi
    return 1
}

swift_build_pkg() {
    _pkg_path="$1"
    _use_resolved="$2"
    shift 2
    if [ "$_use_resolved" -eq 1 ] && [ -f "$_pkg_path/Package.resolved" ]; then
        swift build --only-use-versions-from-resolved-file --package-path "$_pkg_path" "$@"
    else
        swift build --package-path "$_pkg_path" "$@"
    fi
}

compute_agent_inputs_digest() {
    (
        for _p in \
            osmates-agent/Cargo.toml \
            osmates-agent/Cargo.lock \
            osmates-agent/build.rs \
            osmates-agent/.cargo/config.toml \
            scripts/build/build-guest-agent.sh \
            scripts/build/package-mac-agent.sh; do
            [ -f "$_p" ] && printf '%s\n' "$_p"
        done
        for _d in osmates-agent/src osmates-agent/linux osmates-agent/macos osmates-agent/windows \
            ThirdParty Icon/OSMates.icon; do
            [ -d "$_d" ] && find "$_d" -type f ! -name '.*'
        done
    ) | LC_ALL=C sort -u | tr '\n' '\0' | xargs -0 shasum -a 256 | {
        cat
        printf 'env:%s:%s:%s:%s\n' \
            "${OSMATES_AGENT_FEATURES:-}" \
            "${OSMATES_WINDOWS_AGENT:-}" \
            "${EXPANDED_CODE_SIGN_IDENTITY:-}" \
            "${OSMATES_INSTALLER_IDENTITY:-}"
    } | shasum -a 256 | cut -d ' ' -f 1
}

agent_outputs_present() {
    [ -f "$AGENT_DIR/GuestAgents.json" ] && \
    [ -f "$AGENT_DIR/osmates-agent-linux-arm64" ] && \
    [ -f "$AGENT_DIR/osmates-agent-windows-arm64.exe" ] && \
    [ -f "$AGENT_DIR/MacGuestTools/OSMates Agent.pkg" ] && \
    [ -f "$AGENT_DIR/MacGuestTools/osmates-agent" ] && \
    [ -d "$AGENT_DIR/WindowsDrivers" ]
}

ensure_guest_agents() {
    AGENT_DIR="$WS_ROOT/.build/agent"
    AGENT_DIGEST_FILE="$AGENT_DIR/.inputs-digest"
    if [ "$SKIP_AGENT" -eq 1 ] && [ -f "$AGENT_DIR/GuestAgents.json" ]; then
        echo "local-dev-build: skipping guest agent build (--skip-agent and GuestAgents.json present)."
        return 0
    fi
    _agent_digest=$(compute_agent_inputs_digest)
    if agent_outputs_present && stamp_matches "$AGENT_DIGEST_FILE" "$_agent_digest"; then
        echo "local-dev-build: guest agent inputs unchanged (.inputs-digest match); skipping build-guest-agent.sh."
        return 0
    fi
    echo "local-dev-build: building 3-platform Rust guest agents..."
    bash "$WS_ROOT/scripts/build/build-guest-agent.sh" "$AGENT_DIR"
    printf '%s\n' "$_agent_digest" > "$AGENT_DIGEST_FILE"
}

stage_compiled_bin() {
    _src="$1"
    _dst="$2"
    _stamp="$STAMPS/$3.meta"
    _rpath_mode="$4"
    _sign_id="${5:-}"
    _entitlements="${6:-}"
    _meta=$(stat -f%m:%z "$_src")
    if [ -n "$_entitlements" ]; then
        _meta="$_meta:$(stat -f%m:%z "$_entitlements")"
    fi
    if [ ! -f "$_dst" ] || ! stamp_matches "$_stamp" "$_meta"; then
        rm -f "$_dst"
        cp -c "$_src" "$_dst"
        case "$_rpath_mode" in
            standard)
                install_name_tool -add_rpath "@executable_path/../Frameworks" "$_dst" 2>/dev/null || true
                ;;
            worker)
                install_name_tool -add_rpath "@executable_path/../Frameworks" "$_dst" 2>/dev/null || true
                install_name_tool -add_rpath "@executable_path/../../../../Frameworks" "$_dst" 2>/dev/null || true
                ;;
        esac
        xcrun strip -x "$_dst"
        xattr -c "$_dst" 2>/dev/null || true
        if [ "$_sign_id" = "bare" ]; then
            sign_bin "$_dst"
        elif [ -n "$_sign_id" ]; then
            sign_bin --identifier "$_sign_id" --entitlements "$_entitlements" "$_dst"
        fi
        printf '%s\n' "$_meta" > "$_stamp"
        return 0
    fi
    return 1
}

stage_static_signed_bin() {
    _src="$1"
    _dst="$2"
    _stamp="$STAMPS/$3.meta"
    _meta=$(stat -f%m:%z "$_src")
    if [ ! -f "$_dst" ] || ! stamp_matches "$_stamp" "$_meta"; then
        rm -f "$_dst"
        cp -c "$_src" "$_dst"
        xattr -c "$_dst" 2>/dev/null || true
        sign_bin "$_dst"
        printf '%s\n' "$_meta" > "$_stamp"
        return 0
    fi
    return 1
}

if [ "$MODE" = "--bundle-app" ]; then
    resolve_ws_root
    init_parallelism

    VERSION=$(sed -n 's/^MARKETING_VERSION *= *//p' Configs/Shared.xcconfig | head -n 1)
    COPYRIGHT=$(sed -n 's/^OSMATES_COPYRIGHT *= *//p' Configs/Shared.xcconfig | head -n 1)
    [ -n "$VERSION" ] || VERSION="0.6.0"
    [ -n "$COPYRIGHT" ] || COPYRIGHT="Copyright © 2026 Nguyen Thoai (GonHunterNgh). Released under the MIT License."

    BUNDLE="$WS_ROOT/.build/GON VM.app"
    WORKER="$BUNDLE/Contents/Helpers/OSMatesWorker.app"
    LAUNCHER="$BUNDLE/Contents/Helpers/OSMates App.app"
    STAMPS="$WS_ROOT/.build/.bundle-stamps"

    if [ "$WORKER_ONLY" -eq 1 ]; then
        if [ ! -d "$BUNDLE/Contents/Frameworks" ] || \
           [ ! -f "$BUNDLE/Contents/MacOS/OSMates" ] || \
           [ ! -d "$WORKER/Contents/MacOS" ]; then
            echo "local-dev-build: existing $BUNDLE not found; falling back to full --bundle-app build."
            WORKER_ONLY=0
        fi
    fi

    SPARKLE_CACHE="$WS_ROOT/.build/sparkle"
    if [ ! -d "$SPARKLE_CACHE/Sparkle.xcframework" ]; then
        echo "local-dev-build: ensuring Sparkle 2.10.1 xcframework..."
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

    if [ "$WORKER_ONLY" -eq 0 ]; then
        ensure_guest_agents
    fi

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

    MANIFEST_CHANGED=0
    if write_if_changed_flag "$BUILDER/Package.swift" <<EOF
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
    then
        MANIFEST_CHANGED=1
    fi

    USE_RESOLVED=1
    if [ "$MANIFEST_CHANGED" -eq 1 ]; then
        USE_RESOLVED=0
    fi

    if [ "$WORKER_ONLY" -eq 1 ]; then
        echo "local-dev-build: compiling OSMatesWorker (+ OSMatesCore) via SwiftPM (-j $JOBS, -num-threads $SWIFT_THREADS, -DOSMATES_LOCAL_ADHOC)..."
        swift_build_pkg "$BUILDER" "$USE_RESOLVED" -c release -j "$JOBS" --product OSMatesWorker \
            -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS"
        BIN=$(swift_build_pkg "$BUILDER" "$USE_RESOLVED" -c release -j "$JOBS" --product OSMatesWorker \
            -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS" --show-bin-path)
    else
        echo "local-dev-build: compiling all 6 Release targets via SwiftPM (-j $JOBS, -num-threads $SWIFT_THREADS, -DOSMATES_LOCAL_ADHOC)..."
        swift_build_pkg "$BUILDER" "$USE_RESOLVED" -c release -j "$JOBS" \
            -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS"
        BIN=$(swift_build_pkg "$BUILDER" "$USE_RESOLVED" -c release -j "$JOBS" \
            -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS" --show-bin-path)
    fi

    if [ ! -d "$BUNDLE/Contents" ]; then
        rm -rf "$STAMPS"
    fi
    mkdir -p "$STAMPS"

    BUNDLE_DIRTY=0
    WORKER_DIRTY=0
    LAUNCHER_DIRTY=0

    update_main_plist() {
        _tmp_plist="$STAMPS/main-Info.plist.tmp.$$"
        cp OSMates/Info.plist "$_tmp_plist"
        plist_set "$_tmp_plist" CFBundleDevelopmentRegion string en
        plist_set "$_tmp_plist" CFBundleDisplayName string "GON VM"
        plist_set "$_tmp_plist" CFBundleName string "GON VM"
        plist_set "$_tmp_plist" CFBundleExecutable string OSMates
        plist_set "$_tmp_plist" CFBundleIdentifier string com.osmates.OSMates
        plist_set "$_tmp_plist" CFBundleInfoDictionaryVersion string 6.0
        plist_set "$_tmp_plist" CFBundlePackageType string APPL
        plist_set "$_tmp_plist" CFBundleShortVersionString string "$VERSION"
        plist_set "$_tmp_plist" CFBundleVersion string "$VERSION"
        plist_set "$_tmp_plist" CFBundleIconFile string GonVM
        /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$_tmp_plist" >/dev/null 2>&1 || true
        plist_set "$_tmp_plist" LSApplicationCategoryType string public.app-category.developer-tools
        plist_set "$_tmp_plist" LSMinimumSystemVersion string 26.4
        plist_set "$_tmp_plist" NSHumanReadableCopyright string "$COPYRIGHT"
        plist_set "$_tmp_plist" NSLocalNetworkUsageDescription string "GON VM connects ssh in your terminal and editor to your machines, and connects to the Macs you pair with this one."
        plist_set "$_tmp_plist" NSRemovableVolumesUsageDescription string "GON VM reads and writes the machines and downloaded images you keep on this drive."
        plist_set "$_tmp_plist" SUEnableAutomaticChecks bool false
        plist_set "$_tmp_plist" SUFeedURL string ""
        plist_set "$_tmp_plist" SUPublicEDKey string ""
        plist_set "$_tmp_plist" OSMatesReleaseChannel string ""
        plist_set "$_tmp_plist" OSMatesReleaseDate string ""
        plist_set "$_tmp_plist" OSMatesReportsURL string ""
        sh "$WS_ROOT/scripts/build/engine-revision.sh" --write "$_tmp_plist" "$WS_ROOT"
        if [ ! -f "$BUNDLE/Contents/Info.plist" ] || ! cmp -s "$_tmp_plist" "$BUNDLE/Contents/Info.plist"; then
            mv "$_tmp_plist" "$BUNDLE/Contents/Info.plist"
            BUNDLE_DIRTY=1
        else
            rm -f "$_tmp_plist"
        fi
    }

    update_worker_plist() {
        _tmp_plist="$STAMPS/worker-Info.plist.tmp.$$"
        cp OSMatesWorker/Info.plist "$_tmp_plist"
        plist_set "$_tmp_plist" CFBundleDevelopmentRegion string en
        plist_set "$_tmp_plist" CFBundleDisplayName string "GON VM"
        plist_set "$_tmp_plist" CFBundleName string OSMatesWorker
        plist_set "$_tmp_plist" CFBundleExecutable string OSMatesWorker
        plist_set "$_tmp_plist" CFBundleIdentifier string com.osmates.OSMates.Worker
        plist_set "$_tmp_plist" CFBundleInfoDictionaryVersion string 6.0
        plist_set "$_tmp_plist" CFBundlePackageType string APPL
        plist_set "$_tmp_plist" CFBundleShortVersionString string "$VERSION"
        plist_set "$_tmp_plist" CFBundleVersion string "$VERSION"
        plist_set "$_tmp_plist" CFBundleIconFile string GonVM
        /usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$_tmp_plist" >/dev/null 2>&1 || true
        plist_set "$_tmp_plist" LSMinimumSystemVersion string 26.4
        plist_set "$_tmp_plist" LSUIElement bool true
        plist_set "$_tmp_plist" NSPrincipalClass string NSApplication
        plist_set "$_tmp_plist" NSHumanReadableCopyright string "$COPYRIGHT"
        plist_set "$_tmp_plist" NSCameraUsageDescription string "A machine sees your Mac’s camera only when you turn its camera on."
        plist_set "$_tmp_plist" NSMicrophoneUsageDescription string "A machine records from your Mac’s microphone only when you turn its microphone on."
        plist_set "$_tmp_plist" NSNetworkVolumesUsageDescription string "GON VM reads the disc images and shared folders you keep on this network volume."
        plist_set "$_tmp_plist" NSRemovableVolumesUsageDescription string "GON VM runs the machines and reads the disc images and shared folders you keep on this drive."
        plist_set "$_tmp_plist" OSMatesReleaseChannel string ""
        if [ ! -f "$WORKER/Contents/Info.plist" ] || ! cmp -s "$_tmp_plist" "$WORKER/Contents/Info.plist"; then
            mv "$_tmp_plist" "$WORKER/Contents/Info.plist"
            WORKER_DIRTY=1
        else
            rm -f "$_tmp_plist"
        fi
    }

    update_launcher_plist() {
        _tmp_plist="$STAMPS/launcher-Info.plist.tmp.$$"
        cp OSMatesAppLauncher/Info.plist "$_tmp_plist"
        plist_set "$_tmp_plist" CFBundleDevelopmentRegion string en
        plist_set "$_tmp_plist" CFBundleDisplayName string "GON VM App"
        plist_set "$_tmp_plist" CFBundleName string "OSMates App"
        plist_set "$_tmp_plist" CFBundleExecutable string "OSMates App"
        plist_set "$_tmp_plist" CFBundleIdentifier string com.osmates.OSMates.App
        plist_set "$_tmp_plist" CFBundleInfoDictionaryVersion string 6.0
        plist_set "$_tmp_plist" CFBundlePackageType string APPL
        plist_set "$_tmp_plist" CFBundleShortVersionString string "$VERSION"
        plist_set "$_tmp_plist" CFBundleVersion string "$VERSION"
        plist_set "$_tmp_plist" LSMinimumSystemVersion string 26.4
        plist_set "$_tmp_plist" NSPrincipalClass string NSApplication
        plist_set "$_tmp_plist" NSHumanReadableCopyright string "$COPYRIGHT"
        plist_set "$_tmp_plist" OSMatesTeam string ""
        if [ ! -f "$LAUNCHER/Contents/Info.plist" ] || ! cmp -s "$_tmp_plist" "$LAUNCHER/Contents/Info.plist"; then
            mv "$_tmp_plist" "$LAUNCHER/Contents/Info.plist"
            LAUNCHER_DIRTY=1
        else
            rm -f "$_tmp_plist"
        fi
    }

    sync_interface_bundle() {
        if [ -d "$BIN/OSMatesKit_OSMatesInterface.bundle" ]; then
            _iface_src="$BIN/OSMatesKit_OSMatesInterface.bundle"
        else
            _iface_src="$WS_ROOT/.build/OSMatesKit_OSMatesInterface.bundle"
            mkdir -p "$_iface_src/Contents/Resources"
            write_if_changed "$_iface_src/Contents/Info.plist" <<EOF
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
            compile_xcstrings_if_changed \
                Packages/OSMatesKit/Sources/OSMatesInterface/Resources/Localizable.xcstrings \
                "$_iface_src/Contents/Resources" \
                xcstrings-iface-localizable || true
        fi
        if sync_dir_changed "$_iface_src" "$BUNDLE/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"; then
            BUNDLE_DIRTY=1
        fi
        if sync_dir_changed "$_iface_src" "$WORKER/Contents/Resources/OSMatesKit_OSMatesInterface.bundle"; then
            WORKER_DIRTY=1
        fi
    }

    if [ "$WORKER_ONLY" -eq 1 ]; then
        echo "local-dev-build: incrementally updating OSMatesWorker.app inside .build/GON VM.app..."
        if stage_compiled_bin "$BIN/OSMatesWorker" "$WORKER/Contents/MacOS/OSMatesWorker" bin-worker worker; then
            WORKER_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/libOSMatesCore.dylib" "$BUNDLE/Contents/Frameworks/libOSMatesCore.dylib" bin-core none bare; then
            BUNDLE_DIRTY=1
            echo "local-dev-build: note: libOSMatesCore.dylib updated; run full --bundle-app if public OSMatesCore ABI changed."
        fi
        sync_interface_bundle
        if compile_xcstrings_if_changed OSMatesWorker/Localizable.xcstrings "$WORKER/Contents/Resources" xcstrings-worker-localizable; then
            WORKER_DIRTY=1
        fi
        update_worker_plist
        update_main_plist
    else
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

        echo "local-dev-build: staging .build/GON VM.app incrementally..."
        if [ -d "$WS_ROOT/.build/GonVM.app" ] && [ ! -L "$WS_ROOT/.build/GonVM.app" ]; then
            rm -rf "$WS_ROOT/.build/GonVM.app"
        fi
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

        if printf 'APPL????' | write_if_changed_flag "$BUNDLE/Contents/PkgInfo"; then BUNDLE_DIRTY=1; fi
        if printf 'APPL????' | write_if_changed_flag "$WORKER/Contents/PkgInfo"; then WORKER_DIRTY=1; fi
        if printf 'APPL????' | write_if_changed_flag "$LAUNCHER/Contents/PkgInfo"; then LAUNCHER_DIRTY=1; fi

        # Compiled executables and shared OSMatesCore framework (strip + @rpath + sign only when changed)
        if stage_compiled_bin "$BIN/libOSMatesCore.dylib" "$BUNDLE/Contents/Frameworks/libOSMatesCore.dylib" bin-core none bare; then
            BUNDLE_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesMain" "$BUNDLE/Contents/MacOS/OSMates" bin-main standard; then
            BUNDLE_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesWorker" "$WORKER/Contents/MacOS/OSMatesWorker" bin-worker worker; then
            WORKER_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesAppLauncher" "$LAUNCHER/Contents/MacOS/OSMates App" bin-launcher none; then
            LAUNCHER_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesDaemon" "$BUNDLE/Contents/Helpers/osmatesd" bin-daemon standard \
            com.osmates.OSMates.Daemon OSMatesDaemon/OSMatesDaemon.entitlements; then
            BUNDLE_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesCLI" "$BUNDLE/Contents/Helpers/osmates" bin-cli standard \
            com.osmates.OSMates.CLI OSMatesCLI/OSMatesCLI.entitlements; then
            BUNDLE_DIRTY=1
        fi
        if stage_compiled_bin "$BIN/OSMatesRemoteHelper" "$BUNDLE/Contents/Helpers/osmates-remoted" bin-remote standard \
            com.osmates.OSMates.Remote OSMatesRemoteHelper/OSMatesRemoteHelper.entitlements; then
            BUNDLE_DIRTY=1
        fi

        # Sparkle.framework (stage + sign only when missing or source changed)
        SPARKLE_SRC=$(find "$SPARKLE_CACHE/Sparkle.xcframework" -name Sparkle.framework -type d 2>/dev/null | head -n 1 || true)
        if [ -z "$SPARKLE_SRC" ] && [ -d /Applications/OSMates.app/Contents/Frameworks/Sparkle.framework ]; then
            SPARKLE_SRC="/Applications/OSMates.app/Contents/Frameworks/Sparkle.framework"
        fi
        if [ -z "$SPARKLE_SRC" ] || [ ! -d "$SPARKLE_SRC" ]; then
            echo "error: Sparkle.framework not found after swift build" >&2
            exit 1
        fi
        SPARKLE_FW="$BUNDLE/Contents/Frameworks/Sparkle.framework"
        SPARKLE_META="$SPARKLE_SRC:$(stat -f%m:%z "$SPARKLE_SRC/Versions/B/Sparkle" 2>/dev/null || stat -f%m:%z "$SPARKLE_SRC")"
        if [ ! -d "$SPARKLE_FW" ] || \
           [ ! -f "$SPARKLE_FW/Versions/B/_CodeSignature/CodeResources" ] || \
           ! stamp_matches "$STAMPS/sparkle.meta" "$SPARKLE_META"; then
            rm -rf "$SPARKLE_FW"
            ditto "$SPARKLE_SRC" "$SPARKLE_FW"
            rm -rf \
                "$SPARKLE_FW/Headers" "$SPARKLE_FW/PrivateHeaders" "$SPARKLE_FW/Modules" \
                "$SPARKLE_FW/Versions/B/Headers" "$SPARKLE_FW/Versions/B/PrivateHeaders" "$SPARKLE_FW/Versions/B/Modules" \
                "$SPARKLE_FW/Versions/Current/Headers" "$SPARKLE_FW/Versions/Current/PrivateHeaders" "$SPARKLE_FW/Versions/Current/Modules"
            xattr -cr "$SPARKLE_FW" 2>/dev/null || true
            for xpc in "$SPARKLE_FW"/Versions/B/XPCServices/*.xpc; do
                [ -e "$xpc" ] && sign_bin "$xpc"
            done
            [ -d "$SPARKLE_FW/Versions/B/Updater.app" ] && sign_bin "$SPARKLE_FW/Versions/B/Updater.app"
            [ -e "$SPARKLE_FW/Versions/B/Autoupdate" ] && sign_bin "$SPARKLE_FW/Versions/B/Autoupdate"
            sign_bin "$SPARKLE_FW"
            printf '%s\n' "$SPARKLE_META" > "$STAMPS/sparkle.meta"
            BUNDLE_DIRTY=1
        fi

        # Worker ANGLE runtime libraries (OpenGL ES on Metal)
        if stage_static_signed_bin Packages/OSMatesKit/Frameworks/libEGL.xcframework/macos-arm64/libEGL.dylib \
            "$WORKER/Contents/Frameworks/libEGL.dylib" worker-libEGL; then WORKER_DIRTY=1; fi
        if stage_static_signed_bin Packages/OSMatesKit/Frameworks/libGLESv2.xcframework/macos-arm64/libGLESv2.dylib \
            "$WORKER/Contents/Frameworks/libGLESv2.dylib" worker-libGLESv2; then WORKER_DIRTY=1; fi
        # Remove obsolete unsandboxed flat GPU server/drivers from worker (now inside Helpers/RenderServer.app).
        for stale in \
            "$WORKER/Contents/Frameworks/libdxmt-native.dylib" \
            "$WORKER/Contents/Frameworks/libvulkan.1.dylib" \
            "$WORKER/Contents/Frameworks/libvulkan_kosmickrisp.dylib" \
            "$WORKER/Contents/Helpers/virgl_render_server" \
            "$WORKER/Contents/Resources/vulkan/icd.d/kosmickrisp_icd.json"; do
            if [ -e "$stale" ]; then rm -f "$stale"; WORKER_DIRTY=1; fi
        done
        # Sandboxed RenderServer.app inside OSMatesWorker.app/Contents/Helpers (launched by osmatesd per ADR-0254/0255)
        rm -rf "$BUNDLE/Contents/Helpers/RenderServer.app"
        RS_APP="$WORKER/Contents/Helpers/RenderServer.app"
        RS_META="$(stat -f '%m:%z' Packages/OSMatesKit/Frameworks/RenderServer/virgl_render_server Packages/OSMatesKit/Frameworks/libdxmt-native.xcframework/macos-arm64/libdxmt-native.dylib Packages/OSMatesKit/Frameworks/libvulkan.xcframework/macos-arm64/libvulkan.1.dylib Packages/OSMatesKit/Frameworks/libvulkan_kosmickrisp.xcframework/macos-arm64/libvulkan_kosmickrisp.dylib Packages/OSMatesKit/Frameworks/RenderServer/kosmickrisp_icd.json scripts/build/embed-render-server.sh Configs/RenderServer/Slot.c Configs/RenderServer/Info.plist Configs/RenderServer/Server.entitlements Configs/RenderServer/Slot.entitlements | tr '\n' ':')"
        if [ ! -d "$RS_APP" ] || ! stamp_matches "$STAMPS/render-server.meta" "$RS_META"; then
            echo "local-dev-build: embedding sandboxed RenderServer.app into OSMatesWorker.app..."
            sh scripts/build/embed-render-server.sh Packages/OSMatesKit/Frameworks "$RS_APP"
            printf '%s\n' "$RS_META" > "$STAMPS/render-server.meta"
            WORKER_DIRTY=1
        fi

        # LaunchAgents
        if copy_if_different OSMatesDaemon/com.osmates.OSMates.Daemon.plist \
            "$BUNDLE/Contents/Library/LaunchAgents/com.osmates.OSMates.Daemon.plist"; then BUNDLE_DIRTY=1; fi
        if copy_if_different OSMatesDaemon/com.osmates.OSMates.Login.plist \
            "$BUNDLE/Contents/Library/LaunchAgents/com.osmates.OSMates.Login.plist"; then BUNDLE_DIRTY=1; fi
        if copy_if_different OSMatesRemoteHelper/com.osmates.OSMates.Remote.plist \
            "$BUNDLE/Contents/Library/LaunchAgents/com.osmates.OSMates.Remote.plist"; then BUNDLE_DIRTY=1; fi

        # Icons, Credits, Guest Agents, Assets, Drivers, Acknowledgments
        if copy_if_different "$ICNS" "$BUNDLE/Contents/Resources/GonVM.icns"; then BUNDLE_DIRTY=1; fi
        if copy_if_different "$ICNS" "$WORKER/Contents/Resources/GonVM.icns"; then WORKER_DIRTY=1; fi
        if copy_if_different OSMates/Credits.rtf "$BUNDLE/Contents/Resources/Credits.rtf"; then BUNDLE_DIRTY=1; fi
        if copy_if_different "$WS_ROOT/.build/agent/GuestAgents.json" "$BUNDLE/Contents/Resources/GuestAgents.json"; then BUNDLE_DIRTY=1; fi
        if copy_if_different "$WS_ROOT/.build/agent/osmates-agent-linux-arm64" "$BUNDLE/Contents/Resources/osmates-agent-linux-arm64"; then BUNDLE_DIRTY=1; fi
        if copy_if_different "$WS_ROOT/.build/agent/osmates-agent-windows-arm64.exe" "$BUNDLE/Contents/Resources/osmates-agent-windows-arm64.exe"; then BUNDLE_DIRTY=1; fi
        if sync_dir_changed "$WS_ROOT/.build/agent/MacGuestTools" "$BUNDLE/Contents/Resources/MacGuestTools"; then BUNDLE_DIRTY=1; fi

        if [ -f /Applications/OSMates.app/Contents/Resources/Assets.car ]; then
            if copy_if_different /Applications/OSMates.app/Contents/Resources/Assets.car "$BUNDLE/Contents/Resources/Assets.car"; then BUNDLE_DIRTY=1; fi
            if copy_if_different /Applications/OSMates.app/Contents/Resources/Assets.car "$WORKER/Contents/Resources/Assets.car"; then WORKER_DIRTY=1; fi
        elif [ ! -f "$BUNDLE/Contents/Resources/Assets.car" ]; then
            echo "warning: Assets.car not found in /Applications/OSMates.app" >&2
        fi

        if [ -d "$WS_ROOT/.build/agent/WindowsDrivers" ]; then
            if sync_dir_changed "$WS_ROOT/.build/agent/WindowsDrivers" "$BUNDLE/Contents/Resources/WindowsDrivers"; then BUNDLE_DIRTY=1; fi
        elif [ -d /Applications/OSMates.app/Contents/Resources/WindowsDrivers ]; then
            echo "warning: $WS_ROOT/.build/agent/WindowsDrivers missing; falling back to /Applications/OSMates.app/Contents/Resources/WindowsDrivers" >&2
            if sync_dir_changed /Applications/OSMates.app/Contents/Resources/WindowsDrivers "$BUNDLE/Contents/Resources/WindowsDrivers"; then BUNDLE_DIRTY=1; fi
        else
            echo "warning: WindowsDrivers not found in $WS_ROOT/.build/agent or /Applications/OSMates.app" >&2
        fi

        if [ -d /Applications/OSMates.app/Contents/Resources/Acknowledgments ]; then
            if sync_dir_changed /Applications/OSMates.app/Contents/Resources/Acknowledgments "$BUNDLE/Contents/Resources/Acknowledgments"; then BUNDLE_DIRTY=1; fi
        elif [ ! -d "$BUNDLE/Contents/Resources/Acknowledgments" ]; then
            echo "warning: Acknowledgments not found in /Applications/OSMates.app" >&2
        fi

        # Bundle OSMatesKit_OSMatesInterface.bundle for Bundle.module in app and worker
        sync_interface_bundle

        # Compile app/worker/launcher String Catalogs only when source changed
        if compile_xcstrings_if_changed OSMates/Localizable.xcstrings "$BUNDLE/Contents/Resources" xcstrings-main-localizable; then BUNDLE_DIRTY=1; fi
        if compile_xcstrings_if_changed OSMates/AppShortcuts.xcstrings "$BUNDLE/Contents/Resources" xcstrings-main-shortcuts; then BUNDLE_DIRTY=1; fi
        if compile_xcstrings_if_changed OSMatesWorker/Localizable.xcstrings "$WORKER/Contents/Resources" xcstrings-worker-localizable; then WORKER_DIRTY=1; fi
        if compile_xcstrings_if_changed OSMatesAppLauncher/Localizable.xcstrings "$LAUNCHER/Contents/Resources" xcstrings-launcher-localizable; then LAUNCHER_DIRTY=1; fi

        # Info.plists (updated only when generated content differs)
        update_main_plist
        update_worker_plist
        update_launcher_plist
    fi

    WORKER_ENT_META=$(stat -f%m:%z OSMatesWorker/OSMatesWorkerLocal.entitlements)
    if [ ! -f "$WORKER/Contents/_CodeSignature/CodeResources" ] || \
       ! stamp_matches "$STAMPS/worker-entitlements.meta" "$WORKER_ENT_META"; then
        WORKER_DIRTY=1
    fi
    LAUNCHER_ENT_META=$(stat -f%m:%z OSMatesAppLauncher/OSMatesAppLauncher.entitlements)
    if [ "$WORKER_ONLY" -eq 0 ] && { [ ! -f "$LAUNCHER/Contents/_CodeSignature/CodeResources" ] || \
       ! stamp_matches "$STAMPS/launcher-entitlements.meta" "$LAUNCHER_ENT_META"; }; then
        LAUNCHER_DIRTY=1
    fi
    MAIN_ENT_META=$(stat -f%m:%z OSMates/OSMates.entitlements)
    if [ ! -f "$BUNDLE/Contents/_CodeSignature/CodeResources" ] || \
       ! stamp_matches "$STAMPS/main-entitlements.meta" "$MAIN_ENT_META"; then
        BUNDLE_DIRTY=1
    fi

    if [ "$WORKER_DIRTY" -eq 1 ]; then
        echo "local-dev-build: ad-hoc signing OSMatesWorker.app..."
        find "$WORKER" -name 'embedded.provisionprofile' -delete
        find "$WORKER" -name '._*' -delete
        xattr -cr "$WORKER" 2>/dev/null || true
        sign_bin --identifier com.osmates.OSMates.Worker \
            --entitlements OSMatesWorker/OSMatesWorkerLocal.entitlements "$WORKER"
        printf '%s\n' "$WORKER_ENT_META" > "$STAMPS/worker-entitlements.meta"
        BUNDLE_DIRTY=1
    fi
    if [ "$LAUNCHER_DIRTY" -eq 1 ]; then
        echo "local-dev-build: ad-hoc signing OSMates App.app..."
        find "$LAUNCHER" -name 'embedded.provisionprofile' -delete
        find "$LAUNCHER" -name '._*' -delete
        xattr -cr "$LAUNCHER" 2>/dev/null || true
        sign_bin --identifier com.osmates.OSMates.App \
            --entitlements OSMatesAppLauncher/OSMatesAppLauncher.entitlements "$LAUNCHER"
        printf '%s\n' "$LAUNCHER_ENT_META" > "$STAMPS/launcher-entitlements.meta"
        BUNDLE_DIRTY=1
    fi
    if [ "$BUNDLE_DIRTY" -eq 1 ]; then
        echo "local-dev-build: ad-hoc signing GON VM.app..."
        find "$BUNDLE" -name 'embedded.provisionprofile' -delete
        find "$BUNDLE" -name '._*' -delete
        xattr -cr "$BUNDLE" 2>/dev/null || true
        sign_bin --identifier com.osmates.OSMates \
            --entitlements OSMates/OSMates.entitlements "$BUNDLE"
        printf '%s\n' "$MAIN_ENT_META" > "$STAMPS/main-entitlements.meta"
    fi

    codesign --verify --deep --strict --verbose=2 "$BUNDLE"
    ln -sfn "GON VM.app" "$WS_ROOT/.build/GonVM.app"
    echo "local-dev-build: built and ad-hoc signed $BUNDLE"

    if [ "$DO_INSTALL" -eq 1 ]; then
        INSTALL_APP="${INSTALL_APP:-/Applications/GON VM.app}"
        INSTALL_DIR=$(dirname "$INSTALL_APP")
        INSTALL_BASE=$(basename "$INSTALL_APP")
        INSTALL_STAGE="$INSTALL_DIR/.$INSTALL_BASE.staging.$$"
        INSTALL_OLD="$INSTALL_DIR/.$INSTALL_BASE.old.$$"
        UID_NUM=$(id -u)

        echo "local-dev-build: stopping osmatesd before installing to $INSTALL_APP..."
        /bin/launchctl bootout "gui/$UID_NUM/com.osmates.OSMates.Daemon" 2>/dev/null || true
        /bin/launchctl bootout "gui/$UID_NUM/com.osmates.OSMates.Remote" 2>/dev/null || true
        _wait=0
        while pgrep -x osmatesd >/dev/null 2>&1 && [ "$_wait" -lt 10 ]; do
            sleep 0.2
            _wait=$((_wait + 1))
        done

        echo "local-dev-build: syncing $BUNDLE -> $INSTALL_APP..."
        rm -rf "$INSTALL_STAGE" "$INSTALL_OLD"
        if [ -d "$INSTALL_APP" ]; then
            if ! cp -cpR "$INSTALL_APP" "$INSTALL_STAGE" 2>/dev/null; then
                rm -rf "$INSTALL_STAGE"
                mkdir -p "$INSTALL_STAGE"
            fi
        else
            mkdir -p "$INSTALL_STAGE"
        fi
        if ! rsync -a --delete "$BUNDLE/" "$INSTALL_STAGE/"; then
            rm -rf "$INSTALL_STAGE"
            echo "error: rsync to $INSTALL_STAGE failed" >&2
            exit 1
        fi
        if ! codesign --verify --deep --strict "$INSTALL_STAGE"; then
            rm -rf "$INSTALL_STAGE"
            echo "error: staged bundle failed codesign verification" >&2
            exit 1
        fi
        if [ -d "$INSTALL_APP" ]; then
            mv "$INSTALL_APP" "$INSTALL_OLD"
            if ! mv "$INSTALL_STAGE" "$INSTALL_APP"; then
                mv "$INSTALL_OLD" "$INSTALL_APP" || true
                rm -rf "$INSTALL_STAGE"
                echo "error: failed to swap $INSTALL_STAGE into $INSTALL_APP" >&2
                exit 1
            fi
            rm -rf "$INSTALL_OLD"
        else
            mv "$INSTALL_STAGE" "$INSTALL_APP"
        fi

        codesign --verify --deep --strict --verbose=2 "$INSTALL_APP"

        mkdir -p "$HOME/.local/bin"
        ln -sfn "$INSTALL_APP/Contents/Helpers/osmates" "$HOME/.local/bin/gonvm"
        ln -sfn "$INSTALL_APP/Contents/Helpers/osmates" "$HOME/.local/bin/osmates"

        echo "local-dev-build: registering daemon from $INSTALL_APP..."
        "$INSTALL_APP/Contents/MacOS/OSMates" --register-daemon
        echo "local-dev-build: installed $INSTALL_APP and updated ~/.local/bin/{gonvm,osmates}"
    fi
    exit 0
fi

if [ "$MODE" = "--headless-cli" ]; then
    resolve_ws_root
    init_parallelism
    ensure_guest_agents

    CLI_BUILDER="$WS_ROOT/.build/cli-runner"
    mkdir -p "$CLI_BUILDER/Sources"
    rm -f "$CLI_BUILDER/Sources/osmates"
    CLI_SRC_LINK="$CLI_BUILDER/Sources/OSMatesCLI"
    if [ ! -L "$CLI_SRC_LINK" ] || [ "$(readlink "$CLI_SRC_LINK")" != "$WS_ROOT/OSMatesCLI" ]; then
        ln -sfn "$WS_ROOT/OSMatesCLI" "$CLI_SRC_LINK"
    fi

    VERSION=$(sed -n 's/^MARKETING_VERSION *= *//p' Configs/Shared.xcconfig | head -n 1)
    [ -n "$VERSION" ] || VERSION="0.6.0"

    write_if_changed "$CLI_BUILDER/Info.plist" <<EOF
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

    ARG_PARSER_DEP='.package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2")'
    if [ -d "$WS_ROOT/.build/xcode-local/SourcePackages/checkouts/swift-argument-parser" ]; then
        ARG_PARSER_DEP='.package(path: "../xcode-local/SourcePackages/checkouts/swift-argument-parser")'
    fi

    CLI_MANIFEST_CHANGED=0
    if write_if_changed_flag "$CLI_BUILDER/Package.swift" <<EOF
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
            swiftSettings: [
                .enableUpcomingFeature("InferIsolatedConformances"),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .define("OSMATES_LOCAL_ADHOC"),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                    "-Xlinker", "$CLI_BUILDER/Info.plist",
                ])
            ]
        )
    ]
)
EOF
    then
        CLI_MANIFEST_CHANGED=1
    fi

    CLI_USE_RESOLVED=1
    if [ "$CLI_MANIFEST_CHANGED" -eq 1 ]; then
        CLI_USE_RESOLVED=0
    fi

    echo "local-dev-build: compiling OSMatesCLI via SwiftPM (-j $JOBS, -num-threads $SWIFT_THREADS)..."
    swift_build_pkg "$CLI_BUILDER" "$CLI_USE_RESOLVED" -j "$JOBS" \
        -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS"
    BIN=$(swift_build_pkg "$CLI_BUILDER" "$CLI_USE_RESOLVED" -j "$JOBS" \
        -Xswiftc -DOSMATES_LOCAL_ADHOC -Xswiftc -num-threads -Xswiftc "$SWIFT_THREADS" --show-bin-path)

    CLI_APP="$CLI_BUILDER/OSMates.app"
    mkdir -p "$CLI_APP/Contents/Helpers" "$CLI_APP/Contents/Frameworks" "$CLI_APP/Contents/MacOS"
    copy_if_different "$CLI_BUILDER/Info.plist" "$CLI_APP/Contents/Info.plist" || true
    rm -f "$CLI_APP/Contents/Helpers/osmates" "$CLI_APP/Contents/Frameworks/libOSMatesCore.dylib"
    cp -c "$BIN/OSMatesCLI" "$CLI_APP/Contents/Helpers/osmates"
    cp -c "$BIN/libOSMatesCore.dylib" "$CLI_APP/Contents/Frameworks/libOSMatesCore.dylib"
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$CLI_APP/Contents/Helpers/osmates" 2>/dev/null || true
    sign_bin "$CLI_APP/Contents/Frameworks/libOSMatesCore.dylib"
    sign_bin --identifier com.osmates.OSMates.CLI \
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
