#!/usr/bin/env bash
# pes13-nx builder helper: sets up a writable stage at /work/src_stage backed by symlinks into /src (read-only),
# so codegen, post_codegen, shader generation, and Switch CMake see the exact expected relative layout without
# ever modifying the user's git repository.
set -euo pipefail

SRC=/src
STAGE=/work/src_stage

mkdir -p "$STAGE/app/assets" "$STAGE/app/generated" "$STAGE/app/out/renut_switch" \
         "$STAGE/out/deko3d_tools/spirv-cross-build" "$STAGE/out/deko3d_tools/uam-build" \
         "$STAGE/game/xex_eu"

# Top-level symlinks (skip directories we manage as writable)
for entry in "$SRC"/*; do
    name="$(basename "$entry")"
    case "$name" in
        app|out|game|build|local) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/$name"
done

# app/ symlinks (skip generated, assets, out)
for entry in "$SRC/app"/*; do
    name="$(basename "$entry")"
    case "$name" in
        generated|assets|out) continue ;;
    esac
    ln -sfn "$entry" "$STAGE/app/$name"
done

# Symlink host shader tools into stage/out/deko3d_tools/ where tools/deko3d_shaders.py expects them
if [ -x /usr/bin/spirv-cross ]; then
    ln -sfn /usr/bin/spirv-cross "$STAGE/out/deko3d_tools/spirv-cross-build/spirv-cross"
fi
if [ -x /work/host-tools/uam-build/uam ]; then
    ln -sfn /work/host-tools/uam-build/uam "$STAGE/out/deko3d_tools/uam-build/uam"
fi
