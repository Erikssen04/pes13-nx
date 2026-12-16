# pes13-nx builder: host tools (rexglue, XenosRecomp, uam, zxcb_pack, Python 3, SPIRV-Cross, Pillow, xxhash).
FROM --platform=linux/amd64 debian:trixie@sha256:9c6e381421d0f48d1b8133e573f33c185ee16cbf505eda9c4a8a4791b25ea8a6
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      g++ gcc clang cmake ninja-build pkg-config \
      python3 python3-xxhash python3-pil spirv-cross \
      libssl-dev zlib1g-dev libzstd-dev libx11-dev libxext-dev \
      unzip ca-certificates \
 && rm -rf /var/lib/apt/lists/*
