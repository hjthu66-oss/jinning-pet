param([switch]$Quiet)

# pet-qq-guard.ps1 -- keep the QQ bridge from wedging.
#
# The bridge has died silently before (process alive, listener not serving), so
# this pings it every few minutes and restarts the whole chain if it is deaf.
$ErrorActionPreference = 'Stop'

$toolDir = $PSScriptRoot
$bridge  = Join-Path $toolDir 'pet-qq-bridge.ps1'
$napDir  = Join-Path $toolDir 'napcat-full'
$cfgPath = Join-Path $napDir ('napcat\config\onebot11_' + $uin + '.json')
$logP    = Join-Path $toolDir 'qq-guard.log'
# 12-09 00:30 安全整改：外部仓库不再带真实 token，改为从 qq-config.json 读，读不到就用环境变量
$token   = if ($env:NAPCAT_TOKEN) { $env:NAPCAT_TOKEN } else {
  try { ((Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json).token) } catch { '' }
}
$uin     = if ($env:NAPCAT_UIN) { $env:NAPCAT_UIN } else {
  try { ((Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json).uin) } catch { '' }
}

function Say([string]$m) {
  $line = '[{0}] {1}' -f (Get-Date -Format 'MM-dd HH:mm'), $m
  Add-Content -Path $logP -Value $line -Encoding UTF8
  if (-not $Quiet) { Write-Host $line }
}

# 桥接脚本里写死的端口
$src = [System.IO.File]::ReadAllText($bridge, [System.Text.Encoding]::UTF8)
$m = [regex]::Match($src, '\$port\s*=\s*(\d+)')
if (-not $m.Success) { Say '读不到桥接端口'; exit 1 }
$port = $m.Groups[1].Value

# 1) 桥接还活着吗
$alive = $false
try {
  $body = [System.Text.Encoding]::UTF8.GetBytes('{"post_type":"meta_event","meta_event_type":"heartbeat"}')
  $wc = New-Object System.Net.WebClient
  $wc.Proxy = $null
  $wc.Headers.Add('Content-Type', 'application/json')
  $wc.UploadData(("http://127.0.0.1:$port/"), 'POST', $body) | Out-Null
  $alive = $true
} catch { $alive = $false }

if ($alive) { if (-not $Quiet) { Say ("桥接正常 (:" + $port + ")") }; exit 0 }

Say ("桥接 $port 没应答，开始重启")

# 2) 换一个新端口，避免和挂着的老进程冲突
$newPort = 3200 + (Get-Random -Minimum 0 -Maximum 700)
$src = [regex]::Replace($src, '\$port\s*=\s*\d+', ('$port = ' + $newPort))
[System.IO.File]::WriteAllText($bridge, $src, (New-Object System.Text.UTF8Encoding($true)))

try {
  $o = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $o.network.httpClients[0].url = "http://127.0.0.1:$newPort/"
  $o | ConvertTo-Json -Depth 10 | Set-Content $cfgPath -Encoding UTF8
} catch { Say ('改 NapCat 配置失败: ' + $_.Exception.Message) }

# 3) 清掉挂死的桥接进程（只杀本脚本相关的 powershell）
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
  $_.CommandLine -match 'pet-qq-bridge' -and $_.ProcessId -gt 4
} | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } catch { } }

Start-Sleep -Seconds 2
Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$bridge) -WindowStyle Hidden
Start-Sleep -Seconds 5
Say ("桥接已在新端口 $newPort 重启")

# 4) 绝不自动重启 NapCat：重启会让小号掉登录，得重新扫码。
#    只检查并记录，掉线了就写日志等人处理。
try {
  $r = Invoke-RestMethod 'http://127.0.0.1:3000/get_login_info' -Headers @{ Authorization = "Bearer $token" } -TimeoutSec 8
  Say ('NapCat 在线: ' + $r.data.nickname)
} catch {
  Say 'NapCat 掉线了（需要重新扫码），我没有重启它'
}
