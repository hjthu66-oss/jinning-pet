param([switch]$Quiet)

# 清理残留的自动化浏览器（每个 Edge 实例会带一堆渲染进程，长期不关能吃掉几个 G）
# 只清明确的自动化 profile，不碰图图自己开的 Edge：
#   - D:\dsh-pet-tools\qzone-profile      （QQ 空间自动发说说用，用完该关）
#   - C:\Users\<用户>\AppData\Local\dsh-pet-qr （NapCat 扫码登录用）
# 抖音宿浏览器（~/.dsh/douyin-duty/chrome-profile）由守护进程自己管理，这里不动。

$ErrorActionPreference = 'SilentlyContinue'
$killed = 0
$procs = Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" | Where-Object {
    $_.CommandLine -match 'qzone-profile|dsh-pet-qr'
}
foreach ($p in $procs) {
    try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; $killed++ } catch { }
}

$os = Get-CimInstance Win32_OperatingSystem
$freeGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
$totalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
$line = ('[{0}] 清理残留自动化浏览器 {1} 个；内存可用 {2}G / {3}G' -f (Get-Date -Format 'MM-dd HH:mm'), $killed, $freeGB, $totalGB)
if (-not $Quiet) { Write-Output $line }
try {
    [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot 'memory-clean.log'), ($line + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
} catch { }
