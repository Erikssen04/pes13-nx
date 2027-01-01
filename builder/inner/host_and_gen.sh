#!/usr/bin/env bash
# pes13-nx builder, host step (inside pes13-nx-tools:1):
#   1. Extract/verify base PES 2013 EU or USA ROM (SHA-256 check) + optional extra-region commentary/text + icon
#   2. Build host tools into /work/host-tools (rexglue, XenosRecomp, uam, zxcb_pack)
#   3. Run PowerPC -> C++ codegen (rexglue + post_codegen.py) into /work/src_stage/app/generated
#   4. Generate deko3d shader cache & GLSL package into /work/src_stage/app/out/renut_switch
#   5. Optional selective lossless ZXC (.lz4b) compression for dt*.img into /work/packed
set -euo pipefail

SRC=/src
WORK=/work
STAGE=/work/src_stage
JOBS="${PES13_JOBS:-$(nproc)}"
COMPRESS="${PES13_COMPRESS:-auto}"
SKIP_CODEGEN="${PES13_SKIP_CODEGEN:-0}"
GAME_IS_ISO="${PES13_GAME_IS_ISO:-0}"
EXTRA_LANG_COUNT="${PES13_EXTRA_LANG_COUNT:-0}"

# Prepare writable stage backed by read-only /src
rm -f "$WORK/stage.fresh"
tr -d '\r' < "$SRC/builder/inner/stage.sh" > /tmp/stage.sh
bash /tmp/stage.sh

# ---------------------------------------------------------------------------------------------------------------
# 1. Verify / extract base game files (EU or USA)
# ---------------------------------------------------------------------------------------------------------------
if [ "$GAME_IS_ISO" = "1" ]; then
    GAME_PATH="$WORK/game_files"
    if [ ! -f "$GAME_PATH/default.xex" ]; then
        echo "[1/6] Extracting Xbox 360 ISO into $GAME_PATH..."
        mkdir -p "$GAME_PATH"
        python3 "$SRC/tools/extract_iso.py" /game_in.iso -o "$GAME_PATH"
    else
        echo "[1/6] Using previously extracted game files in $GAME_PATH"
    fi
else
    GAME_PATH="/game_dir"
    echo "[1/6] Checking extracted game folder..."
fi

XEX="$GAME_PATH/default.xex"
[ -f "$XEX" ] || { echo "ERROR: default.xex not found in game source." >&2; exit 1; }

SHA="$(sha256sum "$XEX" | awk '{print tolower($1)}')"
case "$SHA" in
    f1389bcf5ff3f771c9aebcb9ae7d4f45d2fe54127268ba5ded3bf1e5a129a52e)
        REGION_DESC="4B4E084C EU v0.0.0.8" ;;
    905c6211b01dfdc1198e439af16b2075ab498891ddc8d0526c49062c1ad90ada)
        REGION_DESC="4B4E084C USA v0.0.0.3" ;;
    ba0b9ca3d750666fe3a0184e46c4d270d571db2ddda0e708628e7558dbc0a2aa)
        REGION_DESC="4B4E084C EU v0.0.0.14" ;;
    *)
        # Any regional PES 2013 disc whose XEX2 header matches Title ID 4B4E084C and expected PE layout is allowed;
        # the decrypted PE image SHA-256 is verified strictly right after rexglue dumps it.
        if python3 - "$XEX" <<'PYEOF'
import struct, sys
with open(sys.argv[1], 'rb') as fh:
    hdr = fh.read(0x18)
    if len(hdr) < 0x18 or hdr[:4] != b'XEX2':
        sys.exit(1)
    _, _, _, sec_off, opt_cnt = struct.unpack('>4sIIII', hdr[:20]) if False else (hdr[:4], *struct.unpack('>IIII', hdr[4:20]))
    sec_off, opt_cnt = struct.unpack('>II', hdr[0x10:0x18])
    raw = fh.read(opt_cnt * 8)
    opt = dict(struct.unpack_from('>II', raw, i * 8) for i in range(opt_cnt))
    title_id = None
    if 0x00040006 in opt:
        fh.seek(opt[0x00040006])
        info = fh.read(24)
        if len(info) == 24:
            title_id = struct.unpack_from('>I', info, 12)[0]
    entry = opt.get(0x00010100)
    fh.seek(sec_off + 4)
    img_sz = struct.unpack('>I', fh.read(4))[0]
    sys.exit(0 if (title_id == 0x4B4E084C and entry == 0x82A0B840 and img_sz == 26673152) else 1)
