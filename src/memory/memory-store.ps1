param(
  [switch]$Rebuild,      # 只按 facts 重建 digest + archive
  [switch]$Migrate,      # 把现有 memory-digest.md 迁移成结构化 facts
  [switch]$Status
)

# memory-store.ps1 -- 她的长期记忆存储层（为"养很多年"设计）
#
# 设计原则：
#   1. **事实只追加，不覆盖**：memory-facts.jsonl 是唯一真相，一行一条，永不删改
#   2. **digest 是视图**：memory-digest.md 由 facts 派生（每个主题取最新一条），给提示词用
#   3. **被取代的不丢**：旧版本追加进 memory-archive.md，带时间
#   4. **纯文本自持**：全部 JSONL/Markdown，10 年后记事本也能读，不依赖任何插件/数据库
#
# 记录格式（每行一个 JSON）：
#   { "t": "2026-10-24 18:40:00", "topic": "名字", "text": "- 我叫鱼图…", "src": "digest" }
$ErrorActionPreference = 'Continue'
$d = $PSScriptRoot
$factsP = Join-Path $d 'memory-facts.jsonl'
$digP = Join-Path $d 'memory-digest.md'
$arcP = Join-Path $d 'memory-archive.md'

# 主题关键词表：同一主题的新记录会取代旧记录进 digest，旧的进 archive
$topics = [ordered]@{
  '名字'     = @('叫鱼图', '名字是', '记成蓝', '改口')
  '群权限'   = @('按群', '自由发言', '静音', '禁言', '艾特')
  '认群错'   = @('认混', '弄晚', '对不上号', '该静音')
  '拒绝越权' = @('删管理员', '设成管理员', '关机')
  '木子大王' = @('木子大王')
  '进群'     = @('进不去群', '靠人拉', '切我号', '弄进群')
  '编程'     = @('编程学到', '想过要学', '没正经学')
  '原神'     = @('原神')
  '阿蓝'     = @('阿蓝')
  '看图'     = @('能看图', '画面描述', '表情包')
  '夸赞'     = @('聪明', '没头没尾', '话说清楚')
  '工具'     = @('工具', 'recall', '翻档案', '搜索')
  '额度'     = @('token', '额度', '限额', '大白饭')
  '关系'     = @('图图', '阿潜', '主人')
}

function Get-Topic([string]$text) {
  foreach ($k in $topics.Keys) {
    foreach ($kw in $topics[$k]) { if ($text -match [regex]::Escape($kw)) { return $k } }
  }
  return '其他'
}

function Read-Facts {
  $out = @()
  if (Test-Path $factsP) {
    foreach ($ln in [System.IO.File]::ReadLines($factsP, [System.Text.Encoding]::UTF8)) {
      if (-not $ln.Trim()) { continue }
      try { $out += ($ln | ConvertFrom-Json) } catch { }
    }
  }
  return $out
}

function Add-Fact([string]$text, [string]$topic = '', [string]$src = 'manual') {
  $t = $text.Trim()
  if (-not $t) { return }
  if (-not $topic) { $topic = Get-Topic $t }
  # 2026-11-06 四层设计 §3.1：写入时补齐 layer / imp / emo / prov / lastHit / ttlDays
  $layer = 'L2'
  if ($t -match '图图|主人|名字|答应|约定|不许|别忘了|雷点') { $layer = 'L1' }
  $imp = 0.5
  if ($layer -eq 'L1') { $imp = 1.0 }
  elseif ($t -match '喜欢|讨厌|怕|习惯|每周|每天') { $imp = 0.6 }
  $emo = 0.0
  try {
    $eP = Join-Path $d 'emotion-state.json'
    if (Test-Path $eP) {
      $ej = [System.IO.File]::ReadAllText($eP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $num = 0.0
      if ($null -ne $ej.lastDeltaV) { $num = [Math]::Abs([double]$ej.lastDeltaV) }
      elseif ($null -ne $ej.valence) { $num = [Math]::Abs([double]$ej.valence) * 0.5 }
      $emo = [Math]::Round([Math]::Min(1.0, $num), 2)
    }
  } catch { }
  $prov = '我经历过的'
  if ($t -match '图图') { $prov = '图图亲口说的' }
  elseif ($src -match 'self|thought|念头') { $prov = '我自己写的念头' }
  elseif ($src -match 'remind|提醒') { $prov = '系统给我的提醒' }
  elseif ($src -match 'group|群') { $prov = '群里听来的' }
  $ttl = 90
  if ($layer -eq 'L1') { $ttl = 0 }
  $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $rec = @{ t = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); topic = $topic; text = $t; src = $src; layer = $layer; imp = $imp; emo = $emo; prov = $prov; lastHit = $nowMs; ttlDays = $ttl } | ConvertTo-Json -Compress
  [System.IO.File]::AppendAllText($factsP, ($rec + "`n"), (New-Object System.Text.UTF8Encoding($false)))
}

