# pes13-nx builder: pinned devkitA64 toolchain (libnx, deko3d, Switch portlibs) plus host packages needed
# by the Switch CMake build (ninja, cmake, python3, spirv-cross for deko3d host shaders).
FROM --platform=linux/amd64 devkitpro/devkita64@sha256:1fc388c3a0d34bd2045a6dadcb1020e069d5f876a187fd705de14b4440c00282
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ninja-build cmake python3 spirv-cross zlib1g-dev \
 && rm -rf /var/lib/apt/lists/* \
 && dkp-pacman -Syu --noconfirm --needed \
      deko3d switch-zlib switch-zstd switch-libopus switch-opusfile switch-ffmpeg \
 && dkp-pacman -Scc --noconfirm
