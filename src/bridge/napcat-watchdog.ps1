param(
  [switch]$DryRun,
  [switch]$Quiet
)

# napcat-watchdog.ps1 -- 她的 QQ 掉线后自动救：先尝试重连，救不回来才叫你扫码
#
# 今天它掉了三次（有一次登录态没保住、要扫码）。这个脚本：
#   1. 探 3000 端口 + get_status
#   2. 进程没了 → 拉起来，等 25 秒再看
#   3. 起来了但没登录（要扫码）→ 把二维码存到固定位置 + 手机推送提醒，30 分钟内不重复提醒
#   4. 进程在但端口不通 → 杀掉重启一次
#
# 由 pet-remind.ps1 每 5 分钟调一次；也可手动：powershell -File napcat-watchdog.ps1 [-DryRun]
$ErrorActionPreference = 'Continue'
$d = $PSScriptRoot
$logP = Join-Path $d 'napcat-watchdog.log'
$stateP = Join-Path $d 'napcat-watchdog-state.json'
$npDir = Join-Path $d 'napcat-full'
$qrSrc = Join-Path $npDir 'napcat\cache\qrcode.png'
$qrDst = Join-Path $d 'napcat-qr.png'

# 2026-12-08 00:15 图图选 A：二维码要真·实时 → 拉起 napcat-qr-live.ps1（单实例由它的互斥量保证）
$qrLiveP = Join-Path $d 'napcat-qr-live.ps1'
try {
  if ((Test-Path $qrLiveP) -and -not (@(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -and $_.CommandLine.Contains('napcat-qr-' + 'live.ps1') }).Count)) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$qrLiveP -WindowStyle Hidden
  }
} catch { }

