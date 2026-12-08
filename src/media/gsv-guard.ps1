# gsv-guard.ps1 —— 语音服务（GPT-SoVITS api_v2.py）巡检
# 2026-11-26：它的私有提交会一路涨（今天涨到 8.0GB，把 Windows 提交内存吃干，
#             连带 MC 服务端起不来）。规则：
#   1) 端口 9880 不通 + 没有进程 → 拉起（30 分钟内只试一次，避免 CUDA OOM 时反复刷）
#   2) 进程在，但（已跑 ≥12 小时 且 私有内存 ≥4GB）→ 判为泄漏，重启
#   3) 一切正常 → 只写一行状态（不刷屏）
# 用法：powershell -File gsv-guard.ps1            （跑一次）
#       powershell -File gsv-guard.ps1 -Loop      （常驻，每 15 分钟一次）
param([switch]$Loop, [int]$MaxAgeHours = 12, [int]$MaxPrivMB = 4096, [int]$RetryGapMin = 30)
$ErrorActionPreference = 'Continue'
$root = 'D:\dsh-pet-tools'
$port = 9880
$logP = Join-Path $root 'gsv-guard.log'
$stateP = Join-Path $root 'state\gsv-guard.json'
$onScript = Join-Path $root 'say-gsv-on.ps1'

function Log([string]$m) {
  $line = ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m)
  try { Add-Content -LiteralPath $logP -Value $line -Encoding UTF8 } catch { }
}
function Port-Alive {
  try {
    $c = New-Object System.Net.Sockets.TcpClient
    $iar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
    $ok = $iar.AsyncWaitHandle.WaitOne(1500, $false)
    $up = ($ok -and $c.Connected)
    $c.Close()
    return $up
  } catch { return $false }
}
function Gsv-Proc {
  Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like '*api_v2.py*' }
}
function Load-State {
  if (Test-Path $stateP) {
    try { return (Get-Content -LiteralPath $stateP -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { }
  }
  return [pscustomobject]@{ lastAttempt = '' }
}
function Save-State($s) {
  try {
    New-Item -ItemType Directory -Force -Path (Split-Path $stateP) | Out-Null
    ([pscustomobject]@{ lastAttempt = [string]$s.lastAttempt }) | ConvertTo-Json -Compress |
      Set-Content -LiteralPath $stateP -Encoding UTF8
  } catch { }
}
function Start-Gsv {
  Log '拉起语音服务（say-gsv-on.ps1）'
  try {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $onScript) -WindowStyle Hidden
  } catch { Log ('拉起失败: ' + $_.Exception.Message) }
}

function One-Round {
  $st = Load-State
  $p = Gsv-Proc
  $up = Port-Alive
  if (-not $p -and -not $up) {
    $last = [string]$st.lastAttempt
    $canTry = $true
    if ($last) {
      try { if (((Get-Date) - [datetime]::Parse($last)).TotalMinutes -lt $RetryGapMin) { $canTry = $false } } catch { }
    }
    if ($canTry) {
      Save-State ([pscustomobject]@{ lastAttempt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') })
      Start-Gsv
      Log ('已尝试拉起（{0} 分钟内不再重复试）' -f $RetryGapMin)
    } else {
      Log ('语音没在跑，但 {0} 分钟内刚试过，这轮跳过' -f $RetryGapMin)
    }
    return
  }
  if ($p) {
    $ageH = 0.0; $privMB = 0
    try { $ageH = ((Get-Date) - $p.CreationDate).TotalHours } catch { }
    try { $privMB = [int]((Get-Process -Id $p.ProcessId -ErrorAction Stop).PrivateMemorySize64 / 1MB) } catch { }
    if ($ageH -ge $MaxAgeHours -and $privMB -ge $MaxPrivMB) {
      Log ('语音服务疑似泄漏：已跑 {0:N1} 小时、私有 {1} MB ≥ {2} MB → 重启' -f $ageH, $privMB, $MaxPrivMB)
      try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { Log ('杀进程失败: ' + $_.Exception.Message) }
      Start-Sleep -Seconds 4
      Save-State ([pscustomobject]@{ lastAttempt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') })
      Start-Gsv
      return
    }
    Log ('正常：跑 {0:N1} 小时、私有 {1} MB、端口 {2}' -f $ageH, $privMB, $(if ($up) { '通' } else { '不通' }))
    return
  }
  Log ('有进程但端口不通（可能正在加载模型）：端口 {0}' -f $(if ($up) { '通' } else { '不通' }))
}

if ($Loop) {
  Log ('巡检常驻启动：每 15 分钟一次（阈值 {0}h / {1}MB）' -f $MaxAgeHours, $MaxPrivMB)
  while ($true) {
    One-Round
    Start-Sleep -Seconds 900
  }
} else {
  One-Round
}