PYEOF
        then
            REGION_DESC="4B4E084C (other regional edition, XEX SHA-256 $SHA)"
        else
            echo "ERROR: default.xex SHA-256 is $SHA and XEX2 metadata does not match PES 2013 Xbox 360 (Title ID 4B4E084C, 26,673,152 B image)." >&2
            exit 1
        fi ;;
esac
echo "  default.xex OK ($REGION_DESC)"

cp -f "$XEX" "$STAGE/app/assets/default.xex"
cp -f "$XEX" "$STAGE/game/xex_eu/default.xex"

# Optional extra-region commentary (dt00_*.img) & text (dt05_*.img)
EXTRA_STAGE="$WORK/extra_lang"
rm -rf "$EXTRA_STAGE"
mkdir -p "$EXTRA_STAGE"
if [ "$EXTRA_LANG_COUNT" -gt 0 ]; then
    python3 - "$SRC/tools" "$GAME_PATH" "$EXTRA_STAGE" "$EXTRA_LANG_COUNT" <<'PYEOF'
import os, re, shutil, sys
sys.path.insert(0, sys.argv[1])
import extract_iso

base_dir, out_dir, count = sys.argv[2], sys.argv[3], int(sys.argv[4])
base_names = {f.lower() for f in os.listdir(base_dir) if re.match(r'^dt0[05]_[a-z]\.img$', f, re.I)}
pat = re.compile(r'^dt0[05]_[a-z]\.img$', re.I)

for idx in range(count):
    mount = f"/extra_{idx}"
    if os.path.isfile(mount):
        print(f"  Extracting commentary/text from extra ISO #{idx + 1}...")
        with open(mount, 'rb') as fh:
            base, _ = extract_iso.find_partition(fh)
            root_sector, root_size = extract_iso.read_volume_descriptor(fh, base)
            for path, entry in extract_iso.walk(fh, base, root_sector, root_size):
                if entry['is_dir']:
                    continue
                name = os.path.basename(path)
                if pat.match(name) and name.lower() not in base_names:
                    dst = os.path.join(out_dir, name)
                    if not (os.path.exists(dst) and os.path.getsize(dst) == entry['size']):
                        print(f"    extracting {name} ({entry['size'] / 1048576:.1f} MB)...")
                        extract_iso.extract_file(fh, base, entry, dst)
                    base_names.add(name.lower())
    elif os.path.isdir(mount):
        print(f"  Scanning extra language folder #{idx + 1}...")
        for f in sorted(os.listdir(mount)):
            full = os.path.join(mount, f)
            if not os.path.isfile(full):
                continue
            key = re.sub(r'\.lz4b$', '', f.lower())
            if pat.match(key) and key not in base_names:
                shutil.copy2(full, os.path.join(out_dir, f))
                base_names.add(key)
PYEOF
fi

# ---------------------------------------------------------------------------------------------------------------
# 2. Optional custom icon (converted to 256x256 JPEG)
# ---------------------------------------------------------------------------------------------------------------
if [ -f "$WORK/icon.in" ]; then
    echo "[2/6] Preparing 256x256 JPEG icon..."
    python3 - "$WORK/icon.in" "$WORK/icon.jpg" <<'PYEOF'
import sys
from PIL import Image, ImageOps
im = Image.open(sys.argv[1]).convert('RGB')
im = ImageOps.fit(im, (256, 256), Image.Resampling.LANCZOS)
im.save(sys.argv[2], 'JPEG', quality=92)
PYEOF
else
    echo "[2/6] Icon: default (no custom icon selected)"
fi

# ---------------------------------------------------------------------------------------------------------------
# 3. Host tools (rexglue, XenosRecomp, uam, zxcb_pack) + Codegen + post_codegen
# ---------------------------------------------------------------------------------------------------------------
TOOLS_DIR="$WORK/host-tools"
mkdir -p "$TOOLS_DIR"

