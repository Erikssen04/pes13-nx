# pes13-nx Builder (Windows PowerShell 5.1 WinForms GUI), launched by "pes13-nx Builder.bat" in the repository root.
# Follows the ttt2-nx builder design: Docker-based, automatic Docker Desktop install/start, live log, SD copy, cache cleanup.
# Keep this file pure ASCII (PowerShell 5.1 reads BOM-less scripts in ANSI).

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$DOCKER_URL = "https://desktop.docker.com/win/main/amd64/Docker%20Desktop%20Installer.exe"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$LocalApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
$WorkDir = Join-Path $LocalApp "pes13-nx-builder"
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$SettingsFile = Join-Path $WorkDir "gui-settings.json"
$LogFile = Join-Path $WorkDir "gui-last-run.log"
$DefaultOut = Join-Path $RepoRoot "build\sd"

$DockerBin = Join-Path $env:ProgramFiles "Docker\Docker\resources\bin"
$DockerDesktop = Join-Path $env:ProgramFiles "Docker\Docker\Docker Desktop.exe"
if (Test-Path $DockerBin) { $env:PATH = "$DockerBin;$env:PATH" }

# Palette (PES pitch green + clean light cards)
$C_BG = [System.Drawing.Color]::FromArgb(242, 245, 243)
$C_CARD = [System.Drawing.Color]::White
$C_HDR = [System.Drawing.Color]::FromArgb(18, 92, 48)
$C_ACCENT = [System.Drawing.Color]::FromArgb(26, 132, 68)
$C_SEC_BG = [System.Drawing.Color]::FromArgb(228, 244, 234)
$C_SEC_FG = [System.Drawing.Color]::FromArgb(18, 92, 48)
$C_LOG_BG = [System.Drawing.Color]::FromArgb(24, 24, 27)
$C_LOG_FG = [System.Drawing.Color]::FromArgb(228, 228, 231)
$C_OK = [System.Drawing.Color]::FromArgb(22, 128, 61)
$C_WARN = [System.Drawing.Color]::FromArgb(180, 83, 9)

$CompressModes = @(
    @{ Label = "Automatic lossless ZXC (recommended, saves ~500-700 MB)"; Value = "auto" },
    @{ Label = "Don't compress (keep original dt*.img files)"; Value = "skip" }
)
$CopyModes = @(
    @{ Label = "Copy the game into the output folder"; Value = "copy" },
    @{ Label = "Hard links (same disk only, no extra space)"; Value = "link" },
    @{ Label = "Don't copy the game (I will copy it myself)"; Value = "skip" }
)

$script:ActiveProc = $null
$script:LogPos = 0

function Load-Settings {
    $d = @{ game = ""; extra = ""; dlc = ""; icon = ""; out = $DefaultOut; compress = "auto"; copy = "copy" }
    if (Test-Path -LiteralPath $SettingsFile) {
        try {
            $j = Get-Content -LiteralPath $SettingsFile -Raw | ConvertFrom-Json
            foreach ($k in @("game", "extra", "dlc", "icon", "out", "compress", "copy")) { if ($j.$k) { $d[$k] = [string]$j.$k } }
        } catch {}
    }
    return $d
}

function Save-Settings {
    [ordered]@{
        game = $tbGame.Text.Trim(); extra = $tbExtra.Text.Trim(); dlc = $tbDlc.Text.Trim()
        icon = $tbIcon.Text.Trim(); out = $tbOut.Text.Trim()
        compress = $CompressModes[$cbCompress.SelectedIndex].Value
        copy = $CopyModes[$cbCopy.SelectedIndex].Value
    } | ConvertTo-Json | Set-Content -LiteralPath $SettingsFile -Encoding UTF8
}

function Test-Quiet([string[]]$argv) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { & $argv[0] $argv[1..($argv.Count - 1)] *> $null } catch {}
    $ok = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $prev
    return $ok
}
function Test-DockerReady { return (Test-Quiet @("docker", "info")) }

