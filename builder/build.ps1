<#
.SYNOPSIS
    pes13-nx local builder (Windows, Docker) by Erikssen04.
.DESCRIPTION
    Builds pes13-nx.nro and assembles a ready-to-copy Nintendo Switch microSD folder (<OutDir>\switch\pes13-nx\)
    from YOUR OWN copy of Pro Evolution Soccer 2013 (Xbox 360 EU or USA, Title ID 4B4E084C), using Docker.
    No devkitPro, Python, or Visual Studio installation is required on Windows: everything compiles inside Docker.
    Nothing derived from the game is downloaded or shipped: everything is made locally from your files.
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
    [int]$Jobs = 0,
    [switch]$SkipCodegen,
    [switch]$Clean,
    [switch]$DeleteCache,
    [switch]$Yes
)

$ErrorActionPreference = "Stop"
$TOOLS_IMAGE = "pes13-nx-tools:2"
$DEVKIT_IMAGE = "pes13-nx-devkit:1"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if (-not $OutDir) { $OutDir = Join-Path $RepoRoot "build\sd" }
if (-not $WorkDir) {
    $LocalApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
    $outRoot = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($OutDir))
    $appRoot = [System.IO.Path]::GetPathRoot($LocalApp)
    if ($outRoot -and $appRoot -and ($outRoot -ine $appRoot)) {
        $WorkDir = Join-Path ([System.IO.Path]::GetFullPath($OutDir)) "_builder_cache"
    } else {
        $WorkDir = Join-Path $LocalApp "pes13-nx-builder"
    }
}
$DockerBin = Join-Path $env:ProgramFiles "Docker\Docker\resources\bin"
if (Test-Path $DockerBin) { $env:PATH = "$DockerBin;$env:PATH" }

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

function Test-Quiet([string[]]$argv) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & $argv[0] $argv[1..($argv.Count - 1)] *> $null } catch {}
    $ok = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $prev
    return $ok
}

Write-Host "pes13-nx local builder (Erikssen04) - unofficial fan project; needs your own copy of the game."
Write-Host ""

