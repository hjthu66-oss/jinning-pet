# -*- coding: utf-8 -*-
# 边缘记忆的淡忘与唤醒（图图 2026-10-29 说的设计：重要的记牢，边缘的一点点淡忘，
# 最后只剩一个字，然后消失；200 天内被提起就能重新唤醒，再进入衰减，这样就不会一直满）
# 用法：
#   -Mode harvest   从 daily-core.md 和 rsum-*.md 收新记忆进 state\edge-memory.json
#   -Mode tick      按时间推进衰减（每天跑一次）
#   -Mode touch     被提到时唤醒（-Text 传入用户这句话）
#   -Mode list      看看现在哪些在淡忘
#   -Mode selftest  自测
param(
  [ValidateSet('harvest', 'tick', 'touch', 'list', 'selftest', 'conflicts', 'supersede')]
  [string]$Mode = 'tick',
  [string]$Mode2 = '',
  [string]$Id = '',
  [string]$By = '',
  [string]$Text = ''
)
$ErrorActionPreference = 'Stop'
$toolDir = $PSScriptRoot
$storeP = Join-Path $toolDir 'state\edge-memory.json'
# 仅供测试：允许用环境变量指向临时文件，避免跟正在聊天的进程抢同一个 store
if ($env:YUTU_MEM_STORE) { $storeP = [string]$env:YUTU_MEM_STORE }
$logP = Join-Path $toolDir 'memory-decay.log'
# 2026-10-30 内核 v2 阶段1：state 文件统一走 store.ps1（加锁 + 原子写 + .prev 备份）
. (Join-Path $toolDir 'store.ps1')

