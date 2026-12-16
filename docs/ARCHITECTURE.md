# pes13-nx Architecture

Overview of how *Pro Evolution Soccer 2013 (Xbox 360)* is statically recompiled and executed natively on Nintendo Switch.

## 1. Static Recompilation Pipeline

1. **Source executable**: PES 2013 Xbox 360 (`Title ID 4B4E084C`, XDK `2.0.21076` with `D3D9LTCG`). Both the **EU** (`v0.0.0.8`) and **USA** (`v0.0.0.3`) releases decrypt to a byte-identical 26,673,152-byte PE image (`0x82000000 + 0x1970000`); only the XEX2 header and language archives (`dt00_*`, `dt05_*`) differ.
2. **Codegen (`rexglue`)**: Translates PowerPC instructions from `default.xex` into C++ (`app/generated/`) using the function boundaries and hooks defined in `app/config/`.
3. **Post-codegen (`tools/post_codegen.py`)**: Applies ARM64/NEON optimisations, loop memory barriers, direct/promoted call rewrites, read-only constant folding, localized native hot copies (`IN_PLACE=ON`), and 4 KB store-card tracking.
4. **Cross-compilation (`devkitA64`)**: Compiles and links the generated C++, ReXGlue runtime, and Renut/deko3d renderer into `pes13-nx.nro` with **PGO + LTO**.

## 2. Runtime & Platform Layer (`sdk/` + `app/src/`)

- **Xbox 360 HLE (`sdk/`)**: Emulates Xbox 360 kernel threads, synchronization, virtual filesystem (`game_root/`), STFS DLC mounting (`dlc/` for Data Packs 1–6), `XamContent` saves, and Switch `swkbd` software keyboard.
- **VFS & ZXC compression**: Transparently reads lossless ZXC v2 (`.lz4b`, 512 KB blocks) archives alongside uncompressed `dt*.img` files, plus optional commentary/text redirection (`pes13_commentary_file`, `pes13_text_file`).
- **Audio & Video**: Stereo XAudio/ADX commentary mixing and `.sfd` (MPEG-1 Sofdec) playback.
- **4-Core Scheduling**: When launched from a **4-core forwarder** (`process cores 0xF`), `banjo_system_core` moves system/command-stage threads to core 3, leaving cores 0–2 for `Main Thread`, `gameThread`, `XT@8231A280`, and `renut render` (locked 60 fps in-match at stock 1020 MHz CPU).

## 3. GPU & Renderer (`app/src/renut_engine/` + `plume` / `deko3d`)

- **D3D9LTCG Hooks**: Intercepts Xbox 360 `D3DDevice` draw/state/clear/resolve calls (24 hooks calibrated for XDK 2.0.21076) and translates Xenos microcode shaders to Maxwell binaries via `XenosRecomp` → `glslang` → `uam`, cached on SD (`deko3d_shaders.bin`, `pipeline_list.bin`).
- **Native 30/60 fps Pacing (`PresentInterval`)**: Hooks `device + 0x36B0` (`PresentInterval` `1` = 60 fps match, `2` = 30 fps replays/set pieces/cutscenes) and feeds `frame_cap = "Game"` with even 2-refresh pacing (`street12_present_two_refreshes = true`).
- **PES 2013 Specifics**:
  - `pes13_kit_readback`: CPU readback for distant-player LOD kit textures.
  - `pes13_offscreen_scale`: keeps shadow maps and crowd atlas at 1× scale when rendering above 720p.
  - **Resolution & AA**: Dynamic 3D 720p–1080p (1080p sharp HUD) in docked mode, fixed native 720p in handheld mode, with post-3D **SMAA 1×**.
