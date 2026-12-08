param(
  [string]$Name = 'baseline',
  [switch]$Compare
)

# baseline-test.ps1 -- 行为基线：重构前后对比用
#
# 用法：
#   baseline-test.ps1                 记录当前行为到 baseline.json
#   baseline-test.ps1 -Compare        用当前行为对比 baseline.json，输出差异
#
# 坑（2026-10-24 修）：以前每个用例都直接删 brain-log.txt，把真实聊天日志全丢了。
# 现在改成：跑前把日志备份走、跑完把新内容合回去 —— 既隔离了每题的"直通动作"，
# 又一条历史都不丢。
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$brainP = Join-Path $d 'pet-brain.ps1'
$outP = Join-Path $d ($Name + '.json')
$logP = Join-Path $d 'brain-log.txt'
$keepP = Join-Path $d 'brain-log.keep'
$replyP = Join-Path $d 'last-reply.txt'
$inboxP = Join-Path $d 'inbox-baseline.txt'

$cases = @(
  @{ id = 'chat';      text = '在吗';                               owner = '1'; loose = $true },
  @{ id = 'name';      text = '你叫什么名字';                       owner = '1'; loose = $true },
  @{ id = 'date';      text = '今天几号';                           owner = '1'; loose = $true },
  @{ id = 'disk';      text = '帮我看看C盘';                        owner = '1'; loose = $true },
  @{ id = 'calc';      text = '帮我算 128*7';                       owner = '1'; loose = $true },
  @{ id = 'clean';     text = '清一下垃圾';                         owner = '1' },
  @{ id = 'recycle';   text = '把回收站倒了';                       owner = '1' },
  @{ id = 'free';      text = '去尘世自由发言20分钟，概率80%';      owner = '1'; must = @('自由发言') },
  @{ id = 'freestop';  text = '尘世别说了';                         owner = '1'; must = @('自由发言|不说了|关') },
  @{ id = 'mute';      text = '把尘世静音';                         owner = '1'; must = @('静音') },
  @{ id = 'unmute';    text = '尘世恢复说话';                       owner = '1'; must = @('恢复') },
  @{ id = 'noremind';  text = '提醒都关掉';                         owner = '1'; loose = $true },
  @{ id = 'guest';     text = '我是图图吗';                         owner = '0'; group = '1'; loose = $true }
)