REXGLUE="$STAGE/sdk/out/linux-amd64/rexglue"
if [ ! -x "$REXGLUE" ]; then
    echo "[3/6] Building host rexglue (first run only)..."
    cmake -S "$STAGE/sdk" -B "$TOOLS_DIR/rexglue-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=clang \
        -DCMAKE_CXX_COMPILER=clang++ \
        -DCMAKE_C_FLAGS="-mssse3 -msse4.1" \
        -DCMAKE_CXX_FLAGS="-mssse3 -msse4.1" \
        -DREXGLUE_ENABLE_TRACY=OFF > "$WORK/rexglue-cmake.log" 2>&1 || {
            tail -n 30 "$WORK/rexglue-cmake.log" >&2
            exit 1
        }
    cmake --build "$TOOLS_DIR/rexglue-build" --target rexglue -j "$JOBS" > "$WORK/rexglue-build.log" 2>&1 || {
        tail -n 30 "$WORK/rexglue-build.log" >&2
        exit 1
    }
    tail -n 3 "$WORK/rexglue-build.log"
fi
[ -x "$REXGLUE" ] || REXGLUE="$(find "$STAGE/sdk/out" "$TOOLS_DIR/rexglue-build" -maxdepth 4 -type f -name rexglue -executable 2>/dev/null | head -n 1)"
[ -x "$REXGLUE" ] || { echo "ERROR: rexglue binary not found after build." >&2; exit 1; }

XENOS="$TOOLS_DIR/xenos-build/XenosRecomp/XenosRecomp"
if [ ! -x "$XENOS" ]; then
    echo "  Building host XenosRecomp (first run only)..."
    cmake -S "$STAGE/app/thirdparty/reblue-XenosRecomp" -B "$TOOLS_DIR/xenos-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=clang \
        -DCMAKE_CXX_COMPILER=clang++ \
        -DXENOS_RECOMP_RENUT=ON > "$WORK/xenos-cmake.log" 2>&1 || {
            tail -n 30 "$WORK/xenos-cmake.log" >&2
            exit 1
        }
    cmake --build "$TOOLS_DIR/xenos-build" --target XenosRecomp -j "$JOBS" > "$WORK/xenos-build.log" 2>&1 || {
        tail -n 30 "$WORK/xenos-build.log" >&2
        exit 1
    }
    tail -n 3 "$WORK/xenos-build.log"
fi
[ -x "$XENOS" ] || { echo "ERROR: XenosRecomp binary not found after build." >&2; exit 1; }

UAM="$TOOLS_DIR/uam-build/uam"
if [ ! -x "$UAM" ]; then
    echo "  Building host uam (first run only)..."
    cmake -S "$SRC/app/thirdparty/uam" -B "$TOOLS_DIR/uam-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_EXE_LINKER_FLAGS="-static" > "$WORK/uam-cmake.log" 2>&1 || {
            tail -n 30 "$WORK/uam-cmake.log" >&2
            exit 1
        }
    cmake --build "$TOOLS_DIR/uam-build" --target uam_tool -j "$JOBS" > "$WORK/uam-build.log" 2>&1 || {
        tail -n 30 "$WORK/uam-build.log" >&2
        exit 1
    }
    tail -n 3 "$WORK/uam-build.log"
fi
[ -x "$UAM" ] || { echo "ERROR: uam binary not found after build." >&2; exit 1; }
ln -sfn "$UAM" "$STAGE/out/deko3d_tools/uam-build/uam" 2>/dev/null || cp -f "$UAM" "$STAGE/out/deko3d_tools/uam-build/uam"