function Log-Line([string]$msg) { $tbLog.AppendText($msg + [Environment]::NewLine) }
function Show-Err([string]$msg) { [System.Windows.Forms.MessageBox]::Show($msg, "pes13-nx Builder", "OK", "Error") | Out-Null }

function New-Btn([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$primary) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = "Flat"
    if ($primary) {
        $b.FlatAppearance.BorderSize = 0
        $b.BackColor = $C_ACCENT
        $b.ForeColor = [System.Drawing.Color]::White
        $b.Font = New-Object System.Drawing.Font("Segoe UI", 9.5, [System.Drawing.FontStyle]::Bold)
    } else {
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(168, 212, 184)
        $b.BackColor = $C_SEC_BG
        $b.ForeColor = $C_SEC_FG
    }
    return $b
}

function New-Group([string]$text, [int]$y, [int]$h) {
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $text
    $g.BackColor = $C_CARD
    $g.ForeColor = $C_HDR
    $g.Location = New-Object System.Drawing.Point(14, $y)
    $g.Size = New-Object System.Drawing.Size(756, $h)
    $g.Anchor = "Top,Left,Right"
    $form.Controls.Add($g)
    return $g
}

function Add-PathRow($parent, [int]$y, [string]$label, [string]$btnText) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $label
    $l.ForeColor = [System.Drawing.Color]::Black
    $l.Location = New-Object System.Drawing.Point(12, ($y + 4))
    $l.Size = New-Object System.Drawing.Size(140, 20)
    $parent.Controls.Add($l)
    $t = New-Object System.Windows.Forms.TextBox
    $t.Location = New-Object System.Drawing.Point(154, $y)
    $t.Size = New-Object System.Drawing.Size(490, 24)
    $t.Anchor = "Top,Left,Right"
    $parent.Controls.Add($t)
    $b = New-Btn $btnText 652 ($y - 1) 92 26 $false
    $b.Anchor = "Top,Right"
    $parent.Controls.Add($b)
    return @($t, $b)
}

function Add-DualPathRow($parent, [int]$y, [string]$label, [string]$btn1Text, [string]$btn2Text) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $label
    $l.ForeColor = [System.Drawing.Color]::Black
    $l.Location = New-Object System.Drawing.Point(12, ($y + 4))
    $l.Size = New-Object System.Drawing.Size(140, 20)
    $parent.Controls.Add($l)
    $t = New-Object System.Windows.Forms.TextBox
    $t.Location = New-Object System.Drawing.Point(154, $y)
    $t.Size = New-Object System.Drawing.Size(420, 24)
    $t.Anchor = "Top,Left,Right"
    $parent.Controls.Add($t)
    $b1 = New-Btn $btn1Text 580 ($y - 1) 76 26 $false
    $b1.Anchor = "Top,Right"
    $parent.Controls.Add($b1)
    $b2 = New-Btn $btn2Text 662 ($y - 1) 82 26 $false
    $b2.Anchor = "Top,Right"
    $parent.Controls.Add($b2)
    return @($t, $b1, $b2)
}

function Add-ComboRow($parent, [int]$y, [string]$label, $items) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $label
    $l.ForeColor = [System.Drawing.Color]::Black
    $l.Location = New-Object System.Drawing.Point(12, ($y + 4))
    $l.Size = New-Object System.Drawing.Size(140, 20)
    $parent.Controls.Add($l)
    $c = New-Object System.Windows.Forms.ComboBox
    $c.DropDownStyle = "DropDownList"
    $c.Location = New-Object System.Drawing.Point(154, $y)
    $c.Size = New-Object System.Drawing.Size(420, 24)
    foreach ($i in $items) { [void]$c.Items.Add($i.Label) }
    $parent.Controls.Add($c)
    return $c
}

