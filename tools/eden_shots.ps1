# pes13-nx (2026-12-10): Eden (local\eden) launched visible and its window captured at the given seconds (correctness
# only). The NRO and deko3d_glsl.bin must already be on its SD (tools/run_eden.ps1 copies the NRO; the package by hand).
#   powershell -ExecutionPolicy Bypass -File tools/eden_shots.ps1 -Root <repo> -OutDir out/emu_runs/edenN [-At 40,70,100]
param([string]$Root, [string]$OutDir, [int[]]$At = @(40, 70, 100))
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public class U2 {
  [StructLayout(LayoutKind.Sequential)] public struct R { public int L, T, Rt, B; }
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out R r);
}
"@
New-Item -ItemType Directory -Force $OutDir | Out-Null
if (Get-Process -Name eden -ErrorAction SilentlyContinue) { "eden already running"; exit 2 }
$nro = Join-Path $Root "local\eden\user\sdmc\switch\katamari-nx\katamari-nx.nro"
$p = Start-Process -FilePath (Join-Path $Root "local\eden\eden.exe") -ArgumentList @("-g", "`"$nro`"") -WorkingDirectory (Join-Path $Root "local\eden") -PassThru
$t0 = Get-Date
foreach ($s in $At) {
  while (((Get-Date) - $t0).TotalSeconds -lt $s) { Start-Sleep -Milliseconds 500 }
  $p.Refresh()
  $h = $p.MainWindowHandle
  [void][U2]::ShowWindow($h, 9); [void][U2]::SetForegroundWindow($h); Start-Sleep -Milliseconds 700
  $r = New-Object U2+R; [void][U2]::GetWindowRect($h, [ref]$r)
  $w = $r.Rt - $r.L; $hh = $r.B - $r.T
  $bmp = New-Object Drawing.Bitmap $w, $hh; $g = [Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
  $f = Join-Path $OutDir ("eden_{0:D3}s.png" -f $s); $bmp.Save($f); "shot $f ($w x $hh)"
}
Stop-Process -Id $p.Id -Force
"done"