CODEGEN_STAMP="$( (echo "$SHA"
    cat "$SRC/app/renut_config.toml" "$SRC/app/renut_manifest.toml" "$SRC/app/overrides.toml" \
        "$SRC/app/config/renut_funcs.toml" "$SRC/app/config/renut_hooks.toml" \
        "$SRC"/tools/*.py "$(command -v retoques || true)" 2>/dev/null) | sha256sum | awk '{print $1}' )"

if [ "$SKIP_CODEGEN" = "1" ] && [ -f "$STAGE/app/generated/renut_init.cpp" ]; then
    echo "[3/6] Codegen: skipped (--skip-codegen)"
elif [ -f "$STAGE/app/generated/.stamp" ] && [ "$(cat "$STAGE/app/generated/.stamp")" = "$CODEGEN_STAMP" ] \
     && [ -f "$STAGE/app/generated/renut_init.cpp" ] && [ -f "$STAGE/out/renut_image.bin" ]; then
    echo "[3/6] Codegen: up to date (cached)"
else
    echo "[3/6] Running PowerPC -> C++ codegen and post_codegen..."
    (cd "$STAGE/app" && REXGLUE_DUMP_IMAGE="$STAGE/out/renut_image.bin" \
        "$REXGLUE" codegen --ignore-stamp renut_manifest.toml > "$WORK/codegen.log" 2>&1) || {
        tail -n 30 "$WORK/codegen.log" >&2
        echo "ERROR: rexglue codegen failed (see $WORK/codegen.log)" >&2
        exit 1
    }
    tail -n 4 "$WORK/codegen.log"
    IMG_PE_SHA="$(sha256sum "$STAGE/out/renut_image.bin" | awk '{print tolower($1)}')"
    EXPECTED_PE_SHA="0997a56d38f52728fb01c922c143dea929eb6506d1388e11b2eae07f6da80124"
    if [ "$IMG_PE_SHA" != "$EXPECTED_PE_SHA" ]; then
        echo "ERROR: decrypted PE image SHA-256 is $IMG_PE_SHA (expected $EXPECTED_PE_SHA). Unsupported PES 2013 executable build." >&2
        exit 1
    fi
    echo "  Decrypted PE image SHA-256 OK ($IMG_PE_SHA)"
    (cd "$STAGE" && python3 "$STAGE/tools/post_codegen.py")
    echo "$CODEGEN_STAMP" > "$STAGE/app/generated/.stamp"
fi

# ---------------------------------------------------------------------------------------------------------------
# 4. Generate deko3d shaders & shader_cache_switch.cpp (cached by renut_image.bin hash)
# ---------------------------------------------------------------------------------------------------------------
IMG_SHA="$(sha256sum "$STAGE/out/renut_image.bin" | awk '{print $1}')"
SHADER_OUT="$STAGE/app/out/renut_switch"
if [ -f "$SHADER_OUT/.stamp" ] && [ "$(cat "$SHADER_OUT/.stamp")" = "$IMG_SHA" ] \
   && [ -f "$SHADER_OUT/shader_cache_switch.cpp" ] && [ -f "$SHADER_OUT/deko3d_glsl_switch.cpp" ]; then
    echo "  Shaders: up to date (cached)"
else
    echo "  Generating deko3d shader cache from default.xex (first run only)..."
    SW="$WORK/shaders"
    rm -rf "$SW/early_alpha_hlsl" "$SW/spirv" "$SW/dump" "$SW/pc_stub"
    mkdir -p "$SW/early_alpha_hlsl" "$SW/spirv" "$SW/dump" "$SW/pc_stub/renut_gpu"
    COMMON="$SRC/app/thirdparty/reblue-XenosRecomp/XenosRecomp/shader_common.h"
    DXC_LIB="/opt/dxc/lib"

    SCAN_ARGS=()
    for cand in "$GAME_PATH/dt04.img" "$GAME_PATH/DT04.IMG"; do
        [ -f "$cand" ] && SCAN_ARGS+=(--scan "$cand") && break
    done
    python3 "$STAGE/tools/renut_shader_dump.py" --image "$STAGE/out/renut_image.bin" "${SCAN_ARGS[@]}" --out "$SW/dump"
    LD_LIBRARY_PATH="$DXC_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        BANJO_HLSL_DUMP_ONLY=1 "$XENOS" "$SW/dump" "$SW/early_alpha_pass1.cpp" "$COMMON" "$SW/early_alpha_hlsl" \
        > "$WORK/xenos_pass1.log" 2>&1
    python3 "$STAGE/tools/renut_early_alpha.py" "$SW/early_alpha_hlsl"
    python3 "$STAGE/tools/pgr3_no_fallthrough.py" "$SW/early_alpha_hlsl" \
        --hash-file "$STAGE/tools/pgr3_no_fallthrough_hashes.txt"
    LD_LIBRARY_PATH="$DXC_LIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        BANJO_HLSL_OVERRIDE="$SW/early_alpha_hlsl" BANJO_DEKO3D_SPIRV_DIR="$SW/spirv" \
        "$XENOS" "$SW/dump" "$SW/pc_stub/renut_gpu/shader_cache.cpp" "$COMMON" \
        > "$WORK/xenos_pass2.log" 2>&1
    (cd "$STAGE" && python3 "$STAGE/tools/deko3d_shaders.py" --spirv "$SW/spirv" --out "$SW" --jobs "$JOBS")
    (cd "$STAGE" && python3 "$STAGE/tools/deko3d_glsl_opt.py" --in "$SW/glsl" --out "$SW/glsl_opt")
    (cd "$STAGE" && python3 "$STAGE/tools/deko3d_shader_package.py" --glsl "$SW/glsl_opt" --out "$SHADER_OUT")
    (cd "$STAGE" && python3 "$STAGE/tools/renut_switch_shader_cache.py" --pc "$SW/pc_stub")
    echo "$IMG_SHA" > "$SHADER_OUT/.stamp"
fi

# ---------------------------------------------------------------------------------------------------------------
# 5. Optional selective lossless ZXC (.lz4b) compression for dt*.img (threshold >= 8% savings)
# ---------------------------------------------------------------------------------------------------------------
PACKED_DIR="$WORK/packed"
mkdir -p "$PACKED_DIR"
if [ "$COMPRESS" = "auto" ]; then
    echo "[5/6] Selective lossless ZXC (.lz4b) compression for dt*.img (threshold >= 8% savings)..."
    ZXCB="$TOOLS_DIR/zxcb_pack"
    if [ ! -x "$ZXCB" ]; then
        echo "  Building host zxcb_pack..."
        LZ4_DIR="$SRC/app/thirdparty/reblue-XenosRecomp/thirdparty/smol-v/testing/external/lz4"
        clang++ -O2 -pthread -D_FILE_OFFSET_BITS=64 \
            -DZXC_STATIC_DEFINE -DZXC_ONLY_DEFAULT -DZXC_FUNCTION_SUFFIX=_default \
            -I"$SRC/sdk/thirdparty/zxc/include" \
            -I"$SRC/sdk/thirdparty/zxc/src/lib" \
            -I"$SRC/sdk/thirdparty/zxc/src/lib/vendors" \
            -x c \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_common.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_pivco_tables.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_dict.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_dispatch.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_pstream.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_seekable.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_compress.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_decompress.c" \
            "$SRC/sdk/thirdparty/zxc/src/lib/zxc_huffman.c" \
            -I"$LZ4_DIR" "$LZ4_DIR/lz4.c" "$LZ4_DIR/lz4hc.c" \
            -x c++ "$SRC/tools/zxcb_pack.cpp" \
            -o "$ZXCB"
    fi
    python3 - "$ZXCB" "$GAME_PATH" "$EXTRA_STAGE" "$PACKED_DIR" <<'PYEOF'
import os, subprocess, sys

zxcb, game_dir, extra_dir, packed_dir = sys.argv[1:5]
imgs = []
for d in (game_dir, extra_dir):
    if not os.path.isdir(d):
        continue
    for f in sorted(os.listdir(d)):
        if f.lower().startswith('dt') and f.lower().endswith('.img'):
            full = os.path.join(d, f)
            if os.path.isfile(full) and os.path.getsize(full) >= 16 * 1024 * 1024:
                imgs.append((f, full))

saved = 0
packed_count = 0
for name, full in imgs:
    dst = os.path.join(packed_dir, name + '.lz4b')
    skip = os.path.join(packed_dir, name + '.skip')
    if os.path.exists(skip):
        continue
    orig_len = os.path.getsize(full)
    if not os.path.exists(dst):
        r = subprocess.run([zxcb, full, dst, '7', '512'])
        if r.returncode != 0:
            if os.path.exists(dst):
                os.remove(dst)
            continue
    if os.path.exists(dst):
        packed_len = os.path.getsize(dst)
        if packed_len <= orig_len * 0.92:
            saved += (orig_len - packed_len)
            packed_count += 1
        else:
            os.remove(dst)
            with open(skip, 'w') as fh:
                fh.write(f'ratio={packed_len / orig_len:.4f}\n')

print(f'  Compressed {packed_count} archive(s), saved {saved / 1048576:.1f} MB (lossless, transparent in VFS).')
PYEOF
else
    echo "[5/6] Data compression: skipped"
fi

# The stage is up to date: nro.sh, which runs next, need not go through every file of /src again.
touch "$WORK/stage.fresh"
