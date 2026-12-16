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

# Top-level symlinks (skip directories we manage as writable)
for entry in "$SRC"/*; do
    name="$(basename "$entry")"
    case "$name" in
        app|sdk|out|game|build|local) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/$name"
done

# sdk/ symlinks (skip out)
for entry in "$SRC/sdk"/*; do
    name="$(basename "$entry")"
    case "$name" in
        out) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/sdk/$name"
done

# app/ symlinks (skip generated, assets, out, thirdparty)
for entry in "$SRC/app"/*; do
    name="$(basename "$entry")"
    case "$name" in
        generated|assets|out|thirdparty) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/$name"
done

# app/thirdparty symlinks (stage reblue-XenosRecomp so dxc-bin gets Linux DXC)
for entry in "$SRC/app/thirdparty"/*; do
    name="$(basename "$entry")"
    case "$name" in
        reblue-XenosRecomp) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/thirdparty/$name"
done

for entry in "$SRC/app/thirdparty/reblue-XenosRecomp"/*; do
    name="$(basename "$entry")"
    case "$name" in
        thirdparty) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/$name"
done

for entry in "$SRC/app/thirdparty/reblue-XenosRecomp/thirdparty"/*; do
    name="$(basename "$entry")"
    case "$name" in
        dxc-bin) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/$name"
done

for entry in "$SRC/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin"/*; do
    name="$(basename "$entry")"
    case "$name" in
        bin|lib) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/$name"
done

# Link Linux DXC binaries from /opt/dxc into staged dxc-bin
DXC_BIN_DST="$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/bin/x64"
DXC_LIB_DST="$STAGE/app/thirdparty/reblue-XenosRecomp/thirdparty/dxc-bin/lib/x64"
if [ -x /opt/dxc/bin/dxc ]; then
    ln -sfn /opt/dxc/bin/dxc "$DXC_BIN_DST/dxc-linux"
    ln -sfn /opt/dxc/bin/dxc "$DXC_BIN_DST/dxc"
fi
if [ -f /opt/dxc/lib/libdxcompiler.so ]; then
    ln -sfn /opt/dxc/lib/libdxcompiler.so "$DXC_LIB_DST/libdxcompiler.so"
    for extra_so in /opt/dxc/lib/libdxcompiler.so.*; do
        [ -e "$extra_so" ] && ln -sfn "$extra_so" "$DXC_LIB_DST/$(basename "$extra_so")"
    done
fi

# Symlink host shader tools into stage/out/deko3d_tools/ where tools/deko3d_shaders.py expects them
if [ -x /usr/bin/spirv-cross ]; then
    ln -sfn /usr/bin/spirv-cross "$STAGE/out/deko3d_tools/spirv-cross-build/spirv-cross"
fi
if [ -x /work/host-tools/uam-build/uam ]; then
    ln -sfn /work/host-tools/uam-build/uam "$STAGE/out/deko3d_tools/uam-build/uam"
fi
if [ -x /usr/bin/glslangValidator ]; then
    ln -sfn /usr/bin/glslangValidator "$STAGE/out/glslang/StandAlone/glslangValidator"
    ln -sfn /usr/bin/glslangValidator "$STAGE/out/glslang/StandAlone/glslangValidator.exe"
fi
