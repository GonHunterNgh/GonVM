#!/bin/sh
# Local fork framework bootstrapper: builds CVirgl.xcframework (libvirglrenderer + libepoxy + headers) from source
# without requiring Xcode's MetalToolchain, and packages the matching v0.6.0 open-source runtime dylibs and
# RenderServer from /Applications/OSMates.app into Packages/OSMatesKit/Frameworks.
set -eu

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.cargo/bin:$PATH"
DEPLOYMENT_TARGET=26.4

root=$(cd "$(dirname "$0")/../.." && pwd)
frameworks="$root/Packages/OSMatesKit/Frameworks"
work="$root/.build/local-frameworks"
stage="$work/package"
installed_worker="/Applications/OSMates.app/Contents/Helpers/OSMatesWorker.app/Contents"

step() {
    echo "bootstrap-local-frameworks: $*"
}

fail() {
    echo "bootstrap-local-frameworks: error: $*" >&2
    exit 1
}

[ -d "$installed_worker/Frameworks" ] || fail "missing $installed_worker/Frameworks"
mkdir -p "$work/downloads" "$work/logs" "$frameworks"
rm -rf "$stage"
mkdir -p "$stage/headers/epoxy" "$stage/RenderServer" "$stage/dylibs"

manifest() {
    plutil -extract "$2" raw -o - "$root/ThirdParty/$1/component.json"
}

logged() {
    name=$1
    shift
    if ! "$@" >"$work/logs/$name.log" 2>&1; then
        tail -n 40 "$work/logs/$name.log" >&2
        fail "$name failed; log: $work/logs/$name.log"
    fi
}

fetch() {
    if ! echo "$3  $work/downloads/$2" | shasum -a 256 -c -s 2>/dev/null; then
        step "downloading $1"
        curl --fail --silent --show-error --location "$1" --output "$work/downloads/$2"
        echo "$3  $work/downloads/$2" | shasum -a 256 -c -s || fail "SHA-256 mismatch for $2"
    fi
}

unpack() {
    folder=${3:-$work/source/$1}
    rm -rf "$folder"
    mkdir -p "$folder"
    tar -xf "$work/downloads/$2" -C "$folder" --strip-components 1
}

export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"

# 1. Package open-source dylibs and RenderServer from installed v0.6.0 OSMatesWorker.
step "packaging open-source dylibs and RenderServer from installed OSMates.app"
for lib in libEGL libGLESv2 libvulkan.1 libvulkan_kosmickrisp libdxmt-native; do
    cp -f "$installed_worker/Frameworks/$lib.dylib" "$stage/dylibs/$lib.dylib"
    chmod 0755 "$stage/dylibs/$lib.dylib"
    [ "$(otool -D "$stage/dylibs/$lib.dylib" | sed -n 2p)" = "@rpath/$lib.dylib" ] ||
        install_name_tool -id "@rpath/$lib.dylib" "$stage/dylibs/$lib.dylib"
    logged "sign-$lib" codesign --force --sign - --timestamp=none "$stage/dylibs/$lib.dylib"
    out_xcf="$stage/${lib%.1}.xcframework"
    rm -rf "$out_xcf"
    logged "xcf-$lib" xcodebuild -create-xcframework -library "$stage/dylibs/$lib.dylib" -output "$out_xcf"
done

cp -f "$installed_worker/Helpers/virgl_render_server" "$stage/RenderServer/virgl_render_server"
chmod 0755 "$stage/RenderServer/virgl_render_server"
logged sign-render-server codesign --force --sign - --timestamp=none "$stage/RenderServer/virgl_render_server"
cp -f "$installed_worker/Resources/vulkan/icd.d/kosmickrisp_icd.json" "$stage/RenderServer/kosmickrisp_icd.json"

# 2. Python venv for virglrenderer/libepoxy code generators (CPython 3.10-3.14).
requirements="$root/scripts/build/virgl-requirements.txt"
python="$work/python"
if ! cmp -s "$requirements" "$python/requirements.txt" 2>/dev/null; then
    interpreter=
    for candidate in /opt/homebrew/bin/python3.14 /opt/anaconda3/bin/python3 python3.14 python3.13 python3.12 python3.11 python3; do
        if command -v "$candidate" >/dev/null 2>&1 &&
            "$candidate" -c 'import sys; sys.exit(not (3, 10) <= sys.version_info[:2] <= (3, 14))' 2>/dev/null; then
            interpreter=$(command -v "$candidate")
            break
        fi
    done
    [ -n "$interpreter" ] || fail "need CPython 3.10 to 3.14 for virgl-requirements.txt"
    step "creating Python venv ($interpreter)"
    rm -rf "$python"
    logged python-venv "$interpreter" -m venv "$python"
    logged python-install "$python/bin/pip" install --disable-pip-version-check --require-hashes --only-binary=:all: \
        --no-deps -r "$requirements"
    cp "$requirements" "$python/requirements.txt"