function Select-Value($combo, $items, [string]$value) {
    for ($i = 0; $i -lt $items.Count; $i++) { if ($items[$i].Value -eq $value) { $combo.SelectedIndex = $i; return } }
    $combo.SelectedIndex = 0
}

function Refresh-Drives {
    $cbDrive.Items.Clear()
    foreach ($v in (Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=2" -ErrorAction SilentlyContinue)) {
        $name = if ($v.VolumeName) { $v.VolumeName } else { "Removable" }
        [void]$cbDrive.Items.Add("$($v.DeviceID) ($name)")
    }
    if ($cbDrive.Items.Count -gt 0) { $cbDrive.SelectedIndex = 0 }
}

function Get-SdDir {
    $o = $tbOut.Text.Trim()
    if (-not $o) { $o = $DefaultOut }
    return (Join-Path $o "switch\pes13-nx")
}

function Get-CacheDir {
    $o = $tbOut.Text.Trim()
    if (-not $o) { $o = $DefaultOut }
    try {
        $fullOut = [System.IO.Path]::GetFullPath($o)
        $outRoot = [System.IO.Path]::GetPathRoot($fullOut)
        $appRoot = [System.IO.Path]::GetPathRoot($LocalApp)
        if ($outRoot -and $appRoot -and ($outRoot -ine $appRoot)) {
            return (Join-Path $fullOut "_builder_cache")
        }
    } catch {}
    return $WorkDir
}

function Update-Status {
    if (Test-DockerReady) {
        $lblDocker.Text = "Docker Desktop: running (ready)"
        $lblDocker.ForeColor = $C_OK
        $btnDocker.Text = "Check Docker"
    } elseif (Test-Path -LiteralPath $DockerDesktop) {
        $lblDocker.Text = "Docker Desktop: installed, not running"
        $lblDocker.ForeColor = $C_WARN
        $btnDocker.Text = "Start Docker"
    } else {
        $lblDocker.Text = "Docker Desktop: not installed (click Install Docker - nothing else needed)"
        $lblDocker.ForeColor = $C_WARN
        $btnDocker.Text = "Install Docker"
    }
    $sd = Get-SdDir
    $btnOpenOut.Enabled = (Test-Path -LiteralPath $sd)
    $btnCopySd.Enabled = ($null -eq $script:ActiveProc) -and (Test-Path -LiteralPath (Join-Path $sd "pes13-nx.nro")) -and ($cbDrive.Items.Count -gt 0)
}

function Set-Busy([bool]$busy) {
    $btnBuild.Enabled = -not $busy
    $btnClean.Enabled = -not $busy
    $btnDelCache.Enabled = -not $busy
    $btnDocker.Enabled = -not $busy
    $btnStop.Enabled = $busy
    if (-not $busy) { Update-Status } else { $btnCopySd.Enabled = $false }
}

function Ensure-Docker {
    if (Test-DockerReady) { return $true }
    if (Test-Path -LiteralPath $DockerDesktop) {
        $lblStep.Text = "Starting Docker Desktop..."
        Log-Line "Docker Desktop is not running: starting it..."
        Start-Process -FilePath $DockerDesktop
        for ($i = 0; $i -lt 60; $i++) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Seconds 2
            if (Test-DockerReady) { Update-Status; Log-Line "Docker Desktop is ready."; return $true }
        }
        Update-Status
        Show-Err "Docker Desktop took too long to start. Wait until it says 'Engine running', then click Build again."
        return $false
    }
    Show-Err "Docker Desktop is not installed. Click 'Install Docker' first."
    return $false
}

