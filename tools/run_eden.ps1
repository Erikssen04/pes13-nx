# pes13-nx (2026-12-10): one run of the NRO in Eden (yuzu fork), as tools/run_ryujinx.ps1 does for Ryujinx.
# Eden runs portable from local\eden (copy of the user's Eden install; its own user\ folder: keys, sdmc, logs), so the
# user's %APPDATA%\eden is never touched. Correctness only: never for performance.
#   powershell -File tools/run_eden.ps1 -Seconds 240 -Name eden1 -Build switch-guard [-Toml local/emu_log.toml]
# SD layout as in Ryujinx's: sdmc\switch\katamari-nx\{katamari-nx.nro, katamari.toml, game_root -> game\files}
# (game_root is a junction: never delete it recursively, rmdir it).
param([int]$Seconds = 240, [string]$Name = "eden", [string]$Toml = "", [double]$MinCommitGB = 12, [string]$Build = "switch-guard")
$root = Split-Path -Parent $PSScriptRoot
$edenDir = if ($env:EDEN_DIR) { $env:EDEN_DIR } else { Join-Path $root "local\eden" }
$eden = Join-Path $edenDir "eden.exe"
$user = Join-Path $edenDir "user"
$sd = Join-Path $user "sdmc\switch\katamari-nx"
$nro = Join-Path $sd "katamari-nx.nro"
$out = Join-Path $root "out\emu_runs\$Name"
if (-not (Test-Path $eden)) { Write-Output "no eden.exe at $eden"; exit 4 }
if (Get-Process -Name eden, Ryujinx -ErrorAction SilentlyContinue) { Write-Output "an emulator is running: not starting"; exit 2 }
$os = Get-CimInstance Win32_OperatingSystem
$freeCommit = $os.FreeVirtualMemory / 1MB
if ($freeCommit -lt $MinCommitGB) { Write-Output ("free commit memory {0:N1} GB < {1} GB: not starting" -f $freeCommit, $MinCommitGB); exit 3 }
$built = Join-Path $root "app\out\$Build\renut.nro"
if (-not (Test-Path $built)) { Write-Output "no NRO at $built"; exit 4 }
Copy-Item $built $nro -Force
$glsl = Join-Path $root "app\out\renut_switch\deko3d_glsl.bin"
if (Test-Path $glsl) { Copy-Item $glsl (Join-Path $sd "deko3d_glsl.bin") -Force } else { Write-Output "warning: no GLSL package at $glsl (no game shaders)" }
$sdToml = Join-Path $sd "katamari.toml"
$savedToml = Join-Path $root "out\eden_sd_toml_saved.toml"
if ($Toml) { if (Test-Path $sdToml) { Copy-Item $sdToml $savedToml -Force } else { Remove-Item $savedToml -ErrorAction SilentlyContinue }; Copy-Item $Toml $sdToml -Force }
New-Item -ItemType Directory -Force $out | Out-Null
$logs = Join-Path $sd "logs"
if (Test-Path $logs) { Remove-Item -Recurse -Force $logs }
# Without argv[0] the rexglue logs land in the working folder (see run_ryujinx.ps1): cleared before, collected after.
$swRoot = Split-Path -Parent $sd
$rexLogs = @("banjo_profiler.log", "rex_profile.log", "rex_stderr.log", "rex_crash.log", "stall_dump")
foreach ($f in $rexLogs) { $p0 = Join-Path $swRoot $f; if (Test-Path $p0) { Remove-Item -Force $p0 } }
$edenLog = Join-Path $user "log"
if (Test-Path $edenLog) { Get-ChildItem $edenLog -File | Remove-Item -Force }
$started = Get-Date
$p = Start-Process -FilePath $eden -ArgumentList @("-g", "`"$nro`"") -WorkingDirectory $edenDir -PassThru -WindowStyle Minimized `
     -RedirectStandardOutput (Join-Path $out "eden_stdout.txt") -RedirectStandardError (Join-Path $out "eden_stderr.txt")
Write-Output ("started Eden pid {0} (free commit {1:N1} GB)" -f $p.Id, $freeCommit)
$deadline = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $deadline -and -not $p.HasExited) { Start-Sleep -Seconds 3 }
if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force; Write-Output "stopped pid $($p.Id) after $Seconds s" }
else { Write-Output "Eden exited by itself (code $($p.ExitCode))" }
Start-Sleep -Seconds 2
if (Test-Path $logs) { Copy-Item -Recurse $logs (Join-Path $out "logs") -Force }
foreach ($f in $rexLogs) { $p0 = Join-Path $swRoot $f; if (Test-Path $p0) { Copy-Item $p0 (Join-Path $out $f) -Force } }
if (Test-Path $edenLog) { Copy-Item -Recurse $edenLog (Join-Path $out "eden_log") -Force }
if ($Toml) { if (Test-Path $savedToml) { Copy-Item $savedToml $sdToml -Force; Remove-Item $savedToml } else { Remove-Item $sdToml -ErrorAction SilentlyContinue }; Write-Output "the SD's toml put back" }
Get-ChildItem $sd -Filter "*.png" -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $started } |
    Move-Item -Destination $out -Force
Get-ChildItem $out -Recurse | Select-Object FullName, Length
