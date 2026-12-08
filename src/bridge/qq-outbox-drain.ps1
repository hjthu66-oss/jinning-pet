# 外发补发：把 pet-qq-bridge 彻底发失败的消息，等 NapCat 恢复后补发出去。
# 由计划任务 DSH_Pet_QqOutbox 每 2 分钟跑一次；没有队列就直接退出。
$ErrorActionPreference = 'Stop'
$cfgP = 'D:\dsh-pet-tools\qq-config.json'
$obP = 'D:\dsh-pet-tools\state\qq-outbox.jsonl'
$logP = 'D:\dsh-pet-tools\qq-outbox.log'

function Log([string]$m) {
  $line = (Get-Date).ToString('MM-dd HH:mm:ss') + ' ' + $m
  Add-Content -Path $logP -Value $line -Encoding UTF8
}

if (-not (Test-Path $obP)) { exit 0 }
try { $cfg = Get-Content $cfgP -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Log '配置读不到'; exit 1 }
$token = [string]$cfg.token
$port = [int]$cfg.port
$host_ = [string]$cfg.host
$base = 'http://' + $host_ + ':' + $port

function Api([string]$ep, $payload) {
  try {
    $json = $payload | ConvertTo-Json -Compress -Depth 5
    $r = Invoke-RestMethod -Uri ($base + '/' + $ep) -Method Post -TimeoutSec 12 `
      -Headers @{ Authorization = 'Bearer ' + $token } -ContentType 'application/json; charset=utf-8' `
      -Body ([System.Text.Encoding]::UTF8.GetBytes($json))
    return $r
  } catch {
    return $null
  }
}

$alive = Api 'get_login_info' @{}
if (-not $alive -or -not $alive.data.user_id) { exit 0 }   # NapCat 还没恢复，下次再说

$lines = @(Get-Content $obP -Encoding UTF8 | Where-Object { $_.Trim() })
if ($lines.Count -eq 0) { exit 0 }

$keep = @()
$sent = 0
foreach ($ln in $lines) {
  try { $o = $ln | ConvertFrom-Json } catch { continue }
  $msg = [string]$o.msg
  if (-not $msg) { continue }
  if ([int]$o.isGroup -eq 1) {
    $r = Api 'send_group_msg' @{ group_id = [long]$o.target; message = $msg }
  } else {
    $r = Api 'send_private_msg' @{ user_id = [long]$o.target; message = $msg }
  }
  if ($r -and $r.retcode -eq 0) {
    $sent++
    Log ('补发成功 -> ' + $o.target + '：' + $msg.Substring(0, [Math]::Min(30, $msg.Length)))
    Start-Sleep -Milliseconds 700
  } else {
    $keep += $ln
  }
}
if ($keep.Count -gt 0) {
  [System.IO.File]::WriteAllLines($obP, $keep, (New-Object System.Text.UTF8Encoding($false)))
} else {
  Remove-Item $obP -Force -ErrorAction SilentlyContinue
}
if ($sent -gt 0) { Log ("本次补发 $sent 条，剩余 " + $keep.Count) }
