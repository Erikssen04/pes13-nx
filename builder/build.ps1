<#
.SYNOPSIS
    pes13-nx local builder (Windows) by Erikssen04.
.DESCRIPTION
    Builds pes13-nx.nro and assembles a ready-to-copy Nintendo Switch microSD folder (switch\pes13-nx\)
    from YOUR OWN copy of Pro Evolution Soccer 2013 (Xbox 360 EU or USA, Title ID 4B4E084C).
    Only -GameSource (base EU or USA ROM: .iso or extracted folder) is required.
    Optional: extra region .iso or folder to extract commentary (dt00_*.img) & text (dt05_*.img),
    Data Packs 1-6 (STFS files or .zip archives), custom 256x256 icon, and lossless ZXC compression.
    Nothing copyrighted (no game bytes, no extracted assets, no generated C++, no shaders) is shipped
    in this repository: everything is generated locally from your files.
    Keep this file pure ASCII (PowerShell 5.1 reads BOM-less scripts in ANSI).
.EXAMPLE
    .\builder\build.ps1 -GameSource "D:\Xbox360\PES2013_EU.iso"
    .\builder\build.ps1 -GameSource "D:\Xbox360\PES2013_EU" -ExtraLangSource "D:\Xbox360\PES2013_USA.iso" -DlcDir "D:\Xbox360\PES2013_DLC"
#>
param(
    [string]$GameSource = "",
    [string]$OutDir = "",
    [string]$WorkDir = "",
    [string]$Icon = "",
    [string]$DlcDir = "",
    [Alias("ExtraLangDir")]
    [string]$ExtraLangSource = "",
    [ValidateSet("auto", "skip")][string]$CompressData = "auto",
    [ValidateSet("copy", "link", "skip")][string]$GameCopy = "copy",
    [int]$Jobs = 8,
    [switch]$SkipCodegen,
    [switch]$Clean,
    [switch]$DeleteCache,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
$EXPECTED_XEX_SHA256 = @{
    "f1389bcf5ff3f771c9aebcb9ae7d4f45d2fe54127268ba5ded3bf1e5a129a52e" = "4B4E084C EU v0.0.0.8"
    "905c6211b01dfdc1198e439af16b2075ab498891ddc8d0526c49062c1ad90ada" = "4B4E084C USA v0.0.0.3"
}

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "build\sd" }
if (-not $WorkDir) {
    $LocalApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
    $WorkDir = Join-Path $LocalApp "pes13-nx-builder"
}

function Fail([string]$msg) {
    Write-Host "ERROR: $msg"
    exit 1
}

function Invoke-Native([scriptblock]$cmd) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & $cmd 2>&1 | ForEach-Object { Write-Host $_ } } finally { $ErrorActionPreference = $prev }
    return $LASTEXITCODE
}

function Find-Python {
    foreach ($c in @("C:\Python314\python.exe", "python.exe", "python3.exe")) {
        if ($c -like "*\*" -and -not (Test-Path -LiteralPath $c)) { continue }
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if (-not $cmd) { continue }
        $prev = $ErrorActionPreference; $ErrorActionPreference = "Continue"
        $null = & $cmd.Source -c "import sys; sys.exit(sys.version_info < (3, 10))" 2>$null
        $ok = ($LASTEXITCODE -eq 0)
        $ErrorActionPreference = $prev
        if ($ok) { return $cmd.Source }
    }
    return $null
}

Write-Host "pes13-nx local builder (Erikssen04) - unofficial fan project; needs your own copy of the game."
Write-Host ""

