# pes13-nx builder: pinned devkitA64 toolchain (libnx, deko3d, Switch portlibs) plus host packages needed
# by the Switch CMake build (ninja, cmake, python3, spirv-cross, DXC Linux for deko3d host shaders).
FROM devkitpro/devkita64@sha256:1fc388c3a0d34bd2045a6dadcb1020e069d5f876a187fd705de14b4440c00282
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ninja-build cmake python3 python3-xxhash spirv-cross glslang-tools zlib1g-dev curl ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /opt/dxc \
 && curl -fsSL https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.8.2502/linux_dxc_2025_02_20.x86_64.tar.gz \
    | tar -xz -C /opt/dxc
