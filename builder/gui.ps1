<#
.SYNOPSIS
    pes13-nx Local Builder GUI (Windows) by Erikssen04.
.DESCRIPTION
    Simple WinForms launcher around builder\build.ps1. Pure ASCII for PowerShell 5.1.
    Only the base PES 2013 Xbox 360 EU or USA ROM (.iso or extracted folder) is required.
#>
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$BuildScript = Join-Path $PSScriptRoot "build.ps1"

$form = New-Object System.Windows.Forms.Form
$form.Text = "pes13-nx Local Builder - Erikssen04"
$form.Size = New-Object System.Drawing.Size(680, 445)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedDialog"
$form.MaximizeBox = $false

$y = 16
function Add-IsoOrFolderRow([string]$label, [bool]$allowMulti = $false) {
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $label
    $lbl.Location = New-Object System.Drawing.Point(16, $script:y)
    $lbl.Size = New-Object System.Drawing.Size(635, 18)
    $form.Controls.Add($lbl)
    $script:y += 20

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(16, $script:y)
    $tb.Size = New-Object System.Drawing.Size(470, 22)
    $form.Controls.Add($tb)

    $btnIso = New-Object System.Windows.Forms.Button
    $btnIso.Text = "ISO..."
    $btnIso.Location = New-Object System.Drawing.Point(494, ($script:y - 1))
    $btnIso.Size = New-Object System.Drawing.Size(70, 24)
    $btnIso.Add_Click({
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Filter = "Xbox 360 ISO|*.iso|All files|*.*"
        $dlg.Multiselect = $allowMulti
        if ($dlg.ShowDialog() -eq "OK") {
            if ($allowMulti -and $tb.Text.Trim()) {
                $tb.Text = $tb.Text.Trim() + ";" + ($dlg.FileNames -join ";")
            } else {
                $tb.Text = ($dlg.FileNames -join ";")
            }
        }
    }.GetNewClosure())
    $form.Controls.Add($btnIso)

    $btnDir = New-Object System.Windows.Forms.Button
    $btnDir.Text = "Folder..."
    $btnDir.Location = New-Object System.Drawing.Point(570, ($script:y - 1))
    $btnDir.Size = New-Object System.Drawing.Size(78, 24)
    $btnDir.Add_Click({
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        if ($dlg.ShowDialog() -eq "OK") {
            if ($allowMulti -and $tb.Text.Trim()) {
                $tb.Text = $tb.Text.Trim() + ";" + $dlg.SelectedPath
            } else {
                $tb.Text = $dlg.SelectedPath
            }
        }
    }.GetNewClosure())
    $form.Controls.Add($btnDir)

    $script:y += 34
    return $tb
}

function Add-PathRow([string]$label, [bool]$isFile, [string]$filter = "All files|*.*") {
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $label
    $lbl.Location = New-Object System.Drawing.Point(16, $script:y)
    $lbl.Size = New-Object System.Drawing.Size(635, 18)
    $form.Controls.Add($lbl)
    $script:y += 20

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(16, $script:y)
    $tb.Size = New-Object System.Drawing.Size(546, 22)
    $form.Controls.Add($tb)

    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = "Browse..."
    $btn.Location = New-Object System.Drawing.Point(570, ($script:y - 1))
    $btn.Size = New-Object System.Drawing.Size(78, 24)
    $btn.Add_Click({
        if ($isFile) {
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Filter = $filter
            if ($dlg.ShowDialog() -eq "OK") { $tb.Text = $dlg.FileName }
        } else {
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            if ($dlg.ShowDialog() -eq "OK") { $tb.Text = $dlg.SelectedPath }
        }
    }.GetNewClosure())
    $form.Controls.Add($btn)
    $script:y += 34
    return $tb
}

$tbGame = Add-IsoOrFolderRow "Base ROM - PES 2013 Xbox 360 EU or USA (.iso or extracted folder) [REQUIRED]:" $false
$tbLang = Add-IsoOrFolderRow "Other region ROM(s) for extra commentary/text (.iso or folder, ';' for multiple) [optional]:" $true
$tbDlc  = Add-PathRow "Data Packs 1-6 folder (STFS packages or .zip archives) [optional]:" $false
$tbIcon = Add-PathRow "Custom icon (.jpg / .png, converted locally to 256x256) [optional]:" $true "Images|*.jpg;*.jpeg;*.png|All|*.*"
$tbOut  = Add-PathRow "Output folder (SD card staging, default build\sd):" $false
$tbOut.Text = Join-Path $RepoRoot "build\sd"

$chkCompress = New-Object System.Windows.Forms.CheckBox
$chkCompress.Text = "Lossless ZXC (.lz4b) compression for compressible dt*.img (~400-600 MB saved)"
$chkCompress.Checked = $true
$chkCompress.Location = New-Object System.Drawing.Point(16, $y)
$chkCompress.Size = New-Object System.Drawing.Size(635, 22)
$form.Controls.Add($chkCompress)
$y += 28

$chkSkipGen = New-Object System.Windows.Forms.CheckBox
$chkSkipGen.Text = "Skip codegen if app\generated already exists (faster rebuild)"
$chkSkipGen.Checked = $false
$chkSkipGen.Location = New-Object System.Drawing.Point(16, $y)
$chkSkipGen.Size = New-Object System.Drawing.Size(635, 22)
$form.Controls.Add($chkSkipGen)
$y += 36

$btnBuild = New-Object System.Windows.Forms.Button
$btnBuild.Text = "Build pes13-nx"
$btnBuild.Location = New-Object System.Drawing.Point(16, $y)
$btnBuild.Size = New-Object System.Drawing.Size(180, 32)
$btnBuild.Add_Click({
    if (-not $tbGame.Text.Trim()) {
        [System.Windows.Forms.MessageBox]::Show("Select your base PES 2013 EU or USA .iso or extracted folder first.", "pes13-nx Builder")
        return
    }
    $argsList = @("-NoExit", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$BuildScript`"", "-GameSource", "`"$($tbGame.Text.Trim())`"")
    if ($tbOut.Text.Trim())  { $argsList += @("-OutDir", "`"$($tbOut.Text.Trim())`"") }
    if ($tbIcon.Text.Trim()) { $argsList += @("-Icon", "`"$($tbIcon.Text.Trim())`"") }
    if ($tbDlc.Text.Trim())  { $argsList += @("-DlcDir", "`"$($tbDlc.Text.Trim())`"") }
    if ($tbLang.Text.Trim()) { $argsList += @("-ExtraLangSource", "`"$($tbLang.Text.Trim())`"") }
    $argsList += @("-CompressData", $(if ($chkCompress.Checked) { "auto" } else { "skip" }))
    if ($chkSkipGen.Checked) { $argsList += "-SkipCodegen" }
    Start-Process -FilePath "powershell.exe" -ArgumentList $argsList
})
$form.Controls.Add($btnBuild)

$btnClean = New-Object System.Windows.Forms.Button
$btnClean.Text = "Delete cache..."
$btnClean.Location = New-Object System.Drawing.Point(528, $y)
$btnClean.Size = New-Object System.Drawing.Size(120, 32)
$btnClean.Add_Click({
    Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoExit", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$BuildScript`"", "-DeleteCache")
})
$form.Controls.Add($btnClean)

[void]$form.ShowDialog()