# ---------------------------------------------------------------------------------------------------------------
# -DeleteCache: wipe the local builder cache and stop.
# ---------------------------------------------------------------------------------------------------------------
if ($DeleteCache) {
    $full = [System.IO.Path]::GetFullPath($WorkDir).TrimEnd('\')
    $home1 = if ($env:USERPROFILE) { $env:USERPROFILE.TrimEnd('\') } else { "" }
    if (-not [System.IO.Path]::GetFileName($full) -or [System.IO.Path]::GetPathRoot($full).TrimEnd('\') -eq $full -or $full -eq $home1 -or $full -eq $RepoRoot.TrimEnd('\')) {
        Fail "refusing to delete '$full': not a dedicated cache folder."
    }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) {
        Write-Host "There is no build cache at $full. Nothing to delete."
        exit 0
    }
    $keep = @("gui-settings.json", "gui-last-run.log")
    $items = @(Get-ChildItem -LiteralPath $full -Force | Where-Object { $keep -notcontains $_.Name })
    if ($items.Count -eq 0) { Write-Host "The build cache at $full is already empty."; exit 0 }
    $bytes = 0
    foreach ($it in $items) {
        if ($it.PSIsContainer) { $bytes += (Get-ChildItem -LiteralPath $it.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum }
        else { $bytes += $it.Length }
    }
    $gb = [math]::Round($bytes / 1GB, 2)
    Write-Host "WARNING: this deletes the build cache: $full ($gb GB)."
    if (-not $Yes) {
        $ans = Read-Host "Type YES to delete it"
        if ($ans -cne "YES") { Write-Host "Cancelled."; exit 1 }
    }
    foreach ($it in $items) { Remove-Item -LiteralPath $it.FullName -Recurse -Force }
    Write-Host "Build cache deleted ($gb GB freed)."
    exit 0
}

if (-not $GameSource) { Fail "-GameSource is required (extracted PES 2013 EU/USA folder or .iso file)." }
if (-not (Test-Path -LiteralPath $GameSource)) { Fail "GameSource not found: $GameSource" }

$Python = Find-Python
if (-not $Python) { Fail "Python 3.10+ not found. Install Python 3 (with Pillow if converting custom icons)." }

if (-not (Test-Path "C:\devkitPro\devkitA64\bin\aarch64-none-elf-gcc.exe")) {
    Fail "devkitPro / devkitA64 not found in C:\devkitPro. Install devkitPro (devkitA64, libnx, deko3d, uam)."
}

if ($Clean -and (Test-Path -LiteralPath $WorkDir)) {
    Write-Host "Cleaning build cache ($WorkDir)..."
    Remove-Item -LiteralPath $WorkDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$WorkDir = (Resolve-Path -LiteralPath $WorkDir).Path
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$SdDir = Join-Path $OutDir "switch\pes13-nx"
New-Item -ItemType Directory -Force -Path $SdDir | Out-Null

$sw = [System.Diagnostics.Stopwatch]::StartNew()

# ---------------------------------------------------------------------------------------------------------------
# 1. Verify / extract the user's base game files (REQUIRED)
# ---------------------------------------------------------------------------------------------------------------
$SourceFull = (Resolve-Path -LiteralPath $GameSource).Path
if (Test-Path -LiteralPath $SourceFull -PathType Leaf) {
    if ($SourceFull -notmatch '\.iso$') { Fail "GameSource file must be an .iso or an extracted game folder." }
    $GamePath = Join-Path $WorkDir "game_files"
    $xexCheck = Join-Path $GamePath "default.xex"
    if (-not (Test-Path -LiteralPath $xexCheck)) {
        Write-Host "[1/6] Extracting Xbox 360 ISO into $GamePath..."
        New-Item -ItemType Directory -Force -Path $GamePath | Out-Null
        $code = Invoke-Native { & $Python (Join-Path $RepoRoot "tools\extract_iso.py") $SourceFull -o $GamePath }
        if ($code -ne 0) { Fail "ISO extraction failed (exit $code)." }
    } else {
        Write-Host "[1/6] Using previously extracted game files in $GamePath"
    }
} else {
    $GamePath = $SourceFull
    Write-Host "[1/6] Checking extracted game folder: $GamePath"
}

$XexPath = Join-Path $GamePath "default.xex"
if (-not (Test-Path -LiteralPath $XexPath -PathType Leaf)) {
    Fail "default.xex not found in '$GamePath'."
}
$sha = (Get-FileHash -LiteralPath $XexPath -Algorithm SHA256).Hash.ToLowerInvariant()
if (-not $EXPECTED_XEX_SHA256.ContainsKey($sha)) {
    $expectedList = ($EXPECTED_XEX_SHA256.GetEnumerator() | ForEach-Object { "$($_.Value): $($_.Key)" }) -join "; "
    Fail "default.xex SHA-256 is $sha. Only PES 2013 Xbox 360 EU/USA (Title ID 4B4E084C) is supported ($expectedList)."
}
Write-Host "  default.xex SHA-256 OK ($($EXPECTED_XEX_SHA256[$sha]))"

# Ensure local game/xex_eu holds the user's XEX for codegen
$LocalXexDir = Join-Path $RepoRoot "game\xex_eu"
New-Item -ItemType Directory -Force -Path $LocalXexDir | Out-Null
Copy-Item -LiteralPath $XexPath -Destination (Join-Path $LocalXexDir "default.xex") -Force

# Optional: extract commentary (dt00_*.img) and text (dt05_*.img) from other region ISO(s) or folder(s)
$ExtraLangFiles = @()
if ($ExtraLangSource) {
    $BaseNames = @{}
    foreach ($bf in (Get-ChildItem -LiteralPath $GamePath -Filter "dt0*.img" -File)) {
        $BaseNames[$bf.Name.ToLowerInvariant()] = $true
    }
    $ExtraStage = Join-Path $WorkDir "extra_lang"
    New-Item -ItemType Directory -Force -Path $ExtraStage | Out-Null
    foreach ($rawItem in ($ExtraLangSource -split ';')) {
        $item = $rawItem.Trim()
        if (-not $item) { continue }
        if (-not (Test-Path -LiteralPath $item)) { Fail "ExtraLangSource not found: $item" }
        $itemFull = (Resolve-Path -LiteralPath $item).Path
        if (Test-Path -LiteralPath $itemFull -PathType Leaf) {
            if ($itemFull -notmatch '\.iso$') { Fail "ExtraLangSource file must be an .iso or a folder: $itemFull" }
            Write-Host "  Extracting commentary/text (dt00_*.img, dt05_*.img) from extra ISO: $itemFull"
            $pyExtractLang = @'
import os, re, sys
sys.path.insert(0, sys.argv[1])
import extract_iso
iso_path, out_dir = sys.argv[2], sys.argv[3]
os.makedirs(out_dir, exist_ok=True)
pat = re.compile(r'^dt0[05]_[a-z]\.img$', re.IGNORECASE)
with open(iso_path, 'rb') as fh:
    base, desc = extract_iso.find_partition(fh)
    root_sector, root_size = extract_iso.read_volume_descriptor(fh, base)
    count = 0
    for path, entry in extract_iso.walk(fh, base, root_sector, root_size):
        if entry['is_dir']:
            continue
        name = os.path.basename(path)
        if pat.match(name):
            dst = os.path.join(out_dir, name)
            if os.path.exists(dst) and os.path.getsize(dst) == entry['size']:
                print(f'  kept cached {name}')
            else:
                sz_mb = entry['size'] / 1048576
                print(f'  extracting {name} ({sz_mb:.1f} MB)...')
                extract_iso.extract_file(fh, base, entry, dst)
            count += 1
    print(f'  extracted/verified {count} language archive(s) from ISO.')
'@
            $code = Invoke-Native { & $Python -c $pyExtractLang (Join-Path $RepoRoot "tools") $itemFull $ExtraStage }
            if ($code -ne 0) { Fail "Failed to extract language files from extra ISO (exit $code)." }
            foreach ($lf in (Get-ChildItem -LiteralPath $ExtraStage -Filter "dt0*.img" -File)) {
                if (-not $BaseNames.ContainsKey($lf.Name.ToLowerInvariant())) {
                    $ExtraLangFiles += $lf
                }
            }
        } else {
            Write-Host "  Scanning extra language folder: $itemFull"
            foreach ($lf in (Get-ChildItem -LiteralPath $itemFull -Filter "dt0*.img*" -File)) {
                $baseKey = ($lf.Name.ToLowerInvariant() -replace '\.lz4b$', '')
                if ($baseKey -match '^dt0[05]_[a-z]\.img$' -and -not $BaseNames.ContainsKey($baseKey)) {
                    $ExtraLangFiles += $lf
                }
            }
        }
    }
}

# ---------------------------------------------------------------------------------------------------------------
# 2. Optional custom icon (converted locally to 256x256 JPEG, never stored in git)
# ---------------------------------------------------------------------------------------------------------------
$IconArg = ""
if ($Icon) {
    if (-not (Test-Path -LiteralPath $Icon -PathType Leaf)) { Fail "Icon not found: $Icon" }
    $IconOut = Join-Path $WorkDir "pes13_icon.jpg"
    Write-Host "[2/6] Preparing 256x256 JPEG icon..."
    $pyIcon = "from PIL import Image, ImageOps; import sys; im=Image.open(sys.argv[1]).convert('RGB'); im=ImageOps.fit(im,(256,256),Image.Resampling.LANCZOS); im.save(sys.argv[2],'JPEG',quality=92)"
    $code = Invoke-Native { & $Python -c $pyIcon $Icon $IconOut }
    if ($code -ne 0) { Fail "Could not convert icon (install Pillow: pip install Pillow)." }
    $IconArg = "-DRENUT_ICON=$IconOut"
} else {
    Write-Host "[2/6] Icon: default (no custom icon selected)"
}

# ---------------------------------------------------------------------------------------------------------------
# 3. Codegen + post_codegen (incremental; skipped with -SkipCodegen if already generated)
# ---------------------------------------------------------------------------------------------------------------
if ($SkipCodegen -and (Test-Path (Join-Path $RepoRoot "app\generated\renut_init.cpp"))) {
    Write-Host "[3/6] Codegen: skipped (-SkipCodegen, using existing app\generated)"
} else {
    $RexglueExe = Join-Path $RepoRoot "sdk\out\win-amd64\rexglue.exe"
    if (-not (Test-Path -LiteralPath $RexglueExe)) {
        Write-Host "[3/6] Building host rexglue.exe..."
        Push-Location $RepoRoot
        try {
            $code = Invoke-Native { & (Join-Path $RepoRoot "tools\cfg_host_nx.bat") }
            if ($code -ne 0) { Fail "cfg_host_nx.bat failed (exit $code)." }
            $code = Invoke-Native { & (Join-Path $RepoRoot "tools\build_host_nx.bat") }
            if ($code -ne 0) { Fail "build_host_nx.bat failed (exit $code)." }
        } finally { Pop-Location }
    }
    Write-Host "[3/6] Running PowerPC -> C++ codegen and post_codegen..."
    Push-Location $RepoRoot
    try {
        $code = Invoke-Native { powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot "tools\codegen.ps1") }
        if ($code -ne 0) { Fail "codegen.ps1 failed (exit $code)." }
        $code = Invoke-Native { & $Python (Join-Path $RepoRoot "tools\post_codegen.py") }
        if ($code -ne 0) { Fail "post_codegen.py failed (exit $code)." }
    } finally { Pop-Location }
}

# ---------------------------------------------------------------------------------------------------------------
# 4. Build pes13-nx.nro (devkitA64, LTO, IN_PLACE=ON, GUARD_FORMS=OFF; uses PGO if pgo-inplace/ exists)
# ---------------------------------------------------------------------------------------------------------------
$BuildDir = Join-Path $WorkDir "switch-build"
$PgoDir = Join-Path $RepoRoot "pgo-inplace"
$UsePgo = (Test-Path -LiteralPath $PgoDir -PathType Container) -and ((Get-ChildItem -LiteralPath $PgoDir -Filter "*.gcda" -Recurse -ErrorAction SilentlyContinue | Measure-Object).Count -gt 0)
$PgoFlag = if ($UsePgo) { "-DBANJO_PGO=use" } else { "-DBANJO_PGO=off" }

Write-Host "[4/6] Building pes13-nx.nro (Jobs=$Jobs, LTO=ON, PGO=$(if ($UsePgo) {'use'} else {'off'}))..."
$env:BUILD_DIR = $BuildDir
$env:JOBS = "$Jobs"
$env:IN_PLACE = "ON"
$env:GUARD_FORMS = "OFF"
$extraFlags = "-DBANJO_SWITCH_LTO=ON $PgoFlag $IconArg"
$env:CMAKE_EXTRA = $extraFlags
Push-Location $RepoRoot
try {
    $null = Invoke-Native { & (Join-Path $RepoRoot "tools\build_switch.bat") }
} finally { Pop-Location }

$BuiltNro = Join-Path $BuildDir "renut.nro"
$BuiltElf = Join-Path $BuildDir "renut"
if (-not (Test-Path -LiteralPath $BuiltNro)) {
    Fail "Build finished without producing $BuiltNro."
}
if (Test-Path -LiteralPath $BuiltElf) {
    $code = Invoke-Native { & $Python (Join-Path $RepoRoot "tools\tests\exception_entry_reach_test.py") $BuiltElf }
    if ($code -ne 0) { Fail "exception_entry_reach_test.py failed on $BuiltElf." }
}

# ---------------------------------------------------------------------------------------------------------------
# 5. Optional lossless ZXC (.lz4b v2) compression for dt*.img (keeps .lz4b only when saving >= 8%)
# ---------------------------------------------------------------------------------------------------------------
$PackedDir = Join-Path $WorkDir "packed"
$PackedMap = @{}
if ($CompressData -eq "auto") {
    Write-Host "[5/6] Selective lossless ZXC (.lz4b) compression for dt*.img (threshold >= 8% savings)..."
    New-Item -ItemType Directory -Force -Path $PackedDir | Out-Null
    $ZxcbExe = Join-Path $RepoRoot "out\zxcb_pack.exe"
    if (-not (Test-Path -LiteralPath $ZxcbExe)) {
        Write-Host "  Building out\zxcb_pack.exe..."
        $clangBin = "C:\devkitPro\msys2\clang64\bin"
        if (-not (Test-Path (Join-Path $clangBin "clang++.exe"))) {
            Write-Host "  WARNING: clang64 not found; skipping ZXC compression."
            $CompressData = "skip"
        } else {
            $env:PATH = "$clangBin;$env:PATH"
            New-Item -ItemType Directory -Force -Path (Join-Path $RepoRoot "out") | Out-Null
            $lz = Join-Path $RepoRoot "app\thirdparty\reblue-XenosRecomp\thirdparty\smol-v\testing\external\lz4"
            Push-Location $RepoRoot
            try {
                $code = Invoke-Native {
                    clang++ -O2 -DZXC_STATIC_DEFINE -DZXC_ONLY_DEFAULT -DZXC_FUNCTION_SUFFIX=_default `
                        -Isdk/thirdparty/zxc/include -Isdk/thirdparty/zxc/src/lib -Isdk/thirdparty/zxc/src/lib/vendors `
                        -x c sdk/thirdparty/zxc/src/lib/zxc_common.c sdk/thirdparty/zxc/src/lib/zxc_pivco_tables.c `
                        sdk/thirdparty/zxc/src/lib/zxc_dict.c sdk/thirdparty/zxc/src/lib/zxc_dispatch.c `
                        sdk/thirdparty/zxc/src/lib/zxc_pstream.c sdk/thirdparty/zxc/src/lib/zxc_seekable.c `
                        sdk/thirdparty/zxc/src/lib/zxc_compress.c sdk/thirdparty/zxc/src/lib/zxc_decompress.c `
                        sdk/thirdparty/zxc/src/lib/zxc_huffman.c -I"$lz" "$lz\lz4.c" "$lz\lz4hc.c" `
                        -x c++ tools/zxcb_pack.cpp -municode -o out/zxcb_pack.exe
                }
                if ($code -ne 0) { Write-Host "  WARNING: zxcb_pack build failed; skipping compression."; $CompressData = "skip" }
            } finally { Pop-Location }
        }
    }
    if ($CompressData -eq "auto") {
        $env:PATH = "C:\devkitPro\msys2\clang64\bin;$env:PATH"
        $savedBytes = 0
        $AllImgs = @()
        $AllImgs += @(Get-ChildItem -LiteralPath $GamePath -Filter "dt*.img" -File)
        $AllImgs += @($ExtraLangFiles | Where-Object { $_.Extension -ieq ".img" })
        foreach ($img in $AllImgs) {
            if ($img.Length -lt 16MB) { continue }
            $dst = Join-Path $PackedDir ($img.Name + ".lz4b")
            $skipMarker = Join-Path $PackedDir ($img.Name + ".skip")
            if (Test-Path -LiteralPath $skipMarker) { continue }
            if (-not (Test-Path -LiteralPath $dst)) {
                $null = Invoke-Native { & $ZxcbExe $img.FullName $dst 7 512 }
            }
            if (Test-Path -LiteralPath $dst) {
                $packedLen = (Get-Item -LiteralPath $dst).Length
                $ratio = [double]$packedLen / [double]$img.Length
                if ($ratio -le 0.92) {
                    $PackedMap[$img.Name.ToLowerInvariant()] = $dst
                    $savedBytes += ($img.Length - $packedLen)
                } else {
                    Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
                    Set-Content -LiteralPath $skipMarker -Value "ratio=$ratio"
                }
            }
        }
        Write-Host ("  Compressed {0} archive(s), saved {1:N1} MB (lossless, transparent in VFS)." -f $PackedMap.Count, ($savedBytes / 1MB))
    }
} else {
    Write-Host "[5/6] Data compression: skipped"
}

# ---------------------------------------------------------------------------------------------------------------
# 6. Assemble SD card folder (switch\pes13-nx\)
# ---------------------------------------------------------------------------------------------------------------
Write-Host "[6/6] Assembling SD card folder ($SdDir)..."
Copy-Item -LiteralPath $BuiltNro -Destination (Join-Path $SdDir "pes13-nx.nro") -Force
New-Item -ItemType Directory -Force -Path (Join-Path $SdDir "logs") | Out-Null
$DefaultToml = Join-Path $RepoRoot "app\katamari_switch.toml"
$OutToml = Join-Path $SdDir "pes2013.toml"
if ((Test-Path -LiteralPath $DefaultToml) -and -not (Test-Path -LiteralPath $OutToml)) {
    Copy-Item -LiteralPath $DefaultToml -Destination $OutToml -Force
}

function Place-File([string]$src, [string]$dst) {
    if (Test-Path -LiteralPath $dst -PathType Leaf) {
        if ((Get-Item -LiteralPath $dst).Length -eq (Get-Item -LiteralPath $src).Length) { return }
        Remove-Item -LiteralPath $dst -Force
    }
    $dir = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if ($GameCopy -eq "link") {
        try { New-Item -ItemType HardLink -Path $dst -Target $src -ErrorAction Stop | Out-Null; return } catch {}
    }
    Copy-Item -LiteralPath $src -Destination $dst -Force
}

if ($GameCopy -ne "skip") {
    $GameRootOut = Join-Path $SdDir "game_root"
    New-Item -ItemType Directory -Force -Path $GameRootOut | Out-Null
    foreach ($f in (Get-ChildItem -LiteralPath $GamePath -File)) {
        $key = $f.Name.ToLowerInvariant()
        if ($PackedMap.ContainsKey($key)) {
            Place-File $PackedMap[$key] (Join-Path $GameRootOut ($f.Name + ".lz4b"))
        } else {
            Place-File $f.FullName (Join-Path $GameRootOut $f.Name)
        }
    }
    foreach ($lf in $ExtraLangFiles) {
        $key = $lf.Name.ToLowerInvariant()
        if ($PackedMap.ContainsKey($key)) {
            Place-File $PackedMap[$key] (Join-Path $GameRootOut ($lf.Name + ".lz4b"))
        } else {
            Place-File $lf.FullName (Join-Path $GameRootOut $lf.Name)
        }
    }
    if ($ExtraLangFiles.Count -gt 0) {
        Write-Host "  Extra region language files added to game_root/: $($ExtraLangFiles.Count)"
    }
}

if ($DlcDir -and (Test-Path -LiteralPath $DlcDir -PathType Container)) {
    $DlcOut = Join-Path $SdDir "dlc"
    New-Item -ItemType Directory -Force -Path $DlcOut | Out-Null
    $dlcCount = 0
    $DlcScanRoots = @($DlcDir)
    $Zips = @(Get-ChildItem -LiteralPath $DlcDir -Filter "*.zip" -File -Recurse)
    if ($Zips.Count -gt 0) {
        $ZipStage = Join-Path $WorkDir "dlc_zips"
        New-Item -ItemType Directory -Force -Path $ZipStage | Out-Null
        foreach ($z in $Zips) {
            $sub = Join-Path $ZipStage ([System.IO.Path]::GetFileNameWithoutExtension($z.Name))
            if (-not (Test-Path -LiteralPath $sub)) {
                Expand-Archive -LiteralPath $z.FullName -DestinationPath $sub -Force
            }
        }
        $DlcScanRoots += $ZipStage
    }
    $SeenDlc = @{}
    foreach ($root in $DlcScanRoots) {
        foreach ($df in (Get-ChildItem -LiteralPath $root -Recurse -File)) {
            if ($df.Length -lt 4096 -or $SeenDlc.ContainsKey($df.Name)) { continue }
            $fs = [System.IO.File]::OpenRead($df.FullName)
            $hdr = New-Object byte[] 4
            $null = $fs.Read($hdr, 0, 4)
            $fs.Close()
            $magic = [System.Text.Encoding]::ASCII.GetString($hdr)
            if ($magic -eq "LIVE" -or $magic -eq "PIRS" -or $magic -eq "CON ") {
                Place-File $df.FullName (Join-Path $DlcOut $df.Name)
                $SeenDlc[$df.Name] = $true
                $dlcCount++
            }
        }
    }
    Write-Host "  DLC packages copied to dlc/: $dlcCount"
}

$sw.Stop()
$min = [math]::Floor($sw.Elapsed.TotalMinutes)
Write-Host ""
Write-Host "Done in $min min $($sw.Elapsed.Seconds) s."
Write-Host "SD card folder ready: $SdDir"
Write-Host "Copy the 'switch' folder inside $OutDir to the root of your Switch microSD card."
exit 0
