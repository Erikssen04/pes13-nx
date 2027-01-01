#!/usr/bin/env bash
# pes13-nx local builder (Linux / macOS / WSL / Git Bash).
# Builds pes13-nx.nro and assembles a ready-to-copy Nintendo Switch microSD folder (<out>/switch/pes13-nx/)
# from YOUR OWN copy of Pro Evolution Soccer 2013 (Xbox 360 EU or USA, Title ID 4B4E084C).
# Nothing derived from the game is downloaded or shipped: everything is built locally inside Docker from your files.
set -euo pipefail

TOOLS_IMAGE="pes13-nx-tools:2"
DEVKIT_IMAGE="pes13-nx-devkit:1"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GAME_SOURCE=""
EXTRA_LANGS=()
DLC_DIR=""
OUT_DIR="$REPO_ROOT/build/sd"
WORK_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/pes13-nx-builder"
ICON=""
COMPRESS="auto"
GAME_COPY="copy"
JOBS=""
SKIP_CODEGEN=0
CLEAN=0
DELETE_CACHE=0
YES=0

usage() {
    cat <<'EOF'
Usage: builder/build.sh --game <PES2013 .iso or extracted folder> [options]

  --game <path>        Required. Your PES 2013 Xbox 360 EU or USA .iso or extracted folder
  --extra-lang <path>  Optional (repeatable). Other region .iso or folder to extract commentary/text (dt00_*/dt05_*)
  --dlc <dir>          Optional. Folder with Data Packs 1-6 (STFS packages or .zip archives)
  --icon <file>        Optional. Custom .jpg or .png icon for the .nro (made 256x256 JPEG)
  --compress <mode>    auto (default): selective lossless ZXC (.lz4b, >= 8% savings) for dt*.img
                       skip: keep dt*.img uncompressed
  --game-copy <mode>   copy (default): put game files in the output folder
                       link: hard links instead of copies (same disk only; no extra space)
                       skip: only assemble pes13-nx.nro, pes2013.toml and optional dlc/
  --out <dir>          Output folder (default: build/sd); SD folder is <out>/switch/pes13-nx/
  --work <dir>         Build cache (default: ~/.cache/pes13-nx-builder)
  --jobs <n>           Parallel compile jobs (default: what Docker's memory allows)
  --skip-codegen       Reuse existing generated C++ in cache
  --clean              Wipe the build cache first
  --delete-cache       Only wipe the build cache (asks first), then stop; --game is not needed
  --yes                Answer yes to "install Docker?" and "delete the cache?"
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --game) GAME_SOURCE="${2:-}"; shift 2 ;;
        --extra-lang) EXTRA_LANGS+=("${2:-}"); shift 2 ;;
        --dlc) DLC_DIR="${2:-}"; shift 2 ;;
        --icon) ICON="${2:-}"; shift 2 ;;
        --compress) COMPRESS="${2:-}"; shift 2 ;;
        --game-copy) GAME_COPY="${2:-}"; shift 2 ;;
        --out) OUT_DIR="${2:-}"; shift 2 ;;
        --work) WORK_DIR="${2:-}"; shift 2 ;;
        --jobs) JOBS="${2:-}"; shift 2 ;;
        --skip-codegen) SKIP_CODEGEN=1; shift ;;
        --clean) CLEAN=1; shift ;;
        --delete-cache) DELETE_CACHE=1; shift ;;
        --yes) YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$DELETE_CACHE" = "1" ]; then
    case "$WORK_DIR" in ""|"/"|"$HOME"|"$HOME/"|"$REPO_ROOT"|"$REPO_ROOT/")
        echo "ERROR: refusing to delete '$WORK_DIR': not a dedicated cache folder." >&2; exit 1 ;; esac
    if [ ! -d "$WORK_DIR" ] || [ -z "$(ls -A "$WORK_DIR" 2>/dev/null)" ]; then
        echo "There is no build cache at $WORK_DIR. Nothing to delete."
        exit 0
    fi
    size="$(du -sh "$WORK_DIR" 2>/dev/null | awk '{print $1}')"
    echo ""
    echo "WARNING: this deletes the build cache: $WORK_DIR ($size)."
    echo "  The next build starts from scratch (host tools, codegen, shaders and .nro)."
    echo "  Not deleted: your game files, the output folder, the SD card and the Docker images (docker rmi $TOOLS_IMAGE $DEVKIT_IMAGE)."
    if [ "$YES" != "1" ]; then
        [ -t 0 ] || { echo "Cancelled (not interactive; use --yes). Nothing was deleted." >&2; exit 1; }
        printf "Type YES to delete it: "
        read -r ans
        [ "$ans" = "YES" ] || { echo "Cancelled. Nothing was deleted."; exit 1; }
    fi
    if command -v docker >/dev/null 2>&1; then
        VOL_ID="$(printf '%s' "$(cd "$WORK_DIR" && pwd)" | cksum | awk '{print $1}')"
        for d in src_stage build-nro host-tools shaders; do docker volume rm -f "pes13-nx-$VOL_ID-$d" >/dev/null 2>&1 || true; done
    fi
    rm -rf "$WORK_DIR" || { echo "ERROR: could not delete $WORK_DIR." >&2; exit 1; }
    echo "Build cache deleted."
    exit 0