fi
export PATH="$python/bin:$PATH"

# 3. Fetch ANGLE include/ headers only (EGL, KHR, GLES2, GLES3) at pinned revision.
ANGLE_REVISION=$(manifest angle version)
angle_inc="$work/angle-include"
if [ ! -f "$angle_inc/EGL/egl.h" ]; then
    step "fetching ANGLE headers ($ANGLE_REVISION)"
    rm -rf "$angle_inc"
    mkdir -p "$angle_inc"
    if ! curl --fail --silent --show-error --location \
        "https://chromium.googlesource.com/angle/angle/+archive/$ANGLE_REVISION/include.tar.gz" \
        -o "$work/downloads/angle-include-$ANGLE_REVISION.tar.gz" ||
        ! tar -xzf "$work/downloads/angle-include-$ANGLE_REVISION.tar.gz" -C "$angle_inc"; then
        rm -rf "$work/angle-sparse"
        git clone --quiet --filter=blob:none --no-checkout --depth 1 \
            https://chromium.googlesource.com/angle/angle.git "$work/angle-sparse"
        git -C "$work/angle-sparse" sparse-checkout set include
        git -C "$work/angle-sparse" fetch --quiet --depth 1 origin "$ANGLE_REVISION"
        git -C "$work/angle-sparse" checkout --quiet FETCH_HEAD
        cp -R "$work/angle-sparse/include/"* "$angle_inc/"
    fi
fi

pkgconfig="$work/pkgconfig"
mkdir -p "$pkgconfig"
cat >"$pkgconfig/egl.pc" <<EOF
Name: egl
Description: ANGLE EGL
Version: 1.5
Libs: -L$stage/dylibs -lEGL
Cflags: -I$angle_inc
EOF
cat >"$pkgconfig/glesv2.pc" <<EOF
Name: glesv2
Description: ANGLE OpenGL ES
Version: 3.0
Libs: -L$stage/dylibs -lGLESv2
Cflags: -I$angle_inc
EOF

# 4. Vulkan-Headers, libepoxy (static), virglrenderer (static).
VULKAN_HEADERS_SHA256=4a078be12bef21cfebc09d878b77a63cff9d68f899254a0b00d0e37ef73e7f7e
LOADER_REVISION=$(manifest vulkan-loader version)
VULKAN_HEADERS_URL="https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/$LOADER_REVISION.tar.gz"
EPOXY_REVISION=$(manifest libepoxy version)
EPOXY_URL=$(manifest libepoxy source.url)
EPOXY_SHA256=$(manifest libepoxy source.sha256)
VIRGL_REVISION=$(manifest virglrenderer version)
VIRGL_URL=$(manifest virglrenderer source.url)
VIRGL_SHA256=$(manifest virglrenderer source.sha256)
VENUS_REVISION=$(manifest venus-protocol version)
VENUS_URL=$(manifest venus-protocol source.url)
DXN_REVISION=$(manifest directx-native version)
DXN_URL=$(manifest directx-native source.url)
DXN_SHA256=$(manifest directx-native source.sha256)

rm -rf "$work/build" "$work/prefix"

fetch "$VULKAN_HEADERS_URL" "Vulkan-Headers-$LOADER_REVISION.tar.gz" "$VULKAN_HEADERS_SHA256"
unpack vulkan-headers "Vulkan-Headers-$LOADER_REVISION.tar.gz"
step "installing Vulkan-Headers $LOADER_REVISION"
logged vk-headers-setup cmake -S "$work/source/vulkan-headers" -B "$work/build/vulkan-headers" -G Ninja \
    -DCMAKE_INSTALL_PREFIX="$work/prefix" -DVULKAN_HEADERS_ENABLE_MODULE=OFF -DVULKAN_HEADERS_ENABLE_TESTS=OFF
logged vk-headers-install cmake --install "$work/build/vulkan-headers"

fetch "$EPOXY_URL" "libepoxy-$EPOXY_REVISION.tar.gz" "$EPOXY_SHA256"
unpack libepoxy "libepoxy-$EPOXY_REVISION.tar.gz"
step "building libepoxy $EPOXY_REVISION"
logged epoxy-setup env PKG_CONFIG_LIBDIR="$pkgconfig" meson setup "$work/build/libepoxy" "$work/source/libepoxy" \
    --prefix "$work/prefix" --libdir lib --buildtype release --default-library static \
    -Degl=yes -Dglx=no -Dx11=false -Dtests=false -Ddocs=false
logged epoxy-install meson install -C "$work/build/libepoxy"

