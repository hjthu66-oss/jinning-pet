# weekly-seen.ps1 -- 把「她这一周自己看到的东西」整理成一页（2026-11-07 图图：每周整理一页给我看）
param([switch]$DryRun, [switch]$NoSend, [switch]$ForceSend)  # 2026-11-07：只生成不发送，用来验收；2026-11-13：加 -NoSend/-ForceSend

$ErrorActionPreference = 'Continue'
$root = 'D:\dsh-pet-tools'
$seenP = Join-Path $root 'state\seen.jsonl'
$outMd = Join-Path $root 'weekly-seen.md'
$outHtml = Join-Path $root 'memory-map\她这一周.html'
$logP = Join-Path $root 'weekly-seen.log'
function L([string]$m) { Add-Content -Path $logP -Value ((Get-Date -Format 'MM-dd HH:mm') + ' | ' + $m) -Encoding UTF8 }
if (-not (Test-Path $seenP)) { L '没有 seen.jsonl'; exit 0 }

$since = (Get-Date).AddDays(-7)
$rows = @()
foreach ($ln in [IO.File]::ReadAllLines($seenP, [Text.Encoding]::UTF8)) {
  if (-not $ln.Trim()) { continue }
  try { $o = $ln | ConvertFrom-Json } catch { continue }
  $ts = $null
  try { $ts = [datetime]::ParseExact([string]$o.ts, 'yyyy-MM-dd HH:mm', $null) } catch { }
  if (-not $ts -or $ts -lt $since) { continue }
  $rows += [pscustomobject]@{ ts = $ts; src = [string]$o.src; title = [string]$o.title; take = [string]$o.take }
}
$rows = @($rows | Sort-Object ts -Descending)
$bySrc = $rows | Group-Object src | Sort-Object Count -Descending

$md = @()
$md += '# 她这一周自己看的东西'
$md += ''
$md += ('范围：' + $since.ToString('MM-dd') + ' ~ ' + (Get-Date).ToString('MM-dd') + '，共 **' + $rows.Count + '** 条')
$md += ''
$md += '## 来源分布'
foreach ($g in $bySrc) { $md += ('- ' + $g.Name + '：' + $g.Count + ' 条') }
$md += ''
$md += '## 她说了什么'
foreach ($r in ($rows | Select-Object -First 20)) {
  $md += ('### ' + $r.ts.ToString('MM-dd HH:mm') + ' · ' + $r.src)
  $md += ('- 看了：' + $r.title)
  if ($r.take) { $md += ('- 她说：' + $r.take) }
  $md += ''
}
[IO.File]::WriteAllText($outMd, ($md -join "`r`n"), [Text.UTF8Encoding]::new($false))

# 一页 HTML（深色卡片，跟控制台一个调子）
$cards = ''
foreach ($r in ($rows | Select-Object -First 30)) {
  $cards += ('<div class="c"><div class="h"><span class="s">' + [Net.WebUtility]::HtmlEncode($r.src) + '</span><span class="t">' + $r.ts.ToString('MM-dd HH:mm') + '</span></div>' +
             '<div class="ti">' + [Net.WebUtility]::HtmlEncode($r.title) + '</div>' +
             '<div class="q">' + [Net.WebUtility]::HtmlEncode($r.take) + '</div></div>')
}
$dist = ''
foreach ($g in $bySrc) { $dist += ('<span class="tag">' + [Net.WebUtility]::HtmlEncode($g.Name) + ' · ' + $g.Count + '</span>') }
$html = @"
<!doctype html><html lang="zh"><head><meta charset="utf-8"><title>她这一周看了什么</title>
<style>
body{margin:0;background:#0b1220;color:#cfe2ff;font-family:"Microsoft YaHei",system-ui,sans-serif}
.wrap{max-width:1100px;margin:0 auto;padding:28px 22px 60px}
h1{font-size:22px;margin:0 0 6px}
.sub{color:#7d93b3;font-size:13px;margin-bottom:18px}
.tags{margin-bottom:18px}
.tag{display:inline-block;background:#132238;border:1px solid #24405f;border-radius:999px;padding:4px 10px;margin:0 6px 6px 0;font-size:12px;color:#9fc4f0}
.c{background:#101a2b;border:1px solid #1d2c42;border-radius:12px;padding:12px 14px;margin-bottom:10px}
.h{display:flex;justify-content:space-between;font-size:12px;color:#7d93b3;margin-bottom:6px}
.ti{font-size:14px;color:#dbe9ff;margin-bottom:6px}
.q{font-size:13px;color:#9fb6d4;line-height:1.6}
</style></head><body><div class="wrap">
<h1>她这一周自己看的东西</h1>
<div class="sub">$($since.ToString('MM-dd')) ~ $(Get-Date -Format 'MM-dd')，共 $($rows.Count) 条</div>
<div class="tags">$dist</div>
$cards
</div></body></html>
"@
[IO.File]::WriteAllText($outHtml, $html, [Text.UTF8Encoding]::new($false))

# 2026-11-13：页面每天刷新，但「跟他说两句」只在周日跑（否则天天念叨）。
if ($NoSend) { L ('完成：本周 ' + $rows.Count + ' 条，已写 md/html（-NoSend 不私聊）'); exit 0 }
if (-not $ForceSend -and (Get-Date).DayOfWeek -ne 'Sunday') { L ('完成：本周 ' + $rows.Count + ' 条，已写 md/html（非周日不私聊）'); exit 0 }

# 私聊跟他说两句（用她自己的嘴说，不是报统计）
# 2026-11-07 图图：机械报条数「很人机」→ 改成让她从这周看的东西里挑一两件，用自己的话说。
try {
  $cfg = [IO.File]::ReadAllText((Join-Path $root 'qq-config.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
  $pick = @($rows | Select-Object -First 8 | ForEach-Object { '- ' + $_.src + '：' + $_.title + '（我当时想的是：' + $_.take + '）' }) -join "`n"
  $ask = '（系统提示）这周你自己上网看了这些东西：' + "`n" + $pick + "`n" + '用你自己的话跟图图说一两句：挑一两件你真觉得有意思或者有点想法的，说给他听。别报条数、别列来源、别写「整理好了」这种话，就像随口跟他讲你这两天看到的事。'
  if ($DryRun) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $root 'pet-brain.ps1') -Text $ask -ChatKey private -Owner 1 -NoWrite -NoHistory 2>&1 | Out-String
    $msg = (@($out -split "`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1)
    Write-Host ('[dry] ' + $msg)
  } else {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $root 'pet-brain.ps1') -Text $ask -ChatKey private -Owner 1 -NoWrite -NoHistory 2>&1 | Out-String
    $msg = (@($out -split "`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1)
    if ($msg -and $msg -ne '@@SILENT@@') {
      $body = @{ user_id = [long]$cfg.targets[0]; message = @(@{ type = 'text'; data = @{ text = [string]$msg } }) } | ConvertTo-Json -Depth 6 -Compress
      Invoke-RestMethod -Uri ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method Post -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 20 | Out-Null
      L ('已私聊他：' + $msg)
    }
  }
} catch { L ('发送失败: ' + $_.Exception.Message) }
L ('完成：本周 ' + $rows.Count + ' 条，已写 md/html')