function Log([string]$m) {
  try { [System.IO.File]::AppendAllText($logP, ((Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
  if (-not $Quiet) { Write-Host $m }
}

$state = @{ lastRestart = ''; lastQrNotice = '' }
if (Test-Path $stateP) {
  try {
    $o = [System.IO.File]::ReadAllText($stateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($k in @('lastRestart', 'lastQrNotice')) { if ($o.$k) { $state[$k] = [string]$o.$k } }
  } catch { }
}
function Save-State {
  try { [System.IO.File]::WriteAllText($stateP, (ConvertTo-Json -Compress -InputObject $state), (New-Object System.Text.UTF8Encoding($false))) } catch { }
}

function Get-NcStatus {
  $cfg = $null
  try { $cfg = [System.IO.File]::ReadAllText((Join-Path $d 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $null }
  try {
    $st = Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/get_status') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json' -Body '{}' -TimeoutSec 8
    return [pscustomobject]@{ port = @(Get-NetTCPConnection -LocalPort ([int]$cfg.port) -State Listen -ErrorAction SilentlyContinue).Count; online = [bool]$st.data.online; good = [bool]$st.data.good }
  } catch {
    return [pscustomobject]@{ port = @(Get-NetTCPConnection -LocalPort ([int]$cfg.port) -State Listen -ErrorAction SilentlyContinue).Count; online = $false; good = $false }
  }
}

function Get-NcFriends {
  # 假在线（1006514）时 get_status 仍报 online/good，但好友数会变成 0 —— 这是实测最可靠的判断
  try {
    $cfg = [System.IO.File]::ReadAllText((Join-Path $d 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $r = Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/get_friend_list') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json' -Body '{}' -TimeoutSec 10
    return @($r.data).Count
  } catch { return -1 }
}
function Get-NcProcs {
  return @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'napcat' })
}

# ---- 1. 健康？----
$st = Get-NcStatus
$friends = -1
if ($st -and $st.port -gt 0 -and $st.online) { $friends = Get-NcFriends }
if ($st -and $st.port -gt 0 -and $st.online -and $friends -gt 0) {
  Log ('健康：在线，好友 ' + $friends + ' 个')
  $state.lastQrNotice = ''
  Save-State
  exit 0
}

$procs = Get-NcProcs
Log ('异常：端口=' + $(if ($st) { $st.port } else { '?' }) + ' 在线=' + $(if ($st) { $st.online } else { '?' }) + ' 进程数=' + $procs.Count)

if ($DryRun) {
  Log '预演模式，不做任何操作'
  exit 0
}

# ---- 2. 节流：10 分钟内最多重启一次（完全没进程时不限，避免干等）----
$restartOk = $true
if ($state.lastRestart -and $procs.Count -gt 0) {
  try {
    $last = [datetime]::Parse($state.lastRestart)
    if (((Get-Date) - $last).TotalMinutes -lt 10) { $restartOk = $false; Log '10 分钟内刚重启过，这次不重启（避免反复杀）' }
  } catch { }
}

# ---- 3. 进程没了 / 端口不通 → 重启 ----
if ($restartOk) {
  if ($procs.Count -gt 0) {
    Log '进程在但没连上，先杀掉'
    foreach ($p in $procs) { try { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue } catch { } }
    Start-Sleep -Seconds 3
  }
  try {
    # 2026-11-18 修弹窗：原 Win32_Process.Create 会弹出可见黑窗口刷日志（挡游戏画面）。
    # 改成隐藏窗口 + 输出重定向到 napcat-run.log（与 pet-napcat.ps1 同款姿势）。
    Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', ('cd /d "' + $npDir + '" && napcat.bat -q ' + $uin + ' > napcat-run.log 2>&1') -WindowStyle Hidden
    $state.lastRestart = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    Save-State
    Log '已重新拉起 NapCat（隐藏窗口），等 25 秒'
  } catch { Log ('拉起失败: ' + $_.Exception.Message) }
  Start-Sleep -Seconds 25
}

# ---- 4. 再看一次 ----
$st2 = Get-NcStatus
$friends2 = -1
if ($st2 -and $st2.port -gt 0 -and $st2.online) { $friends2 = Get-NcFriends }
if ($st2 -and $st2.port -gt 0 -and $st2.online -and $friends2 -gt 0) {
  Log ('救回来了：在线，好友 ' + $friends2 + ' 个')
  try {
    $cfg2 = [System.IO.File]::ReadAllText((Join-Path $d 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $body = @{ user_id = $cfg2.targets[0]; message = '刚才我掉线了，现在自己连回来了' } | ConvertTo-Json -Compress
    $null = Invoke-RestMethod ('http://' + $cfg2.host + ':' + $cfg2.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg2.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 20
  } catch { }
  # 2026-11-07：NapCat 掉线又自己回来时，掉线期间的私信事件收不到 → 补收一次
  try {
    $cu = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File D:\dsh-pet-tools\pet-catchup.ps1 -Hours 3'
    ([wmiclass]'Win32_Process').Create($cu) | Out-Null
    Log 'NapCat 回来了 -> 已派补收（掉线期间的私信）'
  } catch { }
  exit 0
}

# ---- 5. 救不回来：需要扫码。把二维码放好 + 手机提醒（30 分钟一次）----
Log '自动救不回来，需要扫码'
$qrReady = $false
try {
  if (Test-Path $qrSrc) {
    $ageSec = ((Get-Date) - (Get-Item $qrSrc).LastWriteTime).TotalSeconds
    Copy-Item $qrSrc $qrDst -Force
    $qrReady = $true
    Log ('二维码已更新（' + [math]::Round($ageSec) + ' 秒前生成）→ ' + $qrDst)
  }
} catch { }

$noticeOk = $true
if ($state.lastQrNotice) {
  try {
    $lastN = [datetime]::Parse($state.lastQrNotice)
    if (((Get-Date) - $lastN).TotalMinutes -lt 30) { $noticeOk = $false }
  } catch { }
}
if ($noticeOk) {
  try {
    $pushP = Join-Path $d 'push.ps1'
    if (Test-Path $pushP) {
      $txt = if ($qrReady) { '她的 QQ 掉线了，自动重连没成功，需要你扫一次码。二维码在 D:\dsh-pet-tools\napcat-qr.png' } else { '她的 QQ 掉线了，自动重连没成功，而且二维码还没生成出来。' }
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $pushP -Title '鱼图需要扫码登录' -Text $txt 2>&1 | Out-Null
      $state.lastQrNotice = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
      Save-State
      Log '已推送扫码提醒'
    }
  } catch { Log ('推送失败: ' + $_.Exception.Message) }
}
