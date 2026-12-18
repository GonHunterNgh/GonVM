#!/usr/bin/env bash
set -euo pipefail

# Packages a locally built GON VM.app into a compressed macOS .dmg with an /Applications symlink
# using native hdiutil (no Python/dmgbuild dependency, space-safe via /tmp/osmates-ws).
#
# Usage:
#   sh scripts/build/make-dmg.sh [options]
#
# Options:
#   --app <path>      Path to GON VM.app (default: .build/GON VM.app or /Applications/GON VM.app)
#   --out <path>      Output .dmg path (default: .build/dmg/GonVM-<version>-arm64.dmg)
#   --volume <name>   Mounted DMG volume name (default: GON VM)
#   --build           Run local-dev-build.sh --bundle-app before packaging
#   -h, --help        Show this help

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RAW_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Use a space-free symlink (/tmp/osmates-ws) when the workspace path contains spaces or non-ASCII characters.
WS_ROOT="$RAW_ROOT"
if [[ "$RAW_ROOT" == *[[:space:]]* ]] || LC_ALL=C grep -q '[^ -~]' <<<"$RAW_ROOT"; then
    LINK_PATH="${OSMATES_WS_LINK:-/tmp/osmates-ws}"
    if [[ -L "$LINK_PATH" || ! -e "$LINK_PATH" ]]; then
        ln -sfn "$RAW_ROOT" "$LINK_PATH"
        WS_ROOT="$LINK_PATH"
    fi
fi

APP_PATH=""
OUT_PATH=""
VOLUME_NAME="GON VM"
RUN_BUILD=0

usage() {
    sed -n '4,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() {
    echo "make-dmg: error: $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
    --app)
        [[ $# -ge 2 ]] || die "--app requires a path"
        APP_PATH="$2"
        shift 2
        ;;
    --out)
        [[ $# -ge 2 ]] || die "--out requires a path"
        OUT_PATH="$2"
        shift 2
        ;;
    --volume)
        [[ $# -ge 2 ]] || die "--volume requires a name"
        VOLUME_NAME="$2"
        shift 2
        ;;
    --build)
        RUN_BUILD=1
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        die "unknown argument: $1"
        ;;
    esac
done

if [[ "$RUN_BUILD" -eq 1 ]]; then
    echo "make-dmg: building GON VM.app via scripts/build/local-dev-build.sh --bundle-app..."
    sh "$WS_ROOT/scripts/build/local-dev-build.sh" --bundle-app
fi

if [[ -z "$APP_PATH" ]]; then
    if [[ -d "$WS_ROOT/.build/GON VM.app" ]]; then
        APP_PATH="$WS_ROOT/.build/GON VM.app"
    elif [[ -d "/Applications/GON VM.app" ]]; then
        APP_PATH="/Applications/GON VM.app"
    else
        die "GON VM.app not found in .build/GON VM.app or /Applications/GON VM.app; pass --build or --app <path>"
    fi
fi

[[ -d "$APP_PATH" && -f "$APP_PATH/Contents/Info.plist" ]] || die "not a valid app bundle: $APP_PATH"

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
if [[ -z "$APP_VERSION" && -f "$WS_ROOT/Configs/Shared.xcconfig" ]]; then
    APP_VERSION="$(sed -n 's/^MARKETING_VERSION *= *//p' "$WS_ROOT/Configs/Shared.xcconfig" | head -n 1 | tr -d '[:space:]')"
fi
APP_VERSION="${APP_VERSION:-dev}"

if [[ -z "$OUT_PATH" ]]; then
    OUT_PATH="$WS_ROOT/.build/dmg/GonVM-${APP_VERSION}-arm64.dmg"
fi
[[ "$OUT_PATH" == *.dmg ]] || die "output path must end in .dmg: $OUT_PATH"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gonvm-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

APP_NAME="$(basename "$APP_PATH")"
echo "make-dmg: staging ${APP_NAME} (v${APP_VERSION})..."
ditto "$APP_PATH" "$STAGE_DIR/$APP_NAME"
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$(dirname "$OUT_PATH")"
rm -f "$OUT_PATH"

echo "make-dmg: creating compressed disk image at ${OUT_PATH}..."
hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$OUT_PATH"

echo "make-dmg: verifying disk image..."
hdiutil verify "$OUT_PATH" >/dev/null

SIZE_HUMAN="$(du -h "$OUT_PATH" | awk '{print $1}')"
SHA256="$(shasum -a 256 "$OUT_PATH" | awk '{print $1}')"
echo "make-dmg: ready -> ${OUT_PATH} (${SIZE_HUMAN})"
echo "make-dmg: sha256 -> ${SHA256}"
