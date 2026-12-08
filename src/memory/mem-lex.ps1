# mem-lex.ps1 —— 纯词法兜底检索（不依赖 embedding）
# 用途：8090 / 8088 任一不可用时，按 2-gram 覆盖率在对话原话与事实文件里找"字面命中"的旧话。
# 设计约束（WB 评审5 Q3）：命中内容必须能标明是「字面检索」，不能冒充"我想起来了"。
#
# 用法：
#   powershell -File mem-lex.ps1 -Query "生日" -K 4
# 输出：每行一条，含时间、渠道、角色、原文摘录；无命中时输出 NOHIT。
param(
  [Parameter(Mandatory = $true)][string]$Query,
  [int]$K = 4,
  [int]$MinCoverage = 55,      # 2-gram 覆盖率百分比下限
  [int]$MaxPerFile = 4000,     # 每个文件最多看多少行，防止极端文件拖慢
  [ValidateSet('fast', 'full')][string]$Mode = 'fast'
)

$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$skip = 'cachetest|probe|zzcheck|memcheck'

function Get-Grams([string]$s) {
  $clean = ($s -replace '[\s\p{P}\p{S}]', '')
  $arr = New-Object System.Collections.Generic.List[string]
  if ($clean.Length -lt 2) { if ($clean.Length -eq 1) { $arr.Add($clean) }; return , $arr.ToArray() }
  for ($i = 0; $i -lt $clean.Length - 1; $i++) { $g = $clean.Substring($i, 2); if (-not $arr.Contains($g)) { $arr.Add($g) } }
  return , $arr.ToArray()
}

$qArr = Get-Grams $Query
$qGrams = New-Object System.Collections.Generic.HashSet[string]
foreach ($g in $qArr) { [void]$qGrams.Add($g) }
if ($qGrams.Count -eq 0) { 'NOHIT'; exit 0 }

$hits = New-Object System.Collections.Generic.List[object]

function Score-Text([string]$text) {
  if ([string]::IsNullOrWhiteSpace($text)) { return 0.0 }
  $tArr = Get-Grams $text
  $tg = New-Object System.Collections.Generic.HashSet[string]
  foreach ($g in $tArr) { [void]$tg.Add($g) }
  $hit = 0
  foreach ($g in $qGrams) { if ($tg.Contains($g)) { $hit++ } }
  return [double]$hit / [double]$qGrams.Count
}

function Format-Time([long]$ms) {
  try { return [DateTimeOffset]::FromUnixTimeMilliseconds($ms).ToLocalTime().ToString('MM-dd HH:mm') } catch { return '??' }
}

# 1) 对话原话（私聊优先，其次群聊/其它）
$allFiles = Get-ChildItem $dir -Filter 'archive-*.jsonl' -File |
         Where-Object { $_.Name -notmatch $skip -and $_.Length -gt 0 }
if ($Mode -eq 'fast') {
  # 快速模式：只扫私聊原话（她与图图的对话才是有记忆价值的那部分）+ 事实文件在下面单独扫
  $files = $allFiles | Where-Object { $_.Name -like 'archive-private-2026-*' } | Sort-Object Name -Descending
  $MaxPerFile = [Math]::Min($MaxPerFile, 1200)
} else {
  $files = $allFiles | Sort-Object @{ Expression = { if ($_.Name -like 'archive-private-2026-*') { 0 } elseif ($_.Name -like 'archive-private-*') { 1 } else { 2 } } }, Name
}

foreach ($f in $files) {
  $chan = if ($f.Name -like 'archive-private-2026-*') { '私聊' }
          elseif ($f.Name -like 'archive-g*') { '群聊' }
          else { '其它' }
  $n = 0
  foreach ($line in [System.IO.File]::ReadLines($f.FullName)) {
    $n++; if ($n -gt $MaxPerFile) { break }
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try { $o = $line | ConvertFrom-Json } catch { continue }
    $txt = [string]$o.c
    if ([string]::IsNullOrWhiteSpace($txt)) { continue }
    $sc = Score-Text $txt
    if ($sc -lt ($MinCoverage / 100.0)) { continue }
    $role = if ($o.r -eq 'user') { '图图' } else { '她' }
    $tt = if ($o.t) { Format-Time ([long]$o.t) } else { '??' }
    $excerpt = ($txt -replace '\s+', ' '); if ($excerpt.Length -gt 90) { $excerpt = $excerpt.Substring(0, 90) + '…' }
    $hits.Add([pscustomobject]@{ Score = $sc; Time = $tt; Chan = $chan; Role = $role; Text = $excerpt })
  }
}

# 2) 事实文件（逐行）
foreach ($name in @('memory-facts.md', 'memory-archive-facts.md', 'memory-core.md')) {
  $p = Join-Path $dir $name
  if (-not (Test-Path $p)) { continue }
  foreach ($line in [System.IO.File]::ReadLines($p)) {
    if ($line -notmatch '^- ') { continue }
    $sc = Score-Text $line
    if ($sc -lt ($MinCoverage / 100.0)) { continue }
    $excerpt = ($line -replace '^- ', ''); if ($excerpt.Length -gt 90) { $excerpt = $excerpt.Substring(0, 90) + '…' }
    $hits.Add([pscustomobject]@{ Score = $sc; Time = '—'; Chan = '事实'; Role = '档'; Text = $excerpt })
  }
}

if ($hits.Count -eq 0) { 'NOHIT'; exit 0 }

$top = $hits | Sort-Object -Property Score -Descending | Select-Object -First $K
foreach ($h in $top) {
  '{0,4:N0}%  {1}  {2} {3}: {4}' -f ($h.Score * 100), $h.Time, $h.Chan, $h.Role, $h.Text
}
