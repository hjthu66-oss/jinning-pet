param(
  [string]$Root = $PSScriptRoot,
  [switch]$SelfTest,
  [switch]$Strict
)

# memory-audit.ps1 -- 记忆卫生检查
# 查的是"她的记忆有没有被污染/记错"，不是语法。check-all 会调它。
# 用法：memory-audit.ps1            检查当前目录
#       memory-audit.ps1 -Root <dir> 检查指定目录（自测用）
#       memory-audit.ps1 -SelfTest   跑噪音判定的内置自测（改完规则跑一遍）
$ErrorActionPreference = 'Continue'
$d = $Root
$bad = @()

function Add-Bad([string]$msg) { $script:bad += $msg }

# ---------- 噪音判定（2026-10-26 拆成硬/软两档） ----------
# 为什么要拆：以前把"静音/自由发言/关提醒"直接算污染，于是
#   "- 他让我静音尘世群，我答应等他说“恢复说话”再开口。"
# 这种【约定】也被判成跑腿数据，check-all 的记忆卫生项就挂了。
# 现在的规则：
#   硬噪音：磁盘数字、算数、回收站、清垃圾、日期口癖 —— 一律算污染，没有例外。
#   软噪音：群开关动作（静音/自由发言/关提醒）—— 只有"纯执行汇报"才算；
#           行里带 答应/约定/说好/讲好/承诺/商量 的是人和关系的事，放过。
function Get-NoiseLines([string[]]$lines) {
  $hardRe = '(\d+\.\d+\s?MB|\d+\.?\d*\s?G[BB]?\b|128\s*\*\s*7|回收站|清垃圾|C\s*盘|D\s*盘|今天是\s*\d+\s*月\s*\d+\s*号|测试君)'
  $softRe = '(静音|自由发言|提醒.*关)'
  $promiseRe = '(答应|约定|说好|讲好|承诺|商量)'
  return @($lines | Where-Object { $_ -match $hardRe -or ($_ -match $softRe -and $_ -notmatch $promiseRe) })
}

# ---------- 摘要可追溯性（2026-10-26 新增，默认只提示不判错） ----------
# 为什么只查引号里的话：摘要里带引号＝在引用原话，那就该一字不差地存在于原始记录里。
# 找不到有两种可能：①摘要把话编了/改写了（真问题）②原话已经滚出历史窗口（假警报）。
# 所以默认只打印【提示】不影响 check-all；要当硬错就用 -Strict。
function Get-UntraceableQuotes([string]$Text, [string]$CorpusNorm) {
  $out = @()
  if (-not $Text) { return $out }
  if (-not $CorpusNorm) { return $out }
  $norm = { param($s) ($s -replace '[^\u4e00-\u9fa5A-Za-z0-9]', '') }
  $ms = [regex]::Matches($Text, '「([^」]{4,40})」|“([^”]{4,40})”')
  foreach ($m in $ms) {
    $q = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
    $qn = & $norm $q
    if ($qn.Length -lt 4) { continue }
    if ($CorpusNorm.IndexOf($qn, [System.StringComparison]::Ordinal) -lt 0) { $out += $q }
  }
  return $out
}

