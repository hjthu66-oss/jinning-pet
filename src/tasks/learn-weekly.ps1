# learn-weekly.ps1 -- 每周学习小报（2026-11-17 21:10 WB，图图拍板 C 方案）
# 聚合 state\lessons.jsonl + state\lesson-hit-log.jsonl（近 7 天）：
#   新增几条、各条注入(hits)/疑似用上(applied)几次、从没被注入的老条目=该清候选。
# 结果写 state\learn-weekly-<date>.txt 并私聊发给图图（发失败只留文件）。
param(
  [string]$ToolDir = 'D:\dsh-pet-tools',
  [switch]$DryRun
)
$ErrorActionPreference = 'Continue'
function LW([string]$m) { try { [System.IO.File]::AppendAllText((Join-Path $ToolDir 'proactive-log.txt'), ((Get-Date).ToString('MM-dd HH:mm') + ' [学习小报] ' + $m + "`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { } }

$lesP = Join-Path $ToolDir 'state\lessons.jsonl'
$hitP = Join-Path $ToolDir 'state\lesson-hit-log.jsonl'
if (-not (Test-Path $lesP)) { LW 'lessons.jsonl 不存在，跳过'; return }

$lessons = @()
foreach ($ln in [System.IO.File]::ReadAllLines($lesP, [System.Text.Encoding]::UTF8)) {
  if (-not $ln.Trim()) { continue }
  try { $o = $ln | ConvertFrom-Json } catch { continue }
  $lessons += $o
}

$events = @()
if (Test-Path $hitP) {
  foreach ($ln in [System.IO.File]::ReadAllLines($hitP, [System.Text.Encoding]::UTF8)) {
    if (-not $ln.Trim()) { continue }
    try { $e = $ln | ConvertFrom-Json } catch { continue }
    $events += $e
  }
}
$weekAgo = (Get-Date).AddDays(-7)
$events7 = @($events | Where-Object { try { [datetime]::Parse([string]$_.ts) -ge $weekAgo } catch { $false } })

function Get-IdOf($les) {
  $raw = [string]$les.lesson
  $id = ''
  foreach ($ch in (($raw -replace '[^\u4e00-\u9fa5a-zA-Z0-9]','').ToCharArray())) { $id += $ch; if ($id.Length -ge 16) { break } }
  return $id
}

$new7 = @($lessons | Where-Object { try { [datetime]::Parse([string]$_.ts) -ge $weekAgo } catch { $false } })

$lines = @()
$lines += ('学习小报（' + (Get-Date -Format 'MM-dd') + ' 往前 7 天）')
$lines += ('新增 ' + $new7.Count + ' 条（现共 ' + $lessons.Count + ' 条）')
if ($new7.Count -gt 0) {
  foreach ($l in $new7) { $lines += ('  +' + ([datetime]::Parse([string]$l.ts)).ToString('MM-dd') + ' [' + [string]$l.source + '/' + [string]$l.kind + '] ' + ([string]$l.lesson)) }
}
$lines += ''
$lines += '各条近 7 天表现（注入=带进提示词，疑似用上=回话里出现这条的连续 5 个字，保守估计）：'
$neverUsed = @()
foreach ($l in $lessons) {
  $id = Get-IdOf $l
  $h = @($events7 | Where-Object { ([string]$_.id) -eq $id -and ([string]$_.ev) -eq 'hit' }).Count
  $a = @($events7 | Where-Object { ([string]$_.id) -eq $id -and ([string]$_.ev) -eq 'applied' }).Count
  if ($h -eq 0 -and $a -eq 0) { $neverUsed += $l; continue }
  $lines += ('  [' + [string]$l.source + '/' + [string]$l.kind + '] ' + (([string]$l.lesson).Substring(0, [Math]::Min(24, ([string]$l.lesson).Length))) + ' — 注入 ' + $h + ' 次，疑似用上 ' + $a + ' 次')
}
if ($neverUsed.Count -gt 0) {
  $lines += ''
  $lines += ('一周没被带进任何对话的 ' + $neverUsed.Count + ' 条（该清/该换触发场景的候选，你拍板）：')
  foreach ($l in $neverUsed) { $lines += ('  - [' + [string]$l.source + '/' + [string]$l.kind + '] ' + ([string]$l.lesson)) }
}
$lines += ''
$lines += '（注入数是准的；「疑似用上」她换个说法就不算，只当参考。）'
$report = ($lines -join "`n")

$repP = Join-Path $ToolDir ('state\learn-weekly-' + (Get-Date -Format 'yyyy-MM-dd') + '.txt')
try { [System.IO.File]::WriteAllText($repP, $report, (New-Object System.Text.UTF8Encoding($false))) } catch { }
LW ('小报已写 ' + $repP)
if ($DryRun) { Write-Output $report; return }

# 发给图图（QQ 私聊，同 balance-alert 通道）
$cfg = $null
try { $cfg = Get-Content (Join-Path $ToolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
if (-not $cfg -or -not $cfg.targets -or @($cfg.targets).Count -eq 0) { LW '没有 qq 配置，只留了文件'; return }
$target = @($cfg.targets)[0]
try {
  $body = (@{ user_id = [int64]$target; message = $report } | ConvertTo-Json -Compress)
  $req = [System.Net.WebRequest]::Create('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg')
  $req.Proxy = $null; $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Timeout = 15000
  $req.Headers.Add('Authorization', 'Bearer ' + $cfg.token)
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
  $req.ContentLength = $bytes.Length
  $ws = $req.GetRequestStream(); $ws.Write($bytes, 0, $bytes.Length); $ws.Close()
  $resp = $req.GetResponse(); $resp.Close()
  LW '小报已私聊发给图图'
} catch {
  LW ('小报发送失败（文件在）: ' + $_.Exception.Message)
}