fi

[ -n "$GAME_SOURCE" ] || { usage >&2; exit 1; }
[ -e "$GAME_SOURCE" ] || { echo "ERROR: game source not found: $GAME_SOURCE" >&2; exit 1; }
case "$COMPRESS" in auto|skip) ;; *) echo "ERROR: --compress must be auto or skip" >&2; exit 1 ;; esac
case "$GAME_COPY" in copy|link|skip) ;; *) echo "ERROR: --game-copy must be copy, link or skip" >&2; exit 1 ;; esac

echo "pes13-nx local builder (Erikssen04) - unofficial fan project; needs your own copy of the game."
echo ""

# Resolve absolute paths (works on both Linux and macOS without GNU readlink -f)
abs_path() {
    if [ -d "$1" ]; then
        (cd "$1" && pwd)
    else
        echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
    fi
}

GAME_SOURCE="$(abs_path "$GAME_SOURCE")"
GAME_IS_ISO=0
if [ -f "$GAME_SOURCE" ]; then
    case "$GAME_SOURCE" in
        *.iso|*.ISO) GAME_IS_ISO=1 ;;
        *) echo "ERROR: --game file must be an .iso or an extracted game folder." >&2; exit 1 ;;
    esac
fi

# ---------------------------------------------------------------------------------------------------------------
# Docker (installed on request on Linux / macOS)
# ---------------------------------------------------------------------------------------------------------------
ask() {
    [ "$YES" = "1" ] && return 0
    [ -t 0 ] || return 1
    printf "%s [y/N] " "$1"
    read -r ans
    case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

OS="$(uname -s)"
if ! command -v docker >/dev/null 2>&1; then
    echo "Docker is not installed."
    if [ "$OS" = "Linux" ] && command -v curl >/dev/null 2>&1 && ask "Install Docker Engine now (official get.docker.com script, needs sudo)?"; then
        curl -fsSL https://get.docker.com | sudo sh
        sudo usermod -aG docker "$USER" || true
        sudo systemctl enable --now docker || true
        echo "Docker installed. If you get 'permission denied' below, log out and back in (or run: newgrp docker)."
    elif [ "$OS" = "Darwin" ] && command -v brew >/dev/null 2>&1 && ask "Install Docker Desktop with Homebrew now?"; then
        brew install --cask docker
        open -a Docker || true
    else
        echo "ERROR: install Docker Desktop (https://www.docker.com/products/docker-desktop/) or Docker Engine and run this again." >&2
        exit 1
    fi
fi
if ! docker info >/dev/null 2>&1; then
    if [ "$OS" = "Darwin" ]; then open -a Docker >/dev/null 2>&1 || true; fi
    echo "Waiting for the Docker engine to start..."
    for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 2; done
    docker info >/dev/null 2>&1 || { echo "ERROR: Docker is not running. Start Docker and run this again." >&2; exit 1; }
fi

# ---------------------------------------------------------------------------------------------------------------
# Folders and free space
# ---------------------------------------------------------------------------------------------------------------
if [ "$CLEAN" = "1" ] && [ -d "$WORK_DIR" ]; then
    echo "Cleaning the build cache ($WORK_DIR)..."
    rm -rf "$WORK_DIR"
fi
mkdir -p "$WORK_DIR" "$OUT_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
SD_DIR="$OUT_DIR/switch/pes13-nx"
mkdir -p "$SD_DIR"

free_gb() { df -Pk "$1" | awk 'NR==2 {printf "%d", $4 / 1048576}'; }
if [ "$(free_gb "$WORK_DIR")" -lt 16 ]; then
    echo "WARNING: less than 16 GB free for the build cache ($WORK_DIR)."
fi
if [ "$GAME_COPY" = "copy" ] && [ "$(free_gb "$OUT_DIR")" -lt 8 ]; then
    echo "WARNING: less than 8 GB free in $OUT_DIR for the game files."
fi

host_path() {
    case "$OS" in MINGW*|MSYS*|CYGWIN*) cygpath -w "$1" ;; *) printf '%s\n' "$1" ;; esac
}
export MSYS_NO_PATHCONV=1

USER_ARGS=()
[ "$OS" = "Linux" ] && USER_ARGS=(-u "$(id -u):$(id -g)")

