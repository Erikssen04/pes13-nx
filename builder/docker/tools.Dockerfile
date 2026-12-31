# pes13-nx builder: host tools (rexglue, XenosRecomp, uam, zxcb_pack, DXC Linux, Python 3, SPIRV-Cross, Pillow, xxhash).
# retoques (the slow post_codegen steps, in Rust): built in its own stage, so the builder installs nothing.
FROM rust:1-slim@sha256:80ef3a39857119e38e07dec5b547e64e0834a0454a94786fd3b4addf82d18f97 AS retoques
COPY retoques /retoques
RUN cargo build --release --locked --manifest-path /retoques/Cargo.toml

FROM debian:trixie@sha256:9c6e381421d0f48d1b8133e573f33c185ee16cbf505eda9c4a8a4791b25ea8a6
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      g++ gcc clang cmake ninja-build pkg-config \
      python3 python3-xxhash python3-pil spirv-cross \
      libssl-dev zlib1g-dev libzstd-dev zstd \
      libx11-dev libx11-xcb-dev libxext-dev libxcursor-dev libxfixes-dev libxi-dev \
      libxrandr-dev libxss-dev libxtst-dev libwayland-dev libxkbcommon-dev \
      libasound2-dev libdbus-1-dev wayland-protocols \
      curl unzip ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /opt/dxc \
 && curl -fsSL https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.8.2502/linux_dxc_2025_02_20.x86_64.tar.gz \
    | tar -xz -C /opt/dxc
COPY --from=retoques /retoques/target/release/retoques /usr/local/bin/retoques
