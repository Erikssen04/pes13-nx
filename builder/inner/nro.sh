#!/usr/bin/env bash
# pes13-nx builder, Switch step (inside pes13-nx-devkit:1):
# Compiles pes13-nx.nro (renut.nro) with devkitA64 (LTO, IN_PLACE=ON, GUARD_FORMS=OFF; PGO if pgo-inplace/ exists),
# then validates the resulting ELF with tools/tests/exception_entry_reach_test.py.
set -euo pipefail

SRC=/src
WORK=/work
STAGE=/work/src_stage
BUILD_DIR="$WORK/build-nro"

export DEVKITPRO=/opt/devkitpro
export PATH="/opt/devkitpro/devkitA64/bin:/opt/devkitpro/tools/bin:$PATH"

# Refresh the stage: the tools of this image, and the sources unless host_and_gen.sh has just copied them (stage.fresh)
tr -d '\r' < "$SRC/builder/inner/stage.sh" > /tmp/stage.sh
if [ -f "$WORK/stage.fresh" ]; then
    rm -f "$WORK/stage.fresh"
    PES13_STAGE_TOOLS_ONLY=1 bash /tmp/stage.sh
else
    bash /tmp/stage.sh
fi

# Limit parallel jobs by container RAM (~1.5 GB per job: a hot shard takes about 1 GB, draw.cpp several)
mem_kb="$(awk '/MemTotal/ {print $2}' /proc/meminfo)"
if [ "$mem_kb" -lt 6000000 ]; then
    echo "WARNING: Docker only has $(( mem_kb / 1048576 )) GB RAM. At least 8 GB is recommended (Docker Desktop -> Settings -> Resources)."
fi
jobs_mem=$(( mem_kb / 1572864 ))
[ "$jobs_mem" -ge 1 ] || jobs_mem=1
JOBS="${PES13_JOBS:-$(nproc)}"
[ "$JOBS" -le "$jobs_mem" ] || JOBS=$jobs_mem

[ -f "$STAGE/app/generated/renut_init.cpp" ] || { echo "ERROR: generated code missing (host step did not finish)." >&2; exit 1; }
[ -f "$STAGE/app/out/renut_switch/shader_cache_switch.cpp" ] || { echo "ERROR: shader cache missing." >&2; exit 1; }

# An optional PGO profile: pgo-inplace.tgz in the root of the repository (never in git, see .gitignore). The container always
# builds at /work/src_stage, the path GCC looks for in a profile, so one recorded by any builder run fits all of them.
# PES13_PGO=off builds without it, PES13_PGO=generate makes the instrumented build that records a new one.
if [ -f "$SRC/pgo-inplace.tgz" ] && ! cmp -s "$SRC/pgo-inplace.tgz" "$WORK/pgo-inplace.used.tgz"; then
    rm -rf "$STAGE/pgo-inplace"
    tar -C "$STAGE" -xzf "$SRC/pgo-inplace.tgz"
    cp "$SRC/pgo-inplace.tgz" "$WORK/pgo-inplace.used.tgz"
fi
if [ -z "${PES13_PGO:-}" ] && ls "$STAGE"/pgo-inplace/*.gcda >/dev/null 2>&1; then PES13_PGO=use; fi
PGO_FLAG="-DBANJO_PGO=${PES13_PGO:-off}"

ICON_ARGS=()
if [ -f "$WORK/icon.jpg" ]; then
    ICON_ARGS=(-DRENUT_ICON="$WORK/icon.jpg")
fi

echo "[4/6] Compiling pes13-nx.nro with devkitA64 ($JOBS jobs, LTO=ON, ${PGO_FLAG#-D}; first build takes 30-60 min)..."
t0="$(date +%s)"

if [ ! -f "$BUILD_DIR/CMakeCache.txt" ]; then
    cmake -S "$STAGE/app" -B "$BUILD_DIR" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TOOLCHAIN_FILE="$STAGE/tools/switch/cmake/switch-devkitA64.cmake" \
        -DREXSDK_DIR="$STAGE/sdk" \
        -DPYTHON_EXECUTABLE=/usr/bin/python3 \
        -DPython3_EXECUTABLE=/usr/bin/python3 \
        -DBANJO_DEKO3D_SPIRV_CROSS=/usr/bin/spirv-cross \
        -DBANJO_DEKO3D_UAM="$WORK/host-tools/uam-build/uam" \
        -DSASRT_HOT_IN_PLACE=ON \
        -DSASRT_HOT_GUARD_FORMS=OFF \
        -DBANJO_SWITCH_LTO=ON \
        -DBANJO_SWITCH_LTO_JOBS="$JOBS" \
        "$PGO_FLAG" \
        "${ICON_ARGS[@]}" > "$WORK/cmake-nro.log" 2>&1 || {
            tail -n 40 "$WORK/cmake-nro.log" >&2
            echo "ERROR: CMake configure failed (full log: cmake-nro.log in the build cache)" >&2
            exit 1
        }
elif [ -f "$WORK/icon.jpg" ]; then
    cmake -DRENUT_ICON="$WORK/icon.jpg" "$BUILD_DIR" >/dev/null
fi

cmake --build "$BUILD_DIR" -j "$JOBS" > "$WORK/build-nro.log" 2>&1 || {
    tail -n 40 "$WORK/build-nro.log" >&2
    echo "ERROR: the .nro build failed (full log: build-nro.log in the build cache)" >&2
    exit 1
}

[ -f "$BUILD_DIR/renut.nro" ] || { echo "ERROR: build finished without producing $BUILD_DIR/renut.nro" >&2; exit 1; }
if [ -f "$BUILD_DIR/renut" ]; then
    python3 "$STAGE/tools/tests/exception_entry_reach_test.py" "$BUILD_DIR/renut"
fi

# The folder of this build may be a Docker volume: the host takes the NRO from the build cache itself.
cp -f "$BUILD_DIR/renut.nro" "$WORK/pes13-nx.nro"
echo "  pes13-nx.nro: $(stat -c%s "$BUILD_DIR/renut.nro") bytes, $(( $(date +%s) - t0 )) s"
