# pes13-nx Local Builder

Builds `pes13-nx.nro` and a ready-to-copy `build/sd/switch/pes13-nx/` folder locally on **Windows, Linux, or macOS** from **your own copy** of *Pro Evolution Soccer 2013* (Xbox 360 EU or USA, Title ID `4B4E084C`).

**Only the base EU or USA ROM is required.** Extra region commentary/text, Data Packs 1–6, custom icon, and lossless ZXC compression are optional. Zero copyrighted material is shipped in this repository.

| Output (`switch/pes13-nx/`) | Description |
|---|---|
| `pes13-nx.nro` | Statically recompiled ARM64 executable (from your EU or USA `default.xex`) |
| `pes2013.toml` | Default settings (dynamic docked 720p–1080p, fixed handheld 720p, SMAA 1×, native 30/60 fps pacing) |
| `game_root/` | Game data (`dt*.img` + `.sfd` + optional extra-region `dt00_*.img`/`dt05_*.img`), with optional lossless ZXC (`.lz4b`) |
| `dlc/` | Optional Data Packs 1–6 (STFS packages extracted from files or `.zip` archives) |

## Your game files

Your own legal copy of **PES 2013 (Xbox 360 EU or USA, Title ID `4B4E084C`)**, as `.iso` or extracted folder:
- **EU** (`Es,Pt`, v0.0.0.8) `default.xex` SHA-256: `f1389bcf5ff3f771c9aebcb9ae7d4f45d2fe54127268ba5ded3bf1e5a129a52e`
- **USA** (`En,Es`, v0.0.0.3) `default.xex` SHA-256: `905c6211b01dfdc1198e439af16b2075ab498891ddc8d0526c49062c1ad90ada`

Both regions share the same Title ID (`4B4E084C`) and decrypt to a byte-identical executable image; only the language archives differ.

## Requirements

- **Docker Desktop** (Windows, macOS Intel & Apple Silicon) or **Docker Engine** (Linux). **Nothing else:** compilers, devkitA64, Python, SPIRV-Cross, and shader tools all run inside Docker.
  - On **Windows**, the GUI (`pes13-nx Builder.bat`) checks Docker for you and offers an **Install Docker** / **Start Docker** button.
  - On **Linux** and **macOS** (with Homebrew), `build.sh` offers to install Docker automatically.
  - Give Docker at least **8 GB of RAM** (Docker Desktop: *Settings > Resources*).
- **Disk space:** ~16 GB for the build cache, plus ~8 GB for the output folder if copying the game.

## Building

### Windows (GUI)
Double-click **`pes13-nx Builder.bat`** in the repo root:
1. **Environment:** if Docker Desktop is missing or stopped, click **Install Docker** or **Start Docker**.
2. **Base ROM (required):** select your PES 2013 EU or USA `.iso` or extracted folder.
3. **Extra region (optional):** select `.iso` or folders from another region to extract commentary (`dt00_*.img`) and text (`dt05_*.img`) into `game_root/`.
4. **Data Packs 1–6 (optional):** select a folder with STFS packages or `.zip` archives.
5. **Icon (optional):** `.png`/`.jpg` (converted locally to 256×256 JPEG).
6. Click **Build**. When done, insert your microSD card and click **Copy to SD card** (or copy `build\sd\switch` manually).

### Windows (PowerShell CLI)
```powershell
.\builder\build.ps1 -GameSource "D:\Xbox360\PES2013_EU.iso" `
    [-ExtraLangSource "D:\Xbox360\PES2013_USA.iso"] `
    [-DlcDir "D:\Xbox360\PES2013_DLC"] `
    [-Icon "cover.png"] `
    [-CompressData auto|skip] `
    [-GameCopy copy|link|skip] `
    [-OutDir "build\sd"] `
    [-Jobs 8] `
    [-SkipCodegen] [-Clean]

# Delete builder cache only:
.\builder\build.ps1 -DeleteCache
```

### macOS
Double-click **`pes13-nx Builder.command`** (the first time: right-click → *Open*). It asks for your `.iso` or extracted folder and optional extras, then builds in the Terminal window.

### Linux (and macOS, WSL, or Git Bash from a terminal)
```sh
./builder/build.sh --game /path/to/PES2013_EU.iso \
    [--extra-lang /path/to/PES2013_USA.iso] \
    [--dlc /path/to/PES2013_DLC] \
    [--icon cover.png] \
    [--compress auto|skip] \
    [--game-copy copy|link|skip] \
    [--out build/sd] \
    [--work ~/.cache/pes13-nx-builder] \
    [--jobs 8] \
    [--skip-codegen] [--clean] [--yes]

# Delete builder cache only:
./builder/build.sh --delete-cache
```

## Compression notes

- **`dt*.img`:** `auto` applies lossless ZXC v2 (`.lz4b`, 512 KB blocks, transparent in VFS) and keeps `.lz4b` only when saving ≥ 8 % (~500–700 MB saved depending on extra languages).
- **`.sfd` movies:** kept untouched (already compressed MPEG-1 Sofdec).

## Installing

Copy `build/sd/switch` to the root of your microSD card (`sdmc:/switch/pes13-nx/`) and launch `pes13-nx.nro` via a **4-core, 39-bit forwarder created with Sphaira** (recommended for locked 60 fps) or hbmenu in title override mode. Open the in-game menu with **Minus + R3**.