ensure_image() {
    if [ -z "$(docker image ls -q "$1" 2>/dev/null)" ]; then
        echo "  Preparing Docker image $1 (first run only; downloads ~1-2 GB)..."
        docker build --platform linux/amd64 -q -t "$1" -f "$SCRIPT_DIR/docker/$2" "$SCRIPT_DIR/docker" >/dev/null
    fi
}

START_TS="$(date +%s)"
ensure_image "$TOOLS_IMAGE" tools.Dockerfile
ensure_image "$DEVKIT_IMAGE" devkit.Dockerfile

# Optional icon staged into $WORK_DIR/icon.in
rm -f "$WORK_DIR/icon.in" "$WORK_DIR/icon.jpg"
if [ -n "$ICON" ]; then
    [ -f "$ICON" ] || { echo "ERROR: icon not found: $ICON" >&2; exit 1; }
    cp -f "$ICON" "$WORK_DIR/icon.in"
fi

# Prepare Docker mounts
# The heavy folders of the build cache live in Docker volumes: thousands of small files read and written through a Windows
# or macOS folder mounted into Docker are some 60 times slower. The rest (icon, game files, the finished NRO) stays in the cache folder.
CACHE_VOLS=()
if [ "$OS" != "Linux" ]; then
    VOL_ID="$(printf '%s' "$WORK_DIR" | cksum | awk '{print $1}')"
    for d in src_stage build-nro host-tools shaders; do
        [ "$CLEAN" = "1" ] && [ "$d" != "host-tools" ] && docker volume rm -f "pes13-nx-$VOL_ID-$d" >/dev/null 2>&1
        CACHE_VOLS+=(-v "pes13-nx-$VOL_ID-$d:/work/$d")
    done
    CACHE_VOLS+=(-e PES13_STAGE_COPY=1)
fi
VOL_ARGS=(
    ${CACHE_VOLS[@]+"${CACHE_VOLS[@]}"}
    -v "$(host_path "$REPO_ROOT"):/src:ro"
    -v "$(host_path "$WORK_DIR"):/work"
)
if [ "$GAME_IS_ISO" = "1" ]; then
    VOL_ARGS+=(-v "$(host_path "$GAME_SOURCE"):/game_in.iso:ro")
else
    VOL_ARGS+=(-v "$(host_path "$GAME_SOURCE"):/game_dir:ro")
fi

EXTRA_IDX=0
for item in "${EXTRA_LANGS[@]+"${EXTRA_LANGS[@]}"}"; do
    [ -n "$item" ] || continue
    [ -e "$item" ] || { echo "ERROR: extra-lang source not found: $item" >&2; exit 1; }
    item_abs="$(abs_path "$item")"
    VOL_ARGS+=(-v "$(host_path "$item_abs"):/extra_${EXTRA_IDX}:ro")
    EXTRA_IDX=$((EXTRA_IDX + 1))
done

ENV_ARGS=(
    -e "PES13_GAME_IS_ISO=$GAME_IS_ISO"
    -e "PES13_EXTRA_LANG_COUNT=$EXTRA_IDX"
    -e "PES13_COMPRESS=$COMPRESS"
    -e "PES13_SKIP_CODEGEN=$SKIP_CODEGEN"
)
[ -n "$JOBS" ] && ENV_ARGS+=(-e "PES13_JOBS=$JOBS")
[ -n "${PES13_PGO:-}" ] && ENV_ARGS+=(-e "PES13_PGO=$PES13_PGO")  # off, use or generate (builder/inner/nro.sh)

# Step 1-3, 5: Host tools, ISO/language extraction, codegen, shaders, optional ZXC compression
docker run --rm --platform linux/amd64 \
    ${USER_ARGS[@]+"${USER_ARGS[@]}"} \
    "${ENV_ARGS[@]}" \
    "${VOL_ARGS[@]}" \
    -w /work "$TOOLS_IMAGE" \
    sh -c "tr -d '\r' < /src/builder/inner/host_and_gen.sh > /tmp/step && exec bash /tmp/step"

# Step 4: Compile pes13-nx.nro with devkitA64
docker run --rm --platform linux/amd64 \
    ${USER_ARGS[@]+"${USER_ARGS[@]}"} \
    "${ENV_ARGS[@]}" \
    -v "$(host_path "$REPO_ROOT"):/src:ro" \
    -v "$(host_path "$WORK_DIR"):/work" \
    ${CACHE_VOLS[@]+"${CACHE_VOLS[@]}"} \
    -w /work "$DEVKIT_IMAGE" \
    sh -c "tr -d '\r' < /src/builder/inner/nro.sh > /tmp/step && exec bash /tmp/step"