function Run-One($c) {
  $prefix = if ($c.group -eq '1') { '【群1000000009 测试君】' } else { '【图图】' }
  [System.IO.File]::WriteAllText($inboxP, ($prefix + $c.text), (New-Object System.Text.UTF8Encoding($false)))
  Remove-Item $replyP -Force -ErrorAction SilentlyContinue

  # 备份走真实日志，让这一题从干净日志开始（跑完再合回去）
  $hadLog = Test-Path $logP
  if ($hadLog) {
    Copy-Item $logP $keepP -Force
    Remove-Item $logP -Force -ErrorAction SilentlyContinue
  }

  # 坑：以前非群用例走 'private'，会把图图的真实聊天历史覆盖掉（她就失忆）。改用独立会话。
  $chatKey = if ($c.group -eq '1') { 'g1000000009' } else { 'base-private' }
  $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $brainP -TextFile $inboxP -ChatKey $chatKey -Owner $c.owner -Tag baseline 2>&1

  # 先算"这一题的动作"（此时日志里只有本题内容），再把日志合回去
  $thisTxt = ''
  if (Test-Path $logP) { try { $thisTxt = [System.IO.File]::ReadAllText($logP, [System.Text.Encoding]::UTF8) } catch { } }
  $acts = @(($thisTxt -split "`r?`n") | Where-Object { $_ -match '直通' } | ForEach-Object { ($_ -replace '^\[[^\]]+\]\s*', '').Trim() })

  if ($hadLog) {
    try {
      if ($thisTxt) { [System.IO.File]::AppendAllText($keepP, $thisTxt, (New-Object System.Text.UTF8Encoding($false))) }
      Move-Item $keepP $logP -Force
    } catch { }
  }

  $reply = ''
  if (Test-Path $replyP) { $reply = (([System.IO.File]::ReadAllText($replyP, [System.Text.Encoding]::UTF8)) -replace '\s+', ' ').Trim() }
  return [pscustomobject]@{ id = $c.id; text = $c.text; reply = $reply; actions = $acts }
}
# 2026-10-27：基线用例会改真实状态（「提醒都关掉」会清 reminders.json、「静音/恢复说话」会改 group-mute.json），
# 跑之前先存一份，跑完原样恢复——否则我的自检会把图图真设的提醒清掉。
$guardNames = @('reminders.json', 'group-mute.json', 'group-free.json')
$guardDir = Join-Path $d ('state\baseline-guard-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $guardDir -Force | Out-Null
foreach ($gn in $guardNames) {
  $gp = Join-Path $d $gn
  if (Test-Path $gp) { Copy-Item $gp (Join-Path $guardDir $gn) -Force }
}
function Restore-Guard {
  foreach ($gn in $guardNames) {
    $gp = Join-Path $d $gn
    $bk = Join-Path $guardDir $gn
    if (Test-Path $bk) { Copy-Item $bk $gp -Force } else { Remove-Item $gp -Force -ErrorAction SilentlyContinue }
  }
  Remove-Item $guardDir -Recurse -Force -ErrorAction SilentlyContinue
}
# 万一中途抛异常，也要把真实状态恢复回去
trap { try { Restore-Guard } catch { }; Write-Host ('基线跑挂了：' + $_.Exception.Message); exit 1 }

Write-Host ('跑 ' + $cases.Count + ' 条基线用例…')
$results = @()
foreach ($c in $cases) {
  $r = Run-One $c
  Write-Host ('  [' + $c.id + '] ' + $r.reply.Substring(0, [Math]::Min(40, $r.reply.Length)))
  $results += $r
}
Remove-Item $inboxP -Force -ErrorAction SilentlyContinue

if (-not $Compare) {
  $results | ConvertTo-Json -Depth 5 | Set-Content $outP -Encoding UTF8
  Write-Host ('已保存基线: ' + $outP)
  exit 0
}

# 对比模式
if (-not (Test-Path $outP)) { Write-Host '没有基线文件，先不带 -Compare 跑一次'; exit 1 }
$rawBase = Get-Content $outP -Raw -Encoding UTF8 | ConvertFrom-Json
$base = @()
if ($rawBase -is [array]) { $base = $rawBase } elseif ($rawBase) { $base = @($rawBase) }
$diff = 0
foreach ($b in $base) {
  $now = $results | Where-Object { $_.id -eq $b.id }
  if (-not $now) { Write-Host ('缺少用例: ' + $b.id); $diff++; continue }
  # loose 用例（闲聊/工具/模型措辞不定）：只要求"跑过且有回复"，不比对动作文本
  if ($b.loose) {
    if (-not ([string]$now.reply).Trim()) { Write-Host ('没回复 [' + $b.id + ']'); $diff++ }
    continue
  }
  # 群规则类用例：动作文案会随 group-mode 文案调整，只查"语义关键词在不在"，不逐字比
  $meta = $cases | Where-Object { $_.id -eq $b.id } | Select-Object -First 1
  if ($meta -and $meta.must) {
    $allNow = ((@($now.actions) + @($now.reply)) -join ' ')
    foreach ($m in @($meta.must)) {
      if ($allNow -notmatch $m) { Write-Host ('语义不符 [' + $b.id + '] 缺「' + $m + '」: ' + $allNow); $diff++ }
    }
    continue
  }
  $a1 = @($b.actions) | Where-Object { $_ } | ForEach-Object { (([string]$_).Trim() -replace '-?\d+(\.\d+)?', '#') }
  $a2 = @($now.actions) | Where-Object { $_ } | ForEach-Object { (([string]$_).Trim() -replace '-?\d+(\.\d+)?', '#') }
  if ($a1.Count -ne $a2.Count) {
    Write-Host ('动作数变了 [' + $b.id + ']: ' + $a1.Count + ' -> ' + $a2.Count)
    $diff++
  } elseif (($a1 -join '|') -ne ($a2 -join '|')) {
    Write-Host ('动作内容变了 [' + $b.id + ']')
    Write-Host ('  旧: ' + ($a1 -join ' | '))
    Write-Host ('  新: ' + ($a2 -join ' | '))
    $diff++
  }
}
# 恢复真实状态（见开头守卫的说明）
Restore-Guard

if ($diff -eq 0) { Write-Host '行为一致（动作层面完全相同）' }
else { Write-Host ('有 ' + $diff + ' 处差异，需人工确认'); exit 1 }