# ---------- 自测（不碰真实记忆，只验判定函数） ----------
if ($SelfTest) {
  $cases = @(
    [pscustomobject]@{ Name = '承诺里提到静音 -> 放行'; Lines = @('- 他让我静音尘世群，我答应等他说“恢复说话”再开口。'); Want = 0 },
    [pscustomobject]@{ Name = '纯执行汇报算噪音';       Lines = @('- 我把尘世群静音了。'); Want = 1 },
    [pscustomobject]@{ Name = '磁盘数字算噪音';         Lines = @('- C 盘还剩 12.3 GB。'); Want = 1 },
    [pscustomobject]@{ Name = '日期口癖算噪音';         Lines = @('- 今天是 10 月 26 号。'); Want = 1 },
    [pscustomobject]@{ Name = '规则说明行以 > 开头 -> 放行'; Lines = @('> 不记跑腿工具的结果（磁盘数字、群开关）。'); Want = 0 }
  )
  $selffail = 0
  foreach ($c in $cases) {
    # 真实主流程会先滤掉以 > 开头的说明行，这里复现同一步
    $kept = @($c.Lines | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('>') })
    $got = @(Get-NoiseLines $kept).Count
    if ($got -ne $c.Want) {
      $selffail++
      Write-Host ('  [失败] ' + $c.Name + '：期望 ' + $c.Want + ' 行，实际 ' + $got + ' 行') -ForegroundColor Yellow
    }
  }
  # 引号可追溯自测：语料里有的放过，没有的提示
  $corpusS = '鱼图说：我饿了，想吃火锅。她还说：明天我去找你。'
  $corpusN = ($corpusS -replace '[^\u4e00-\u9fa5A-Za-z0-9]', '')
  $qc = @(
    [pscustomobject]@{ Name = '引用原话里的句子 -> 可追溯'; Line = '- 她说「我饿了，想吃火锅」。'; Want = 0 },
    [pscustomobject]@{ Name = '引用语料里没有的话 -> 提示'; Line = '- 她说「我今天被骂了」。'; Want = 1 },
    [pscustomobject]@{ Name = '引号里太短（<4 字）不算'; Line = '- 她说「嗯」。'; Want = 0 }
  )
  foreach ($c in $qc) {
    $got = @(Get-UntraceableQuotes $c.Line $corpusN).Count
    if ($got -ne $c.Want) {
      $selffail++
      Write-Host ('  [失败] ' + $c.Name + '：期望 ' + $c.Want + ' 条，实际 ' + $got + ' 条') -ForegroundColor Yellow
    }
  }
  $total = $cases.Count + $qc.Count
  if ($selffail -eq 0) {
    Write-Host ('记忆卫生自测通过（噪音 ' + $cases.Count + ' 条 + 引号 ' + $qc.Count + ' 条 = ' + $total + '/' + $total + '）') -ForegroundColor Green
    exit 0
  }
  exit 1
}

# 1) 滚动摘要里不许出现跑腿数据/日期口癖（规则说明行以 > 开头，放过）
foreach ($f in @(Get-ChildItem $d -Filter 'rsum-*.md' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '-\d{4}-\d{2}\.md$' })) {
  $lines = @([System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('>') })
  $hit = @(Get-NoiseLines $lines)
  if ($hit.Count -gt 0) { Add-Bad ($f.Name + ' 有 ' + $hit.Count + ' 行跑腿数据/日期口癖，例：' + $hit[0].Trim()) }
}

# 2) 对话历史里不许把【内部】脚手架当"对方说的话"存着
foreach ($f in @(Get-ChildItem $d -Filter 'brain-history-*.json' -File -ErrorAction SilentlyContinue)) {
  try {
    $h = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $n = @($h | Where-Object { $_.role -eq 'user' -and ([string]$_.content) -match '【内部】' }).Count
    if ($n -gt 0) { Add-Bad ($f.Name + ' 里 ' + $n + ' 条【内部】提示词被当成对方的话') }
    $m = @($h | Where-Object { $_.role -eq 'user' -and ([string]$_.content) -match '^\s*(鱼图|我)[:：]' }).Count
    if ($m -gt 0) { Add-Bad ($f.Name + ' 里 ' + $m + ' 条她自己说的话被记成对方说的') }
  } catch { Add-Bad ($f.Name + ' 读不了') }
}

# 3) 情绪关系表只许有真人（图图 / 群里聊过的人），不许有测试号
$p = Join-Path $d 'emotion-state.json'
if (Test-Path $p) {
  try {
    $j = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($k in $j.bonds.PSObject.Properties.Name) {
      if ($k -match '测试|test|probe|金昌|#\d{6,}|^$') { Add-Bad ('emotion-state bonds 里有测试/机器号：' + $k) }
    }
  } catch { Add-Bad 'emotion-state.json 读不了' }
} else { Add-Bad '缺 emotion-state.json' }

# 4) 人物表里不许有测试号
$p = Join-Path $d 'people.json'
if (Test-Path $p) {
  try {
    $ppl = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($k in $ppl.PSObject.Properties.Name) {
      if ($k -match '测试|test-|probe|金昌') { Add-Bad ('people.json 里有测试人物：' + $k) }
    }
  } catch { Add-Bad 'people.json 读不了' }
} else { Add-Bad '缺 people.json' }

# 5) 记忆摘要里的事实层不许自相矛盾（只查最硬的两条）
$p = Join-Path $d 'memory-digest.md'
if (Test-Path $p) {
  $t = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
  if ($t -match '她叫蓝|名字.{0,4}蓝图') { Add-Bad 'memory-digest 里名字写错了' }
  $facts = Join-Path $d 'memory-facts.md'
  if ((Test-Path $facts) -and ($t -notmatch '不是原话')) { Add-Bad 'memory-digest 少了“这是摘要不是原话”的提醒' }
} else { Add-Bad '缺 memory-digest.md' }

