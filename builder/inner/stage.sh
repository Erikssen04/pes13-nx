#!/usr/bin/env bash
# pes13-nx builder helper: sets up a writable stage at /work/src_stage backed by symlinks into /src (read-only),
# so codegen, post_codegen, shader generation, and Switch CMake see the exact expected relative layout without
# ever modifying the user's git repository.
set -euo pipefail

SRC=/src
STAGE=/work/src_stage

mkdir -p "$STAGE/app/assets" "$STAGE/app/generated" "$STAGE/app/out/renut_switch" \
         "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/bin/x64" \
         "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/lib/x64" \
         "$STAGE/sdk/out" \
         "$STAGE/out/deko3d_tools/spirv-cross-build" "$STAGE/out/deko3d_tools/uam-build" \
         "$STAGE/out/glslang/StandAlone" \
         "$STAGE/game/xex_eu"

# Windows Docker bind mounts without Developer Mode reject symlinks (EPERM: Operation not permitted).
# Detect symlink support once and fall back to dereferenced copy/update when symlinks are disallowed.
CAN_SYMLINK=0
rm -f "$STAGE/.symlink_test"
# PES13_STAGE_COPY=1 (Windows, macOS: the stage is in a Docker volume): copy too, a link would read every header through
# the slow bind mount of /src again.
if [ "${PES13_STAGE_COPY:-0}" != "1" ] && ln -sfn "$SRC/app" "$STAGE/.symlink_test" 2>/dev/null; then
    CAN_SYMLINK=1
    rm -f "$STAGE/.symlink_test"
fi

stage_entry() {
    local src="$1"
    local dst="$2"
    [ -e "$src" ] || return 0
    if [ "$CAN_SYMLINK" = "1" ]; then
        ln -sfn "$src" "$dst"
    elif [ -d "$src" ]; then
        [ -L "$dst" ] && rm -f "$dst"
        mkdir -p "$dst"
        # Sixteen copies at a time: through a Windows or macOS bind mount almost all the time is waiting for each file.
        (cd "$src" && find -L . -type d -print0) | (cd "$dst" && xargs -0 -r mkdir -p)
        (cd "$src" && find -L . -type f -print0 | xargs -0 -r -P 16 -n 32 cp -Lu --parents -t "$dst")
    else
        [ -L "$dst" ] && rm -f "$dst"
        cp -fLu "$src" "$dst"
    fi
}

# The sources of /src. The tools further down are staged every time: each image brings its own.
stage_sources() {
    # Top-level entries (skip directories we manage as writable or that are unused in container builds)
    for entry in "$SRC"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            app|sdk|out|game|build|local|references|nx|builder) continue ;;
        esac
        stage_entry "$entry" "$STAGE/$name"
    done

    # sdk/ entries (skip out)
    for entry in "$SRC/sdk"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            out) continue ;;
        esac
        stage_entry "$entry" "$STAGE/sdk/$name"
    done

    # app/ entries (skip generated, assets, out, thirdparty)
    for entry in "$SRC/app"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            generated|assets|out|thirdparty) continue ;;
        esac
        stage_entry "$entry" "$STAGE/app/$name"
    done

    # app/thirdparty entries (stage reblue-XenosRecomp so dxc-bin gets Linux DXC)
    for entry in "$SRC/app/thirdparty"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            reblue-XenosRecomp) continue ;;
        esac
        stage_entry "$entry" "$STAGE/app/thirdparty/$name"
    done

    for entry in "$SRC/app/thirdparty/reblue-XenosRecomp"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            thirdparty) continue ;;
        esac
        stage_entry "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/$name"
    done

    for entry in "$SRC/app/thirdparty/reblue-XenosRecomp/thirdparty"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            dxc-bin) continue ;;
        esac
        stage_entry "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/$name"
    done

    for entry in "$SRC/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin"/*; do
        [ -e "$entry" ] || continue
        name="$(basename "$entry")"
        case "$name" in
            bin|lib) continue ;;
        esac
        stage_entry "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/$name"
    done
}
[ "${PES13_STAGE_TOOLS_ONLY:-0}" = "1" ] || stage_sources

# Stage Linux DXC binaries from /opt/dxc into staged dxc-bin
DXC_BIN_DST="$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/bin/x64"
DXC_LIB_DST="$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/lib/x64"
if [ -x /opt/dxc/bin/dxc ]; then
    stage_entry /opt/dxc/bin/dxc "$DXC_BIN_DST/dxc-linux"
    stage_entry /opt/dxc/bin/dxc "$DXC_BIN_DST/dxc"
fi
if [ -f /opt/dxc/lib/libdxcompiler.so ]; then
    stage_entry /opt/dxc/lib/libdxcompiler.so "$DXC_LIB_DST/libdxcompiler.so"
    for extra_so in /opt/dxc/lib/libdxcompiler.so.*; do
        [ -e "$extra_so" ] && stage_entry "$extra_so" "$DXC_LIB_DST/$(basename "$extra_so")"
    done
fi

# Stage host shader tools into stage/out/deko3d_tools/ where tools/deko3d_shaders.py expects them
if [ -x /usr/bin/spirv-cross ]; then
    stage_entry /usr/bin/spirv-cross "$STAGE/out/deko3d_tools/spirv-cross-build/spirv-cross"
fi
if [ -x /work/host-tools/uam-build/uam ]; then
    stage_entry /work/host-tools/uam-build/uam "$STAGE/out/deko3d_tools/uam-build/uam"
fi
if [ -x /usr/bin/glslangValidator ]; then
    stage_entry /usr/bin/glslangValidator "$STAGE/out/glslang/StandAlone/glslangValidator"
    stage_entry /usr/bin/glslangValidator "$STAGE/out/glslang/StandAlone/glslangValidator.exe"
fi