# ---------------------------------------------------------------------------------------------------------------
# 6. Assemble SD card folder (<out>/switch/pes13-nx/)
# ---------------------------------------------------------------------------------------------------------------
echo "[6/6] Assembling SD card folder ($SD_DIR)..."
cp -f "$WORK_DIR/pes13-nx.nro" "$SD_DIR/pes13-nx.nro"
mkdir -p "$SD_DIR/logs"

if [ -f "$REPO_ROOT/app/katamari_switch.toml" ] && [ ! -f "$SD_DIR/pes2013.toml" ]; then
    cp -f "$REPO_ROOT/app/katamari_switch.toml" "$SD_DIR/pes2013.toml"
fi

place_file() {
    local src="$1" dst="$2"
    if [ -f "$dst" ]; then
        local s1 s2
        s1="$(wc -c < "$src" | tr -d ' ')"
        s2="$(wc -c < "$dst" | tr -d ' ')"
        [ "$s1" = "$s2" ] && return 0
        rm -f "$dst"
    fi
    mkdir -p "$(dirname "$dst")"
    if [ "$GAME_COPY" = "link" ]; then
        ln "$src" "$dst" 2>/dev/null && return 0 || true
    fi
    cp -f "$src" "$dst"
}

if [ "$GAME_COPY" != "skip" ]; then
    GAME_ROOT_OUT="$SD_DIR/game_root"
    mkdir -p "$GAME_ROOT_OUT"
    if [ "$GAME_IS_ISO" = "1" ]; then
        BASE_FILES_DIR="$WORK_DIR/game_files"
    else
        BASE_FILES_DIR="$GAME_SOURCE"
    fi

    for src in "$BASE_FILES_DIR"/*; do
        [ -f "$src" ] || continue
        name="$(basename "$src")"
        packed="$WORK_DIR/packed/${name}.lz4b"
        if [ "$COMPRESS" = "auto" ] && [ -f "$packed" ]; then
            place_file "$packed" "$GAME_ROOT_OUT/${name}.lz4b"
        else
            place_file "$src" "$GAME_ROOT_OUT/$name"
        fi
    done

    if [ -d "$WORK_DIR/extra_lang" ]; then
        extra_added=0
        for src in "$WORK_DIR/extra_lang"/*; do
            [ -f "$src" ] || continue
            name="$(basename "$src")"
            packed="$WORK_DIR/packed/${name}.lz4b"
            if [ "$COMPRESS" = "auto" ] && [ -f "$packed" ]; then
                place_file "$packed" "$GAME_ROOT_OUT/${name}.lz4b"
            else
                place_file "$src" "$GAME_ROOT_OUT/$name"
            fi
            extra_added=$((extra_added + 1))
        done
        [ "$extra_added" -gt 0 ] && echo "  Extra region language files added to game_root/: $extra_added"
    fi
fi

if [ -n "$DLC_DIR" ] && [ -d "$DLC_DIR" ]; then
    DLC_DIR="$(abs_path "$DLC_DIR")"
    DLC_OUT="$SD_DIR/dlc"
    mkdir -p "$DLC_OUT"
    docker run --rm --platform linux/amd64 \
        ${USER_ARGS[@]+"${USER_ARGS[@]}"} \
        -v "$(host_path "$DLC_DIR"):/dlc_in:ro" \
        -v "$(host_path "$DLC_OUT"):/dlc_out" \
        -v "$(host_path "$WORK_DIR"):/work" \
        "$TOOLS_IMAGE" \
        python3 - <<'PYEOF'
import os, shutil, zipfile

dlc_in, dlc_out, zip_stage = '/dlc_in', '/dlc_out', '/work/dlc_zips'
os.makedirs(zip_stage, exist_ok=True)
roots = [dlc_in]
for root, _, files in os.walk(dlc_in):
    for f in files:
        if f.lower().endswith('.zip'):
            sub = os.path.join(zip_stage, os.path.splitext(f)[0])
            if not os.path.isdir(sub):
                with zipfile.ZipFile(os.path.join(root, f)) as zf:
                    zf.extractall(sub)
            roots.append(sub)

seen = set()
count = 0
for r in roots:
    for root, _, files in os.walk(r):
        for f in files:
            if f in seen:
                continue
            full = os.path.join(root, f)
            if os.path.getsize(full) < 4096:
                continue
            with open(full, 'rb') as fh:
                magic = fh.read(4)
            if magic in (b'LIVE', b'PIRS', b'CON '):
                shutil.copy2(full, os.path.join(dlc_out, f))
                seen.add(f)
                count += 1
print(f'  DLC packages copied to dlc/: {count}')
PYEOF
fi

ELAPSED=$(( $(date +%s) - START_TS ))
echo ""
echo "Done in $((ELAPSED / 60)) min $((ELAPSED % 60)) s."
echo "SD card folder ready: $SD_DIR"
echo "Copy the 'switch' folder inside $OUT_DIR to the root of your Switch microSD card."