# 6) 摘要里带引号的话必须能在原始记录里找到（默认只提示，不影响 check-all；-Strict 才算错）
$warn = @()
$corpusRaw = New-Object System.Collections.Generic.List[string]
foreach ($pat in @('brain-history-*.json', 'memory-archive.md', 'diary.txt', 'archive-*.jsonl', 'memory-facts.md')) {
  foreach ($f in @(Get-ChildItem $d -Filter $pat -File -ErrorAction SilentlyContinue)) {
    try { $corpusRaw.Add([System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)) } catch { }
  }
}
if ($corpusRaw.Count -gt 0) {
  $corpusNorm = ($corpusRaw -join "`n") -replace '[^\u4e00-\u9fa5A-Za-z0-9]', ''
  foreach ($f in @(Get-ChildItem $d -Filter 'rsum-*.md' -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '-\d{4}-\d{2}\.md$' })) {
    $lines = @([System.IO.File]::ReadAllLines($f.FullName, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('>') })
    foreach ($ln in $lines) {
      foreach ($q in @(Get-UntraceableQuotes $ln $corpusNorm)) {
        $warn += ($f.Name + ' 引号里的话在原始记录里找不到（可能是摘要编的，也可能原话已滚出窗口）：『' + $q + '』')
      }
    }
  }
  $warn = @($warn | Select-Object -Unique)
}
if ($Strict -and $warn.Count -gt 0) { foreach ($w in $warn) { Add-Bad $w }; $warn = @() }

# 7) 2026-11-06 四层设计 §6.4：多层矛盾 + 无源记忆（提示项，不影响 check-all）
$fP2 = Join-Path $d 'memory-facts.jsonl'
if (Test-Path $fP2) {
  $factLines = @([System.IO.File]::ReadAllLines($fP2, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() })
  $pos = @{}; $neg = @{}
  foreach ($fl in $factLines) {
    try { $o = $fl | ConvertFrom-Json } catch { continue }
    $tx = [string]$o.text
    # 无源：缺 src / prov，或 src 指向已不存在的文件
    if (-not $o.src -or (-not $o.prov -and -not $o.src)) {
      $warn += ('无源记忆（没有 src/prov，不能当自己记得的事来说）：' + $tx.Substring(0, [Math]::Min(30, $tx.Length)))
    } elseif ([string]$o.src -match '^(archive|daily|rsum|memory-)' -and -not (Get-ChildItem $d -Filter ($o.src + '*') -File -ErrorAction SilentlyContinue)) {
      $warn += ('无源记忆（src 指向的文件已不在）：' + $tx.Substring(0, [Math]::Min(30, $tx.Length)))
    }
    # 多层矛盾：同一 topic 下「X 是 Y」与「X 不是 Y」并存
    $tp = [string]$o.topic
    if ($tp) {
      $mPos = [regex]::Match($tx, '([\u4e00-\u9fa5]{2,8})是([^，。；]{2,20})')
      $mNeg = [regex]::Match($tx, '([\u4e00-\u9fa5]{2,8})不是([^，。；]{2,20})')
      if ($mPos.Success) { $k = $tp + '|' + $mPos.Groups[1].Value; $pos[$k] = $tx }
      if ($mNeg.Success) { $k = $tp + '|' + $mNeg.Groups[1].Value; $neg[$k] = $tx }
    }
  }
  foreach ($k in $pos.Keys) {
    if ($neg.ContainsKey($k)) {
      $warn += ('多层矛盾（同一 topic「' + $k + '」既说有又说没有）：' + $pos[$k] + ' ⚔ ' + $neg[$k])
    }
  }
}

if ($bad.Count -eq 0) {
  if ($warn.Count -gt 0) {
    Write-Host ('记忆卫生提示（' + $warn.Count + ' 条，不影响判定）：') -ForegroundColor DarkYellow
    foreach ($w in $warn) { Write-Host ('  - ' + $w) -ForegroundColor DarkYellow }
  }
  Write-Host '记忆卫生通过（摘要/历史/关系表/人物表都没有被污染）' -ForegroundColor Green
  exit 0
}
Write-Host ('记忆卫生有问题（' + $bad.Count + ' 项）：') -ForegroundColor Yellow
foreach ($b in $bad) { Write-Host ('  - ' + $b) -ForegroundColor Yellow }
exit 1
