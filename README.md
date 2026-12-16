# pes13-nx

*Pro Evolution Soccer 2013* (Xbox 360) on Nintendo Switch, as native homebrew.

This is not an emulator. The game's Xbox 360 PowerPC executable is statically recompiled to C++ ahead of time, linked against the ReXGlue Xbox 360 runtime and a native **deko3d** GPU backend for the Switch's Tegra X1, and compiled into an ARM64 `.nro`.

**This repository contains no game code, assets, shaders, icons, or pre-built `.nro`.** You build your own package locally from your own legal copy of the game with the included builder.

## Features (v1.0.0)

- **60 fps in-match at stock clocks**: dynamic 3D 720p–1080p with native 1080p HUD in docked mode, fixed native 720p in handheld mode, with SMAA 1×.
- **Native 30/60 fps pacing**: 60 fps gameplay and 30 fps replays, set pieces, and cutscenes with even 2-refresh cadence.
- **Full platform support**: stereo audio and commentary, full video playback, saves, Switch software keyboard, and 1–4 local controllers.
- **Multi-region & DLC**: supports both **EU** and **USA** base copies, importing commentary and text from other regions, and **Data Packs 1–6**.
- **In-game menu (Minus + R3)**: live settings, **Show FPS** counter, and controller layout.

## What you need

- A Switch running **Atmosphère**. For locked 60 fps, we recommend creating a **4-core, 39-bit forwarder** using **Sphaira**. You can also launch it from **hbmenu in title override mode** (hold **R** while launching a game; applet mode does not have enough memory).
- Your own legal copy of *Pro Evolution Soccer 2013* for Xbox 360 (**EU** or **USA**, `.iso` or extracted folder).
- A PC to run the local builder (see [builder/README.md](builder/README.md)).

## Building

All platforms build inside **Docker** (no devkitPro, Python, or Visual Studio needed):

- **Windows:** double-click **`pes13-nx Builder.bat`** (GUI with automatic Docker install/start) or run `.\builder\build.ps1 -GameSource "D:\Xbox360\PES2013_EU.iso"`.
- **macOS:** double-click **`pes13-nx Builder.command`** (first time: right-click → *Open*).
- **Linux** (and macOS from terminal): run `./builder/build.sh --game /path/to/PES2013_EU.iso`.

Only your base EU or USA copy is required. Extra region commentary/text, Data Packs 1–6, custom icon, and lossless compression are optional. See [builder/README.md](builder/README.md).

## Installing on the Switch

Copy the `switch` folder from `build/sd/` to the root of your microSD card:

```text
sdmc:/switch/pes13-nx/
  pes13-nx.nro    the game
  pes2013.toml    player settings (created on first start if missing)
  game_root/      extracted game data
  dlc/            optional Data Packs 1–6
  logs/           session logs
```

Launch `pes13-nx.nro` from a **4-core, 39-bit forwarder created with Sphaira** (recommended so system and audio threads run on core 3) or from hbmenu in title override mode.

## Settings

Press **Minus + R3** in game to open the menu, or edit `sdmc:/switch/pes13-nx/pes2013.toml` (delete it to restore defaults).

## Known issues

No documented issues so far.

If you encounter a problem, please report it at [github.com/Erikssen04/pes13-nx/issues](https://github.com/Erikssen04/pes13-nx/issues) and attach `pes2013.toml` along with the logs from `logs/` (never attach game files).

## Documentation

- [builder/README.md](builder/README.md): local builder, options, and compression notes.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): static recompilation pipeline, runtime, and PES 2013 renderer hooks.

## Credits

- **ChanseyIsTheBest**: Huge thanks for `renut_nx_ultimate_base`, the Switch deko3d renderer, CPU/GPU optimisations, and tooling that made this port possible.
- **xamphy**: Huge thanks for `PES13Recomp` and the PES 2013 Xbox 360 engine research that was essential to getting the game working properly.
- **Erikssen04**: Nintendo Switch port, PES 2013 hooks, pacing, DLC, multi-region support, and local builder.
- **ReXGlue**, **reNut** (`masterspike52`), **XenosRecomp**, **plume**, and **devkitPro** (`libnx`, `deko3d`, `uam`).

## Legal

Unofficial fan project, not affiliated with Konami or Nintendo. You must use your own legally obtained copy of the game. Running homebrew requires custom firmware, which breaks Nintendo's terms of service. This project is free.

Source code is licensed under **GNU GPL v3.0** ([LICENSE](LICENSE)); third-party components keep their own licenses ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). Do not distribute built `.nro` binaries.