function Validate-Inputs {
    $game = $tbGame.Text.Trim()
    if (-not $game -or -not (Test-Path -LiteralPath $game)) {
        Show-Err "Choose your PES 2013 (Xbox 360 EU or USA) .iso file or extracted folder."
        return $false
    }
    if ((Test-Path -LiteralPath $game -PathType Container) -and -not (Test-Path -LiteralPath (Join-Path $game "default.xex") -PathType Leaf)) {
        Show-Err "default.xex was not found in that folder. Choose your extracted PES 2013 folder or .iso file."
        return $false
    }
    $icon = $tbIcon.Text.Trim()
    if ($icon -and -not (Test-Path -LiteralPath $icon -PathType Leaf)) { Show-Err "The icon file was not found."; return $false }
    return (Ensure-Docker)
}

function Process-Chunk([string]$chunk) {
    foreach ($ln in ($chunk -split "`r?`n")) {
        if (-not $ln) { continue }
        $tbLog.AppendText($ln + [Environment]::NewLine)
        if ($ln -match "^\[1/6\]") { $pb.Value = 3; $lblStep.Text = "1/6 Checking/extracting game files..." }
        elseif ($ln -match "^\[2/6\]") { $pb.Value = 8; $lblStep.Text = "2/6 Preparing icon..." }
        elseif ($ln -match "^\[3/6\]") { $pb.Value = 12; $lblStep.Text = "3/6 Building host tools, codegen and shaders..." }
        elseif ($ln -match "^\[4/6\]") { $pb.Value = 35; $lblStep.Text = "4/6 Compiling pes13-nx.nro (30-60 min the first time)..." }
        elseif ($ln -match "^\[5/6\]") { $pb.Value = 85; $lblStep.Text = "5/6 Compressing game data (lossless ZXC)..." }
        elseif ($ln -match "^\[6/6\]") { $pb.Value = 95; $lblStep.Text = "6/6 Putting the SD card folder together..." }
    }
}

function Poll-NinjaProgress {
    if ($pb.Value -lt 35 -or $pb.Value -ge 85) { return }
    $nl = Join-Path (Get-CacheDir) "build-nro.log"
    if (-not (Test-Path -LiteralPath $nl)) { return }
    try {
        $fs = [System.IO.File]::Open($nl, "Open", "Read", "ReadWrite")
        try {
            $len = $fs.Length
            $fs.Seek([math]::Max(0, $len - 4096), "Begin") | Out-Null
            $tail = (New-Object System.IO.StreamReader($fs)).ReadToEnd()
        } finally { $fs.Dispose() }
        $m = [regex]::Matches($tail, "\[(\d+)/(\d+)\]")
        if ($m.Count -gt 0) {
            $cur = [int]$m[$m.Count - 1].Groups[1].Value; $tot = [int]$m[$m.Count - 1].Groups[2].Value
            if ($tot -gt 0) {
                $pct = 35 + [int](($cur / $tot) * 50)
                if ($pct -gt $pb.Value -and $pct -lt 85) { $pb.Value = $pct }
                $lblStep.Text = "4/6 Compiling pes13-nx.nro ($cur/$tot)..."
            }
        }
    } catch {}
}