# ---------------------------------------------------------------------------------------------------------------
# -DeleteCache: wipe the build cache and stop (no game, no Docker).
# ---------------------------------------------------------------------------------------------------------------
if ($DeleteCache) {
    $full = [System.IO.Path]::GetFullPath($WorkDir).TrimEnd('\')
    $home1 = if ($env:USERPROFILE) { $env:USERPROFILE.TrimEnd('\') } else { "" }
    if (-not [System.IO.Path]::GetFileName($full) -or [System.IO.Path]::GetPathRoot($full).TrimEnd('\') -eq $full -or $full -eq $home1 -or $full -eq $RepoRoot.TrimEnd('\')) {
        Fail "refusing to delete '$full': it is not a build cache folder."
    }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) {
        Write-Host "There is no build cache at $full. Nothing to delete."
        exit 0
    }
    $keep = @("gui-settings.json", "gui-last-run.log", "run_task.ps1")
    $items = @(Get-ChildItem -LiteralPath $full -Force | Where-Object { $keep -notcontains $_.Name })
    if ($items.Count -eq 0) { Write-Host "The build cache at $full is already empty."; exit 0 }
    Write-Host "Measuring the build cache ($full)..."
    $bytes = 0
    foreach ($it in $items) {
        if ($it.PSIsContainer) { $bytes += (Get-ChildItem -LiteralPath $it.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum }
        else { $bytes += $it.Length }
    }
    $gb = [math]::Round($bytes / 1GB, 2)
    Write-Host ""
    Write-Host "WARNING: this deletes the build cache: $full ($gb GB)."
    Write-Host "  The next build starts from scratch (host tools, codegen, shaders and .nro)."
    Write-Host "  Not deleted: your game files, the output folder, the SD card and the Docker images (docker rmi $TOOLS_IMAGE $DEVKIT_IMAGE)."
    if (-not $Yes) {
        $ans = ""
        try { $ans = Read-Host "Type YES to delete it" } catch {}
        if ($ans -cne "YES") { Write-Host "Cancelled. Nothing was deleted."; exit 1 }
    }
    $failed = 0
    foreach ($it in $items) {
        try { Remove-Item -LiteralPath $it.FullName -Recurse -Force -ErrorAction Stop }
        catch { $failed++; Write-Host "  could not delete $($it.Name): $($_.Exception.Message)" }
    }
    if (Get-Command docker -ErrorAction SilentlyContinue) {
        $Sha = [System.Security.Cryptography.SHA256]::Create()
        $Id = -join ($Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes((Resolve-Path -LiteralPath $full).Path.ToLowerInvariant()))[0..5] | ForEach-Object { $_.ToString("x2") })
        foreach ($d in @("src_stage", "build-nro", "host-tools", "shaders")) { & docker volume rm -f "pes13-nx-$Id-$d" 2>$null | Out-Null }
    }
    if ($failed -gt 0) { Fail "$failed item(s) could not be deleted (is Docker still using them?). Close them and try again." }
    Write-Host "Build cache deleted ($gb GB freed)."
    exit 0
}

if (-not $GameSource) { Fail "-GameSource is required (PES 2013 EU or USA .iso or extracted folder)." }
if (-not (Test-Path -LiteralPath $GameSource)) { Fail "GameSource not found: $GameSource" }

$SourceFull = (Resolve-Path -LiteralPath $GameSource).Path
$GameIsIso = 0
if (Test-Path -LiteralPath $SourceFull -PathType Leaf) {
    if ($SourceFull -notmatch '\.iso$') { Fail "GameSource file must be an .iso or an extracted game folder." }
    $GameIsIso = 1
} else {
    if (-not (Test-Path -LiteralPath (Join-Path $SourceFull "default.xex") -PathType Leaf)) {
        Fail "default.xex not found in '$SourceFull'. Select the extracted PES 2013 folder or .iso file."
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------------------------------------------
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail "Docker Desktop is not installed. Install it (https://www.docker.com/products/docker-desktop/), or double-click 'pes13-nx Builder.bat' to install it automatically."
}
if (-not (Test-Quiet @("docker", "info"))) {
    $dd = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
    if (Test-Path -LiteralPath $dd) {
        Write-Host "Starting Docker Desktop..."
        Start-Process -FilePath $dd
        for ($i = 0; $i -lt 60 -and -not (Test-Quiet @("docker", "info")); $i++) { Start-Sleep -Seconds 2 }
    }
    if (-not (Test-Quiet @("docker", "info"))) {
        Fail "Docker Desktop is not running. Start it, wait until it says 'Engine running', and run this again."
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Folders and free space
# ---------------------------------------------------------------------------------------------------------------
if ($Clean -and (Test-Path -LiteralPath $WorkDir)) {
    Write-Host "Cleaning the build cache ($WorkDir)..."
    $keep = @("gui-settings.json", "gui-last-run.log", "run_task.ps1")
    foreach ($it in (Get-ChildItem -LiteralPath $WorkDir -Force | Where-Object { $keep -notcontains $_.Name })) {
        Remove-Item -LiteralPath $it.FullName -Recurse -Force
    }
}
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$WorkDir = (Resolve-Path -LiteralPath $WorkDir).Path
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$SdDir = Join-Path $OutDir "switch\pes13-nx"
New-Item -ItemType Directory -Force -Path $SdDir | Out-Null

function Get-FreeGB([string]$path) {
    $root = [System.IO.Path]::GetPathRoot($path)
    try { return [math]::Floor((New-Object System.IO.DriveInfo($root)).AvailableFreeSpace / 1GB) } catch { return 9999 }
}
if ((Get-FreeGB $WorkDir) -lt 16) { Write-Host "WARNING: less than 16 GB free for the build cache ($WorkDir)." }
if ($GameCopy -eq "copy" -and (Get-FreeGB $OutDir) -lt 8) { Write-Host "WARNING: less than 8 GB free in $OutDir for the game files." }

function Ensure-Image([string]$tag, [string]$dockerfile) {
    $id = (& docker image ls -q $tag 2>$null)
    if (-not $id) {
        Write-Host "  Preparing Docker image $tag (first run only; downloads ~1-2 GB)..."
        $dfPath = Join-Path $PSScriptRoot "docker\$dockerfile"
        $ctxPath = Join-Path $PSScriptRoot "docker"
        $code = Invoke-Native { docker build --platform linux/amd64 -q -t $tag -f $dfPath $ctxPath }
        if ($code -ne 0) { Fail "Failed to build Docker image $tag (exit $code)." }
    }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
Ensure-Image $TOOLS_IMAGE "tools.Dockerfile"
Ensure-Image $DEVKIT_IMAGE "devkit.Dockerfile"

# Optional icon staged into $WorkDir\icon.in
Remove-Item -LiteralPath (Join-Path $WorkDir "icon.in") -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $WorkDir "icon.jpg") -Force -ErrorAction SilentlyContinue
if ($Icon) {
    if (-not (Test-Path -LiteralPath $Icon -PathType Leaf)) { Fail "Icon not found: $Icon" }
    Copy-Item -LiteralPath $Icon -Destination (Join-Path $WorkDir "icon.in") -Force
}

# The heavy folders of the build cache live in Docker volumes: thousands of small files read and written through a Windows
# or macOS folder mounted into Docker are some 60 times slower. The rest (icon, game files, the finished NRO) stays in the cache folder.
$Sha = [System.Security.Cryptography.SHA256]::Create()
$Id = -join ($Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($WorkDir.ToLowerInvariant()))[0..5] | ForEach-Object { $_.ToString("x2") })
$CacheVols = @()
foreach ($d in @("src_stage", "build-nro", "host-tools", "shaders")) {
    if ($Clean -and $d -ne "host-tools") { & docker volume rm -f "pes13-nx-$Id-$d" 2>$null | Out-Null }
    $CacheVols += @("-v", "pes13-nx-$Id-${d}:/work/$d")
}

# Prepare Docker volume mounts and environment
$VolArgs = @(
    "-v", "${RepoRoot}:/src:ro",
    "-v", "${WorkDir}:/work"
) + $CacheVols
if ($GameIsIso -eq 1) {
    $VolArgs += @("-v", "${SourceFull}:/game_in.iso:ro")
} else {
    $VolArgs += @("-v", "${SourceFull}:/game_dir:ro")
}

$ExtraIdx = 0
if ($ExtraLangSource) {
    foreach ($rawItem in ($ExtraLangSource -split ';')) {
        $item = $rawItem.Trim()
        if (-not $item) { continue }
        if (-not (Test-Path -LiteralPath $item)) { Fail "ExtraLangSource not found: $item" }
        $itemFull = (Resolve-Path -LiteralPath $item).Path
        $VolArgs += @("-v", "${itemFull}:/extra_${ExtraIdx}:ro")
        $ExtraIdx++
    }
}

$EnvArgs = @(
    "-e", "PES13_STAGE_COPY=1",
    "-e", "PES13_GAME_IS_ISO=$GameIsIso",
    "-e", "PES13_EXTRA_LANG_COUNT=$ExtraIdx",
    "-e", "PES13_COMPRESS=$CompressData",
    "-e", "PES13_SKIP_CODEGEN=$(if ($SkipCodegen) { 1 } else { 0 })"
)
if ($Jobs -gt 0) { $EnvArgs += @("-e", "PES13_JOBS=$Jobs") }
if ($env:PES13_PGO) { $EnvArgs += @("-e", "PES13_PGO=$($env:PES13_PGO)") }  # off, use or generate (builder/inner/nro.sh)

# Steps 1-3, 5: Host tools, ISO/language extraction, codegen, shaders, optional ZXC compression
$dockerArgs1 = @("run", "--rm", "--platform", "linux/amd64") + $EnvArgs + $VolArgs + @(
    "-w", "/work", $TOOLS_IMAGE,
    "sh", "-c", "tr -d '\r' < /src/builder/inner/host_and_gen.sh > /tmp/step && exec bash /tmp/step"
)
$code = Invoke-Native { & docker @dockerArgs1 }
if ($code -ne 0) { Fail "Host tools / codegen / shaders step failed (exit $code)." }

# Step 4: Compile pes13-nx.nro with devkitA64
$dockerArgs2 = @("run", "--rm", "--platform", "linux/amd64") + $EnvArgs + @(
    "-v", "${RepoRoot}:/src:ro",
    "-v", "${WorkDir}:/work"
) + $CacheVols + @(
    "-w", "/work", $DEVKIT_IMAGE,
    "sh", "-c", "tr -d '\r' < /src/builder/inner/nro.sh > /tmp/step && exec bash /tmp/step"
)
$code = Invoke-Native { & docker @dockerArgs2 }
if ($code -ne 0) { Fail "Switch .nro build step failed (exit $code)." }

# ---------------------------------------------------------------------------------------------------------------
# 6. Assemble SD card folder (<OutDir>\switch\pes13-nx\)
# ---------------------------------------------------------------------------------------------------------------
Write-Host "[6/6] Assembling SD card folder ($SdDir)..."
$BuiltNro = Join-Path $WorkDir "pes13-nx.nro"
if (-not (Test-Path -LiteralPath $BuiltNro -PathType Leaf)) { Fail "Built NRO not found: $BuiltNro" }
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
    $BaseFilesDir = if ($GameIsIso -eq 1) { Join-Path $WorkDir "game_files" } else { $SourceFull }
    $PackedDir = Join-Path $WorkDir "packed"

    foreach ($f in (Get-ChildItem -LiteralPath $BaseFilesDir -File)) {
        $packed = Join-Path $PackedDir ($f.Name + ".lz4b")
        if ($CompressData -eq "auto" -and (Test-Path -LiteralPath $packed -PathType Leaf)) {
            Place-File $packed (Join-Path $GameRootOut ($f.Name + ".lz4b"))
        } else {
            Place-File $f.FullName (Join-Path $GameRootOut $f.Name)
        }
    }

    $ExtraStage = Join-Path $WorkDir "extra_lang"
    if (Test-Path -LiteralPath $ExtraStage -PathType Container) {
        $extraAdded = 0
        foreach ($lf in (Get-ChildItem -LiteralPath $ExtraStage -File)) {
            $packed = Join-Path $PackedDir ($lf.Name + ".lz4b")
            if ($CompressData -eq "auto" -and (Test-Path -LiteralPath $packed -PathType Leaf)) {
                Place-File $packed (Join-Path $GameRootOut ($lf.Name + ".lz4b"))
            } else {
                Place-File $lf.FullName (Join-Path $GameRootOut $lf.Name)
            }
            $extraAdded++
        }
        if ($extraAdded -gt 0) { Write-Host "  Extra region language files added to game_root/: $extraAdded" }
    }
}

if ($DlcDir -and (Test-Path -LiteralPath $DlcDir -PathType Container)) {
    $DlcFull = (Resolve-Path -LiteralPath $DlcDir).Path
    $DlcOut = Join-Path $SdDir "dlc"
    New-Item -ItemType Directory -Force -Path $DlcOut | Out-Null
    $dlcCount = 0
    $DlcScanRoots = @($DlcFull)
    $Zips = @(Get-ChildItem -LiteralPath $DlcFull -Filter "*.zip" -File -Recurse)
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