function Rebuild {
  $facts = @(Read-Facts)
  if ($facts.Count -eq 0) { Write-Host '没有 facts，跳过重建'; return }

  # 每个主题取"最后一条"作为现行记忆；同主题更早的进 archive
  $latest = @{}
  $superseded = @{}
  foreach ($f in $facts) {
    $tp = [string]$f.topic
    if (-not $tp) { $tp = '其他' }
    if ($latest.ContainsKey($tp)) {
      if (-not $superseded.ContainsKey($tp)) { $superseded[$tp] = @() }
      $superseded[$tp] += $latest[$tp]
    }
    $latest[$tp] = $f
  }

  # ---- digest：现行记忆，带首次/最后时间 ----
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.AppendLine('## 现行记忆（自动生成，别手改；改事实请写 memory-facts.jsonl）')
  [void]$sb.AppendLine('- （这是摘要不是原话；要原话请翻 archive-*.jsonl）')
  foreach ($tp in $latest.Keys) {
    $f = $latest[$tp]
    [void]$sb.AppendLine([string]$f.text)
  }
  [System.IO.File]::WriteAllText($digP, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

  # ---- archive：被取代的旧版本，带时间，只追加 ----
  $old = ''
  if (Test-Path $arcP) { $old = [System.IO.File]::ReadAllText($arcP, [System.Text.Encoding]::UTF8) }
  $add = New-Object System.Text.StringBuilder
  foreach ($tp in $superseded.Keys) {
    foreach ($f in $superseded[$tp]) {
      $line = '- [' + [string]$f.t + '][' + $tp + '] ' + (([string]$f.text) -replace '^-\s*', '')
      if ($old -notmatch [regex]::Escape($line)) { [void]$add.AppendLine($line) }
    }
  }
  if ($add.Length -gt 0) {
    if (-not $old) { $old = "# 她的旧记忆（被新版本取代的，按时间保留，永不删）`r`n`r`n" }
    [System.IO.File]::WriteAllText($arcP, ($old + $add.ToString()), (New-Object System.Text.UTF8Encoding($false)))
  }

  Write-Host ('digest 现有 ' + $latest.Keys.Count + ' 个主题；archive 归档 ' + $superseded.Keys.Count + ' 个主题的旧版本')
}

function Migrate {
  if (-not (Test-Path $digP)) { Write-Host '没有 digest 可迁移'; return }
  $n = 0
  foreach ($ln in [System.IO.File]::ReadLines($digP, [System.Text.Encoding]::UTF8)) {
    $t = $ln.Trim()
    if (-not $t -or $t -match '^##' -or $t -notmatch '^-') { continue }
    Add-Fact $t '' 'digest-migrate'
    $n++
  }
  Write-Host ('已迁移 ' + $n + ' 条旧记忆到 memory-facts.jsonl')
}

if ($Status) {
  $facts = @(Read-Facts)
  Write-Host ('facts 条数: ' + $facts.Count)
  $g = $facts | Group-Object topic | Sort-Object Count -Descending
  foreach ($x in $g) { Write-Host ('  ' + $x.Name.PadRight(10) + $x.Count) }
  if (Test-Path $arcP) { Write-Host ('archive: ' + [math]::Round((Get-Item $arcP).Length/1KB,1) + ' KB') }
  exit 0
}
if ($Migrate) { Migrate }
if ($Rebuild -or $Migrate) { Rebuild }