fetch "$VIRGL_URL" "virglrenderer-$VIRGL_REVISION.tar.gz" "$VIRGL_SHA256"
unpack virglrenderer "virglrenderer-$VIRGL_REVISION.tar.gz"
subproject() {
    folder=$(sed -n 's/^directory *= *//p' "$work/source/virglrenderer/subprojects/$1.wrap")
    [ -n "$folder" ] || fail "virglrenderer $1.wrap names no directory"
    unpack "$1" "$2" "$work/source/virglrenderer/subprojects/$folder"
}
case "$VENUS_URL" in
    *'/-/'*) venus_git="${VENUS_URL%%/-/*}.git" ;;
    *) fail "venus-protocol source.url must be a GitLab tree URL containing '/-/': $VENUS_URL" ;;
esac
step "fetching venus-protocol $VENUS_REVISION"
venus_archive="venus-protocol-$VENUS_REVISION.tar.gz"
venus_clone="$work/downloads/venus-protocol-$VENUS_REVISION.git"
rm -rf "$venus_clone"
git init --quiet --bare "$venus_clone" || fail "git init failed for venus-protocol"
git -C "$venus_clone" -c maintenance.auto=false fetch --quiet --depth 1 "$venus_git" "$VENUS_REVISION" ||
    fail "$venus_git does not have commit $VENUS_REVISION"
[ "$(git -C "$venus_clone" rev-parse FETCH_HEAD)" = "$VENUS_REVISION" ] ||
    fail "$venus_git returned a different commit than $VENUS_REVISION"
rm -f "$work/downloads/$venus_archive"
git -C "$venus_clone" archive --prefix "venus-protocol-$VENUS_REVISION/" --output "$work/downloads/$venus_archive" "$VENUS_REVISION" ||
    fail "git archive failed for venus-protocol $VENUS_REVISION"
rm -rf "$venus_clone"
subproject venus-protocol "$venus_archive"
fetch "$DXN_URL" "directx-native-$DXN_REVISION.tar.gz" "$DXN_SHA256"
subproject directx-native "directx-native-$DXN_REVISION.tar.gz"

step "building virglrenderer $VIRGL_REVISION (static)"
logged virgl-setup env PKG_CONFIG_LIBDIR="$work/prefix/lib/pkgconfig:$pkgconfig" meson setup \
    "$work/build/virglrenderer" "$work/source/virglrenderer" --prefix /var/empty --buildtype release \
    --default-library static --wrap-mode nodownload -Dplatforms=egl -Dvenus=true -Ddirect3d=true \
    -Drender-server-mode=process -Drender-server-worker=process '-Ddrm-renderers=[]' -Dvideo=false -Dtests=false \
    -Dfuzzer=false -Dtracing=none
logged virgl-compile meson compile -C "$work/build/virglrenderer" virglrenderer

step "packaging CVirgl.xcframework"
/usr/bin/libtool -static -no_warning_for_no_symbols -o "$stage/libCVirgl.a" \
    "$work/build/virglrenderer/src/libvirglrenderer.a" "$work/prefix/lib/libepoxy.a"
cp "$work/source/virglrenderer/src/virglrenderer.h" "$work/build/virglrenderer/src/virgl-version.h" "$stage/headers/"
cp "$work/prefix/include/epoxy/"*.h "$stage/headers/epoxy/"
cp -R "$angle_inc/EGL" "$angle_inc/KHR" "$angle_inc/GLES2" "$angle_inc/GLES3" "$stage/headers/"
mkdir -p "$stage/headers/vulkan" "$stage/headers/vk_video" "$stage/headers/CVirgl" "$stage/headers/CVulkan"
cp "$work/prefix/include/vulkan/vk_platform.h" "$work/prefix/include/vulkan/vulkan_core.h" "$stage/headers/vulkan/"
cp "$work/prefix/include/vk_video/"*.h "$stage/headers/vk_video/"
cat >"$stage/headers/CVirgl/module.modulemap" <<'EOF'
module CVirgl {
    header "../virglrenderer.h"
    export *
}
EOF
cat >"$stage/headers/CVulkan/module.modulemap" <<'EOF'
module CVulkan {
    header "../vulkan/vulkan_core.h"
    export *
}
EOF
logged xcf-CVirgl xcodebuild -create-xcframework -library "$stage/libCVirgl.a" -headers "$stage/headers" \
    -output "$stage/CVirgl.xcframework"

for bundle in libEGL.xcframework libGLESv2.xcframework libvulkan.xcframework libvulkan_kosmickrisp.xcframework \
    libdxmt-native.xcframework RenderServer CVirgl.xcframework; do
    rm -rf "${frameworks:?}/$bundle"
    mv "$stage/$bundle" "$frameworks/$bundle"
done

step "ready: $frameworks"