function SayD([string]$m) { try { [System.IO.File]::AppendAllText($logP, ('[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $m + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { } }
$encN = New-Object System.Text.UTF8Encoding($false)
$encB = New-Object System.Text.UTF8Encoding($true)

# 记忆条目：id / text 原话 / src 出处 / created 出生 / lastHit 最后一次被提起 / hits 被提起次数 / gone 是否已消失
function Load-Store {
  $j = Read-StateJsonFile $storeP
  if ($null -eq $j -or -not $j.items) { return @() }
  return @($j.items)
}
# 只写、不加锁（调用方若已在 Invoke-StoreLock 里就用这个，避免自己等自己的锁）
function Save-StoreRaw($items) {
  $o = [pscustomobject]@{ version = 1; updated = [DateTimeOffset]::Now.ToString('yyyy-MM-dd HH:mm:ss'); items = @($items) }
  $json = ConvertTo-Json -InputObject $o -Depth 6 -Compress
  Write-StateFileAtomic -Path $storeP -Text $json
  return
}
function Save-Store($items) {
  Invoke-StoreLock -Name 'edge-memory.json' -Body { Save-StoreRaw $items } | Out-Null
  return
}
function New-Item2([string]$text, [string]$src, [long]$created) {
  $t = ($text -replace '\s+', ' ').Trim()
  if ($t.Length -lt 6) { return $null }
  if ($t.Length -gt 80) { $t = $t.Substring(0, 80) }
  $id = [System.BitConverter]::ToString((New-Object Security.Cryptography.SHA256Managed).ComputeHash([System.Text.Encoding]::UTF8.GetBytes($src + '|' + $t))).Replace('-', '').Substring(0, 12)
  return [pscustomobject]@{ id = $id; text = $t; src = $src; created = $created; lastHit = $created; hits = 0; gone = $false }
}
# 阶段：0 完整 / 1 大半 / 2 半句 / 3 一个字 / 4 没了（200 天）
# 2026-10-30 内核 v2 阶段 0：实现搬到 memory-view.ps1（Get-MemoryStage / Get-MemoryView），这里只留兼容入口
. (Join-Path $toolDir 'memory-view.ps1')
function Get-Stage([long]$ageDays) {
  return (Get-MemoryStage ([double]$ageDays))
}
function Show-Faded([pscustomobject]$it) {
  return (Get-MemoryView -Item $it).display
}

# ---- 收割：daily-core 的每日要紧事 + rsum 的摘要行 ----
function Do-Harvest {
  $items = @(Load-Store)
  $have = @{}
  foreach ($x in $items) { $have[[string]$x.id] = $true }
  $added = 0
  $dayRe = '^=====\s*(\d{4}-\d{2}-\d{2})'
  $coreP = Join-Path $toolDir 'daily-core.md'
  if (Test-Path $coreP) {
    $day = ''; $base = 0L
    foreach ($ln in @(Get-Content $coreP -Encoding UTF8)) {
      if ($ln -match $dayRe) {
        $day = $matches[1]
        $base = ([DateTimeOffset]::ParseExact($day, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)).ToUnixTimeMilliseconds()
        continue
      }
      if ($ln -match '^-\s+(.{6,})' -and $base -gt 0) {
        $it = New-Item2 $matches[1] ('daily-core|' + $day) $base
        if ($it -and -not $have[$it.id]) { $items += $it; $have[$it.id] = $true; $added++ }
      }
    }
  }
  foreach ($f in @(Get-ChildItem $toolDir -Filter 'rsum-*.md')) {
    $base = 0L
    foreach ($ln in @(Get-Content $f.FullName -Encoding UTF8)) {
      if ($ln -match '^##\s*(\d{4}-\d{2}-\d{2})\s+(\d{1,2}:\d{2})') {
        $base = ([DateTimeOffset]::ParseExact($matches[1] + ' ' + $matches[2], 'yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)).ToUnixTimeMilliseconds()
        continue
      }
      if ($ln -match '^-\s+(.{6,})' -and $base -gt 0) {
        $it = New-Item2 $matches[1] ('rsum|' + $f.Name) $base
        if ($it -and -not $have[$it.id]) { $items += $it; $have[$it.id] = $true; $added++ }
      }
    }
  }
  Save-Store $items
  SayD ('收割：新增 ' + $added + ' 条，共 ' + @($items).Count + ' 条')
  return ('收割完成：新增 ' + $added + ' 条，总 ' + @($items).Count + ' 条')
}

# ---- 2026-10-30 P0：冲突检测（只报告，不自动删、不自动标）----
# 判定：同一话题（显著 2 字片段重叠 >= 3）但内容差得多（字符 bigram Jaccard < 0.5）、且 created 相差 <= 7 天。
function Get-SigShingles($items) {
  $df = @{}
  $sh = @{}
  foreach ($it in $items) {
    $s = Get-Shingles ([string]$it.text)
    $u = @($s | Select-Object -Unique)
    $sh[[string]$it.id] = $u
    foreach ($x in $u) { if ($df.ContainsKey($x)) { $df[$x]++ } else { $df[$x] = 1 } }
  }
  $thr = [Math]::Max(3, [int]($items.Count * 0.02))
  return @{ df = $df; sh = $sh; thr = $thr }
}
function Do-Conflicts {
  $all = @(Load-Store)
  $items = @($all | Where-Object { (-not $_.gone) -and (-not $_.supersededBy) })
  $sig = Get-SigShingles $items
  $df = $sig.df; $sh = $sig.sh; $thr = $sig.thr
  $cand = @()
  for ($i = 0; $i -lt $items.Count; $i++) {
    for ($j = $i + 1; $j -lt $items.Count; $j++) {
      $a = $items[$i]; $b = $items[$j]
      $dday = [Math]::Abs(([long]$a.created - [long]$b.created) / 86400000.0)
      if ($dday -gt 7) { continue }
      $ov = 0
      foreach ($x in $sh[[string]$a.id]) { if ($df[$x] -le $thr -and ($sh[[string]$b.id] -contains $x)) { $ov++ } }
      if ($ov -lt 2) { continue }
      $ta = ([string]$a.text -replace "[^\u4e00-\u9fa5A-Za-z0-9]", "")
      $tb = ([string]$b.text -replace "[^\u4e00-\u9fa5A-Za-z0-9]", "")
      $ba = @(); for ($k = 0; $k -le $ta.Length - 2; $k++) { $ba += $ta.Substring($k, 2) }
      $bb = @(); for ($k = 0; $k -le $tb.Length - 2; $k++) { $bb += $tb.Substring($k, 2) }
      $inter = @($ba | Where-Object { $bb -contains $_ } | Select-Object -Unique).Count
      $union = @(@($ba) + @($bb) | Select-Object -Unique).Count
      if ($union -le 0) { continue }
      $jac = [Math]::Round($inter / $union, 3)
      if ($jac -ge 0.5) { continue }
      $cand += [pscustomobject]@{ a = [string]$a.id; b = [string]$b.id; overlap = $ov; jaccard = $jac; ta = [string]$a.text; tb = [string]$b.text; detectedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm") }
    }
  }
  $out = @($cand | Sort-Object -Property @{ Expression = "overlap"; Descending = $true } | Select-Object -First 50)
  $p = Join-Path $toolDir "state\memory-conflicts.json"
  $j = if ($out.Count -eq 0) { "[]" } else { ConvertTo-Json @($out) -Depth 6 }
  [System.IO.File]::WriteAllText($p, $j, (New-Object System.Text.UTF8Encoding($false)))
  SayD ("冲突扫描：可疑 " + $out.Count + " 对")
  if ($out.Count -eq 0) { return "冲突扫描完成：没有可疑的" }
  return ("冲突扫描完成：可疑 " + $out.Count + " 对，写在 state\memory-conflicts.json")
}
# 手工指定取代关系：memory-decay.ps1 -Mode supersede -Id 旧条目id -By 新条目id
function Do-Supersede([string]$oldId, [string]$newId) {
  if (-not $oldId -or -not $newId) { return "缺 -Id 或 -By" }
  $items = @(Load-Store)
  $old = @($items | Where-Object { [string]$_.id -eq $oldId })
  $new = @($items | Where-Object { [string]$_.id -eq $newId })
  if ($old.Count -eq 0) { return ("没找到旧条目 " + $oldId) }
  if ($new.Count -eq 0) { return ("没找到新条目 " + $newId) }
  $old[0] | Add-Member -NotePropertyName supersededBy -NotePropertyValue $newId -Force
  $old[0] | Add-Member -NotePropertyName supersededAt -NotePropertyValue ([DateTimeOffset]::Now.ToUnixTimeMilliseconds()) -Force
  Save-Store $items
  SayD ("取代：" + $oldId + " <- " + $newId)
  return ("已标记取代：" + $oldId + " 被 " + $newId + " 取代")
}

# ---- 推进衰减 ----
function Do-Tick {
  $items = Load-Store
  $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $gone = 0; $faded = 0
  foreach ($it in $items) {
    # 2026-11-06 四层设计 §3.2：floor 白名单——主人相关 / 约定 / 欠的钱事 / 道歉 永不 gone，最多缩成词
    $isFloor = $false
    try { if ($null -ne $it.PSObject.Properties['floor'] -and $it.floor -eq $true) { $isFloor = $true } } catch { }
    if (-not $isFloor) {
      $tx = [string]$it.text
      if ($tx -match '图图|主人|答应|约定|欠|道歉|不许|别忘了|名字') { $isFloor = $true }
      if ($isFloor) { $it | Add-Member -NotePropertyName floor -NotePropertyValue $true -Force }
    }
    $age = ($now - [long]$it.lastHit) / 86400000.0
    $st = Get-Stage $age
    if ($isFloor -and $st -ge 3) { $st = 2 }   # floor 最多淡到「半句」，不再往下掉
    if ($st -ge 4 -and -not $it.gone -and -not $isFloor) { $it.gone = $true; $gone++ }
    elseif ($st -ge 2) { $faded++ }
  }
  # 消失超过 400 天的直接清掉，别一直占着
  $keep = @($items | Where-Object { (-not $_.gone) -or ((($now - [long]$_.lastHit) / 86400000.0) -lt 400) })
  Save-Store $keep
  SayD ('衰减：正在淡忘 ' + $faded + ' 条，本次消失 ' + $gone + ' 条，剩余 ' + @($keep).Count + ' 条')
  return ('衰减完成：淡忘中 ' + $faded + ' 条，消失 ' + $gone + ' 条，剩 ' + @($keep).Count + ' 条')
}

# ---- 被提起就唤醒（重新进入衰减） ----
function Get-Shingles([string]$s) {
  $s2 = ($s -replace '[^\u4e00-\u9fa5A-Za-z0-9]', '')
  $out = @()
  for ($i = 0; $i -le $s2.Length - 2; $i++) { $out += $s2.Substring($i, 2) }
  return $out
}
function Do-Touch([string]$txt) {
  if (-not $txt) { return '' }
  $hits = @(Get-Shingles $txt)
  $hit = @{}
  foreach ($h in $hits) { $hit[$h] = $true }
  $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  # 读 → 改 → 写 必须一把锁做完，否则和 tick / harvest 同时跑会互相覆盖
  $awake = Invoke-StoreLock -Name 'edge-memory.json' -Body {
    $items = Load-Store
    # 2026-10-30：先数每个 bigram 在整个库里出现于多少条，把「我让 / 让他」这种烂大街的剔掉。
    # 不剔的话，随便一句话都能命中十几条无关记忆，全被刷新成"刚想起来"，记忆就永远不会淡。
    $df = @{}
    foreach ($it0 in $items) {
      foreach ($b0 in @(Get-Shingles ([string]$it0.text) | Select-Object -Unique)) { $df[$b0] = [int]$df[$b0] + 1 }
    }
    $dfMax = [Math]::Max(3, [int]($items.Count * 0.02))
    $wk = @()
    foreach ($it in $items) {
      $sh = @(Get-Shingles ([string]$it.text) | Select-Object -Unique | Select-Object -First 40)
      $n = 0
      foreach ($sh1 in $sh) {
        if (-not $hit.ContainsKey($sh1)) { continue }
        if ([int]$df[$sh1] -gt $dfMax) { continue }
        $n++
      }
      if ($n -ge 2) {
        $it.lastHit = $now
        $it.hits = [int]$it.hits + 1
        $it.gone = $false
        $wk += [pscustomobject]@{ text = [string]$it.text; hits = [int]$it.hits }
      }
    }
    if ($wk.Count -gt 0) {
      Save-StoreRaw $items
      SayD ('唤醒 ' + $wk.Count + ' 条记忆：' + (($wk | Select-Object -First 3 | ForEach-Object { $_.text.Substring(0, [Math]::Min(18, $_.text.Length)) }) -join ' / '))
    }
    return , @($wk)
  }
  return (@($awake) | Select-Object -First 5)
}

function Do-List {
  $items = Load-Store
  $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $lines = @()
  foreach ($it in $items) {
    if ($it.gone) { continue }
    if ($it.supersededBy) { continue }
    $age = [int](($now - [long]$it.lastHit) / 86400000.0)
    if ($age -lt 7) { continue }
    $lines += ('[' + $age + '天/' + (Get-Stage $age) + '段] ' + (Show-Faded $it))
  }
  if ($lines.Count -eq 0) { return '还没有在淡忘的记忆' }
  return ($lines | Select-Object -Last 20) -join "`r`n"
}

function Do-SelfTest {
  $fails = @()
  $old = $storeP
  $storeP = Join-Path $toolDir ('state\_tmp-decay-test-' + $PID + '.json')
  try {
    if (Test-Path $storeP) { Remove-Item $storeP -Force }
    $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $mk = @(
      [pscustomobject]@{ id = 'a1'; text = '图图肚子疼那天没去上课，我让他喝热水'; src = 't'; created = $now; lastHit = $now - [long](1 * 86400000); hits = 0; gone = $false },
      [pscustomobject]@{ id = 'a2'; text = '图图说他不理解数学课证明题'; src = 't'; created = $now; lastHit = $now - [long](20 * 86400000); hits = 0; gone = $false },
      [pscustomobject]@{ id = 'a3'; text = '他说等期末考完一起去吃大白饭'; src = 't'; created = $now; lastHit = $now - [long](120 * 86400000); hits = 0; gone = $false },
      [pscustomobject]@{ id = 'a4'; text = '他在手机上打游戏输了三次'; src = 't'; created = $now; lastHit = $now - [long](220 * 86400000); hits = 0; gone = $false }
    )
    Save-Store $mk
    $l = Do-Tick
    if ($l -notmatch '消失 1 条') { $fails += '200 天前的没消失' }
    $all = Load-Store
    $a1 = @($all | Where-Object { $_.id -eq 'a1' })[0]
    $a3 = @($all | Where-Object { $_.id -eq 'a3' })[0]
    if ((Show-Faded $a1) -ne '图图肚子疼那天没去上课，我让他喝热水') { $fails += '3 天内的应该是完整句子' }
    if ((Show-Faded $a3).Length -gt 4) { $fails += '120 天的应该只剩一个字' }
    # 唤醒：提到「肚子疼」「喝热水」
    $w = Do-Touch '他还说肚子疼，要不要喝热水'
    if (@($w).Count -lt 1) { $fails += '提及时没唤醒' }
    $all2 = Load-Store
    $a1b = @($all2 | Where-Object { $_.id -eq 'a1' })[0]
    if ([int]$a1b.hits -lt 1) { $fails += '唤醒没记次数' }
    if ((Show-Faded $a1b) -ne '图图肚子疼那天没去上课，我让他喝热水') { $fails += '唤醒后又变完整' }
  } finally {
    if (Test-Path $storeP) { Remove-Item $storeP -Force -ErrorAction SilentlyContinue }
    if (Test-Path ($storeP + '.prev')) { Remove-Item ($storeP + '.prev') -Force -ErrorAction SilentlyContinue }
    $storeP = $old
  }
  if ($fails.Count -eq 0) { return 'SELFTEST OK' }
  return ('SELFTEST FAIL: ' + ($fails -join '; '))
}

$out = ''
try {
  switch ($Mode) {
    'harvest' { $out = Do-Harvest }
    'tick' { $out = Do-Tick }
    'touch' { $out = ((Do-Touch $Text | ForEach-Object { $_.text }) -join "`r`n") }
    'list' { $out = Do-List }
    'conflicts' { $out = Do-Conflicts }
    'supersede' { $o1 = if ($Id) { $Id } else { $Text }; $n1 = if ($By) { $By } else { $Mode2 }; $out = Do-Supersede -oldId $o1 -newId $n1 }
    'selftest' { $out = Do-SelfTest }
  }
} catch {
  $out = 'ERR: ' + $_.Exception.Message
  SayD ('出错：' + $_.Exception.Message)
}
Write-Output $out