function Start-Task([string]$psCommand, [string]$what) {
    if ($script:ActiveProc) { return }
    Save-Settings
    $tbLog.Clear()
    $pb.Value = 1
    $lblStep.Text = "$what..."
    Remove-Item -LiteralPath $LogFile -Force -ErrorAction SilentlyContinue
    $script:LogPos = 0
    $runner = Join-Path $WorkDir "run_task.ps1"
    $body = "`$ErrorActionPreference = 'Continue'`r`nSet-Location -LiteralPath '$($RepoRoot.Replace("'", "''"))'`r`n$psCommand`r`nexit `$LASTEXITCODE`r`n"
    [IO.File]::WriteAllText($runner, $body, [System.Text.Encoding]::ASCII)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = "/c powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$runner`" > `"$LogFile`" 2>&1"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $script:ActiveProc = [System.Diagnostics.Process]::Start($psi)
    Set-Busy $true
    $timer.Start()
}

function Quote([string]$s) { return "'" + $s.Replace("'", "''") + "'" }

function Start-Build([bool]$clean) {
    if (-not (Validate-Inputs)) { return }
    $cmd = "& '.\builder\build.ps1' -GameSource $(Quote $tbGame.Text.Trim())"
    $extra = $tbExtra.Text.Trim()
    if ($extra) { $cmd += " -ExtraLangSource $(Quote $extra)" }
    $dlc = $tbDlc.Text.Trim()
    if ($dlc) { $cmd += " -DlcDir $(Quote $dlc)" }
    $icon = $tbIcon.Text.Trim()
    if ($icon) { $cmd += " -Icon $(Quote $icon)" }
    $out = $tbOut.Text.Trim()
    if ($out) { $cmd += " -OutDir $(Quote $out)" }
    $cmd += " -CompressData $($CompressModes[$cbCompress.SelectedIndex].Value) -GameCopy $($CopyModes[$cbCopy.SelectedIndex].Value)"
    if ($clean) { $cmd += " -Clean" }
    Start-Task $cmd "Starting the build"
}

# ---------------------------------------------------------------------------------------------------------------
# Form
# ---------------------------------------------------------------------------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = "pes13-nx Builder"
$form.Size = New-Object System.Drawing.Size(800, 820)
$form.MinimumSize = New-Object System.Drawing.Size(760, 760)
$form.StartPosition = "CenterScreen"
$form.BackColor = $C_BG
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9)

$pnlHdr = New-Object System.Windows.Forms.Panel
$pnlHdr.BackColor = $C_HDR
$pnlHdr.Location = New-Object System.Drawing.Point(0, 0)
$pnlHdr.Size = New-Object System.Drawing.Size(800, 56)
$pnlHdr.Anchor = "Top,Left,Right"
$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = "pes13-nx Builder"
$lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
$lblTitle.ForeColor = [System.Drawing.Color]::White
$lblTitle.Location = New-Object System.Drawing.Point(16, 6)
$lblTitle.Size = New-Object System.Drawing.Size(400, 26)
$pnlHdr.Controls.Add($lblTitle)
$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = "Builds your own Nintendo Switch package from your legal copy of PES 2013 (Xbox 360 EU or USA)."
$lblSub.ForeColor = [System.Drawing.Color]::FromArgb(208, 240, 220)
$lblSub.Location = New-Object System.Drawing.Point(17, 33)
$lblSub.Size = New-Object System.Drawing.Size(660, 18)
$pnlHdr.Controls.Add($lblSub)
$form.Controls.Add($pnlHdr)

# 1. Environment
$grpEnv = New-Group "1. Environment (Docker only - no devkitPro, Python, or Visual Studio needed)" 64 60
$lblDocker = New-Object System.Windows.Forms.Label
$lblDocker.Location = New-Object System.Drawing.Point(12, 24)
$lblDocker.Size = New-Object System.Drawing.Size(580, 22)
$grpEnv.Controls.Add($lblDocker)
$btnDocker = New-Btn "Check Docker" 616 18 128 28 $false
$btnDocker.Anchor = "Top,Right"
$grpEnv.Controls.Add($btnDocker)

# 2. Your game
$grpGame = New-Group "2. Your game (PES 2013 Xbox 360 EU or USA - only Base ROM is required)" 132 156
$r = Add-DualPathRow $grpGame 24 "Base ROM (.iso/dir):" "ISO..." "Folder..."
$tbGame = $r[0]; $btnGameIso = $r[1]; $btnGameDir = $r[2]
$r = Add-DualPathRow $grpGame 56 "Extra region (opt.):" "ISO..." "Folder..."
$tbExtra = $r[0]; $btnExtraIso = $r[1]; $btnExtraDir = $r[2]
$r = Add-PathRow $grpGame 88 "Data Packs 1-6 (opt.):" "Browse..."
$tbDlc = $r[0]; $btnDlc = $r[1]
$r = Add-PathRow $grpGame 120 "Icon (optional):" "Browse..."
$tbIcon = $r[0]; $btnIcon = $r[1]

# 3. Options
$grpOpt = New-Group "3. Options" 296 124
$cbCompress = Add-ComboRow $grpOpt 24 "Data compression:" $CompressModes
$cbCopy = Add-ComboRow $grpOpt 56 "Game files:" $CopyModes
$r = Add-PathRow $grpOpt 88 "Output folder:" "Browse..."
$tbOut = $r[0]; $btnOut = $r[1]

# 4. Build
$grpRun = New-Group "4. Build" 428 98
$btnBuild = New-Btn "Build" 12 24 150 34 $true
$grpRun.Controls.Add($btnBuild)
$btnClean = New-Btn "Clean build" 170 24 110 34 $false
$grpRun.Controls.Add($btnClean)
$btnStop = New-Btn "Stop" 288 24 70 34 $false
$grpRun.Controls.Add($btnStop)
$btnOpenOut = New-Btn "Open output folder" 366 24 140 34 $false
$grpRun.Controls.Add($btnOpenOut)
$btnDelCache = New-Btn "Delete cache..." 514 24 120 34 $false
$grpRun.Controls.Add($btnDelCache)
$cbDrive = New-Object System.Windows.Forms.ComboBox
$cbDrive.DropDownStyle = "DropDownList"
$cbDrive.Location = New-Object System.Drawing.Point(12, 66)
$cbDrive.Size = New-Object System.Drawing.Size(200, 24)
$grpRun.Controls.Add($cbDrive)
$btnDrives = New-Btn "Refresh" 218 64 70 27 $false
$grpRun.Controls.Add($btnDrives)
$btnCopySd = New-Btn "Copy to SD card" 296 64 140 27 $false
$grpRun.Controls.Add($btnCopySd)

$pb = New-Object System.Windows.Forms.ProgressBar
$pb.Location = New-Object System.Drawing.Point(14, 534)
$pb.Size = New-Object System.Drawing.Size(756, 16)
$pb.Anchor = "Top,Left,Right"
$form.Controls.Add($pb)
$lblStep = New-Object System.Windows.Forms.Label
$lblStep.Location = New-Object System.Drawing.Point(14, 554)
$lblStep.Size = New-Object System.Drawing.Size(756, 20)
$lblStep.Anchor = "Top,Left,Right"
$form.Controls.Add($lblStep)
$tbLog = New-Object System.Windows.Forms.TextBox
$tbLog.Multiline = $true
$tbLog.ScrollBars = "Vertical"
$tbLog.ReadOnly = $true
$tbLog.BackColor = $C_LOG_BG
$tbLog.ForeColor = $C_LOG_FG
$tbLog.Font = New-Object System.Drawing.Font("Consolas", 9)
$tbLog.Location = New-Object System.Drawing.Point(14, 578)
$tbLog.Size = New-Object System.Drawing.Size(756, 188)
$tbLog.Anchor = "Top,Bottom,Left,Right"
$form.Controls.Add($tbLog)

# ---------------------------------------------------------------------------------------------------------------
# Events
# ---------------------------------------------------------------------------------------------------------------
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 300
$timer.Add_Tick({
    if (Test-Path -LiteralPath $LogFile) {
        try {
            $fs = [System.IO.File]::Open($LogFile, "Open", "Read", "ReadWrite")
            try {
                if ($fs.Length -gt $script:LogPos) {
                    $fs.Seek($script:LogPos, "Begin") | Out-Null
                    $chunk = (New-Object System.IO.StreamReader($fs)).ReadToEnd()
                    $script:LogPos = $fs.Length
                    if ($chunk) { Process-Chunk $chunk }
                }
            } finally { $fs.Dispose() }
        } catch {}
    }
    Poll-NinjaProgress
    if ($script:ActiveProc -and $script:ActiveProc.HasExited) {
        $code = $script:ActiveProc.ExitCode
        $script:ActiveProc.Dispose()
        $script:ActiveProc = $null
        $timer.Stop()
        Set-Busy $false
        if ($code -eq 0) {
            $pb.Value = 100
            $lblStep.Text = "Done."
            Log-Line "[GUI] Finished."
            $doneMsg = if ($script:DoneMsg) { $script:DoneMsg } else { "Finished. The SD card folder is in:`r`n$(Get-SdDir)" }
            $script:DoneMsg = $null
            [System.Windows.Forms.MessageBox]::Show($doneMsg, "pes13-nx Builder", "OK", "Information") | Out-Null
        } else {
            $script:DoneMsg = $null
            $lblStep.Text = "Failed (exit code $code). See the log."
            Log-Line "[GUI] Failed with exit code $code. Full log: $LogFile"
            Show-Err "It failed (exit code $code). The log window says why; the full log is $LogFile"
        }
    }
})

$btnGameIso.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = "Xbox 360 ISO (*.iso)|*.iso|All files (*.*)|*.*"
    if ($d.ShowDialog() -eq "OK") { $tbGame.Text = $d.FileName; Save-Settings }
})
$btnGameDir.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = "Choose the extracted PES 2013 folder (with default.xex)"
    if ($tbGame.Text -and (Test-Path -LiteralPath $tbGame.Text -PathType Container)) { $d.SelectedPath = $tbGame.Text }
    if ($d.ShowDialog() -eq "OK") { $tbGame.Text = $d.SelectedPath; Save-Settings }
})
$btnExtraIso.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = "Xbox 360 ISO (*.iso)|*.iso|All files (*.*)|*.*"
    if ($d.ShowDialog() -eq "OK") {
        if ($tbExtra.Text.Trim()) { $tbExtra.Text = $tbExtra.Text.Trim() + ";" + $d.FileName } else { $tbExtra.Text = $d.FileName }
        Save-Settings
    }
})
$btnExtraDir.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = "Choose another region folder with dt00_*.img / dt05_*.img"
    if ($d.ShowDialog() -eq "OK") {
        if ($tbExtra.Text.Trim()) { $tbExtra.Text = $tbExtra.Text.Trim() + ";" + $d.SelectedPath } else { $tbExtra.Text = $d.SelectedPath }
        Save-Settings
    }
})
$btnDlc.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = "Choose folder with Data Packs 1-6 (STFS packages or .zip files)"
    if ($d.ShowDialog() -eq "OK") { $tbDlc.Text = $d.SelectedPath; Save-Settings }
})
$btnIcon.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = "Images (*.jpg;*.jpeg;*.png)|*.jpg;*.jpeg;*.png"
    if ($d.ShowDialog() -eq "OK") { $tbIcon.Text = $d.FileName; Save-Settings }
})
$btnOut.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = "Choose the output folder (the SD card folder goes in switch\pes13-nx inside it)"
    if ($d.ShowDialog() -eq "OK") { $tbOut.Text = $d.SelectedPath; Save-Settings; Update-Status }
})
$btnDrives.Add_Click({ Refresh-Drives; Update-Status })
$btnOpenOut.Add_Click({ $sd = Get-SdDir; if (Test-Path -LiteralPath $sd) { Start-Process explorer.exe "`"$sd`"" } })

$btnDocker.Add_Click({
    if (Test-DockerReady) { Update-Status; Log-Line "Docker Desktop is running."; return }
    if (Test-Path -LiteralPath $DockerDesktop) { [void](Ensure-Docker); return }
    $res = [System.Windows.Forms.MessageBox]::Show("Docker Desktop is not installed. Download and run the official installer now (~600 MB)? Restart Windows if it asks, then open this builder again.", "Install Docker Desktop", "YesNo", "Question")
    if ($res -ne "Yes") { return }
    $inst = Join-Path $WorkDir "DockerDesktopInstaller.exe"
    Log-Line "Downloading the Docker Desktop installer..."
    [System.Windows.Forms.Application]::DoEvents()
    try {
        $ProgressPreference = "SilentlyContinue"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri $DOCKER_URL -OutFile $inst
        Log-Line "Running the Docker Desktop installer..."
        Start-Process -FilePath $inst
    } catch { Show-Err "Download failed: $($_.Exception.Message)" }
})

$btnBuild.Add_Click({ Start-Build $false })
$btnClean.Add_Click({
    $res = [System.Windows.Forms.MessageBox]::Show("Wipe the build cache and build everything again (host tools, codegen, shaders and .nro)? It takes as long as the first build.", "Clean build", "YesNo", "Question")
    if ($res -eq "Yes") { Start-Build $true }
})
$btnDelCache.Add_Click({
    $cachePath = Get-CacheDir
    $msg = "Delete the build cache?`r`n`r`n$cachePath`r`n`r`n" +
        "This cannot be undone. The next build starts from scratch (host tools, codegen, shaders and .nro).`r`n`r`n" +
        "Not deleted: your game files, the output folder, the SD card, the Docker images and this window's settings."
    $res = [System.Windows.Forms.MessageBox]::Show($msg, "Delete the build cache", "YesNo", "Warning", "Button2")
    if ($res -ne "Yes") { return }
    $script:DoneMsg = "The build cache was deleted."
    Start-Task "& '.\builder\build.ps1' -DeleteCache -Yes -WorkDir $(Quote $cachePath)" "Deleting the build cache"
})
$btnStop.Add_Click({
    if (-not $script:ActiveProc) { return }
    $null = & "$env:SystemRoot\System32\taskkill.exe" /T /F /PID $script:ActiveProc.Id 2>$null
    Log-Line "[GUI] Stopped. (A Docker step may need a moment to end; the cache keeps what was done.)"
})
$btnCopySd.Add_Click({
    if (-not $cbDrive.SelectedItem) { return }
    $drv = $cbDrive.SelectedItem.ToString().Substring(0, 2)
    $src = Get-SdDir
    $dst = "$drv\switch\pes13-nx"
    $res = [System.Windows.Forms.MessageBox]::Show("Copy $src to $dst ? New and changed files are copied; your pes2013.toml on the card is kept.", "Copy to SD card", "YesNo", "Question")
    if ($res -ne "Yes") { return }
    $cmd = "Write-Host '[6/6] Copying to $dst ...'; robocopy $(Quote $src) $(Quote $dst) /E /XF pes2013.toml /NFL /NDL /NJH /NP; if (`$LASTEXITCODE -le 7) { Write-Host 'Copy complete.'; exit 0 } else { exit `$LASTEXITCODE }"
    Start-Task $cmd "Copying to the SD card"
})

$form.Add_FormClosing({
    if ($script:ActiveProc) {
        $res = [System.Windows.Forms.MessageBox]::Show("A build is running. Stop it and close?", "pes13-nx Builder", "YesNo", "Warning")
        if ($res -ne "Yes") { $_.Cancel = $true; return }
        $null = & "$env:SystemRoot\System32\taskkill.exe" /T /F /PID $script:ActiveProc.Id 2>$null
    }
    Save-Settings
})

# ---------------------------------------------------------------------------------------------------------------
$init = Load-Settings
$tbGame.Text = $init.game
$tbExtra.Text = $init.extra
$tbDlc.Text = $init.dlc
$tbIcon.Text = $init.icon
$tbOut.Text = $init.out
Select-Value $cbCompress $CompressModes $init.compress
Select-Value $cbCopy $CopyModes $init.copy
$btnStop.Enabled = $false
Refresh-Drives
Update-Status
Log-Line "Ready. Choose your PES 2013 (Xbox 360 EU or USA) .iso or extracted folder and click Build."
Log-Line "The first build takes about 45-90 min (compiling inside Docker); later builds reuse the cache."
[void]$form.ShowDialog()
