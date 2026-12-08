# state-lib.ps1 -- 状态读写 + 能动性决策（阶段 1，2026-10-26）
#
# 规矩（docs/任务表.md 阶段 1）：
#   T1.1 原子写、坏文件自动重置
#   T1.2 决策：回 / 不回 / 晚点回，概率由心情 + 间隔决定
#   T1.3 连续 3 次不回必须回；pet-brain 提供 -NoAgency 开关
#
# 文件：state/agency.json（计数）、state/agency.log（日志）

$script:StateDir = Join-Path $PSScriptRoot 'state'

function State-EnsureDir {
  if (-not (Test-Path $script:StateDir)) { New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null }
}

function State-Read($Name, $Default) {
  State-EnsureDir
  $p = Join-Path $script:StateDir ($Name + '.json')
  if (-not (Test-Path $p)) { return $Default }
  try {
    $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'empty' }
    $obj = $raw | ConvertFrom-Json
    if ($null -eq $obj) { throw 'null' }
    return $obj
  } catch {
    try { Copy-Item $p ($p + '.bad-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force } catch { }
    return $Default
  }
}

function State-Write($Name, $Obj) {
  State-EnsureDir
  $p = Join-Path $script:StateDir ($Name + '.json')
  # 新文件带 schema_version（docs/规范.md T0.1）
  try {
    if ($Obj -is [hashtable]) { if (-not $Obj.ContainsKey('schema_version')) { $Obj['schema_version'] = 1 } }
    elseif ($null -ne $Obj) { if (-not ($Obj.PSObject.Properties.Name -contains 'schema_version')) { $Obj | Add-Member -NotePropertyName schema_version -NotePropertyValue 1 -Force } }
  } catch { }
  $tmp = $p + '.tmp'
  [System.IO.File]::WriteAllText($tmp, ($Obj | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
  Move-Item $tmp $p -Force
}

function Agency-Log([string]$Line) {
  try {
    $logP = Join-Path $PSScriptRoot 'agency.log'
    [System.IO.File]::AppendAllText($logP, ('[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $Line + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

function Agency-Get {
  $def = @{ silentStreak = 0; totalReply = 0; totalSkip = 0; totalDelay = 0; lastAct = '' }
  $st = State-Read 'agency' $null
  if ($null -eq $st) { return $def }
  foreach ($k in @('silentStreak', 'totalReply', 'totalSkip', 'totalDelay')) {
    $v = $null
    try { $v = $st.$k } catch { }
    if ($null -ne $v) { $def[$k] = [int]$v }
  }
  return $def
}

function Agency-Mood {
  # 心情来自 emotion-state.json（-1..1）；读不到就当 0
  $m = 0.0
  try {
    $p = Join-Path $PSScriptRoot 'emotion-state.json'
    if (Test-Path $p) {
      $j = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      if ($null -ne $j.valence) { $m = [double]$j.valence } elseif ($null -ne $j.mood) { $m = [double]$j.mood }
    }
  } catch { }
  return $m
}

function Agency-GapSec {
  $gap = 999999.0
  try {
    foreach ($f in @('state\last-reply-ts.txt', 'douyin-last-reply-ts.txt')) {
      $p = Join-Path $PSScriptRoot $f
      if (-not (Test-Path $p)) { continue }
      $raw = ([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)).Trim()
      $ts = 0.0
      if ([double]::TryParse($raw, [ref]$ts) -and $ts -gt 0) {
        $secs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() / 1000.0 - $ts
        if ($secs -ge 0 -and $secs -lt $gap) { $gap = $secs }
      }
    }
  } catch { }
  return $gap
}

# 决策：返回 @{ act = 'reply' | 'skip' | 'delay'; delaySec; reason; gapSec }
function Agency-Decide([string]$ChatKey, [string]$Text) {
  $st = Agency-Get
  $mood = Agency-Mood
  $gap = Agency-GapSec
  $isQuestion = ([string]$Text -match '[?？]|吗|是不是|多少|怎么|为什么|在哪|要不要')

  # 测试用强制开关（YUTU_AGENCY_FORCE=skip|delay|reply），平时不设
  $force = [string]$env:YUTU_AGENCY_FORCE
  if ($force -in @('skip', 'delay', 'reply')) {
    if ($force -eq 'delay') { return @{ act = 'delay'; delaySec = 5; reason = '测试强制 delay'; gapSec = $gap } }
    return @{ act = $force; delaySec = 0; reason = '测试强制 ' + $force; gapSec = $gap }
  }

  # 连续 3 次不回：这一次必须回
  if ($st.silentStreak -ge 2) {
    return @{ act = 'reply'; delaySec = 0; reason = ('连续 ' + ($st.silentStreak + 1) + ' 次没理，这次必须回'); gapSec = $gap }
  }

  $pSkip = 0.02
  $pDelay = 0.06
  if ($mood -le -0.7) { $pSkip = 0.20; $pDelay = 0.15 }
  elseif ($mood -le -0.5) { $pSkip = 0.14; $pDelay = 0.12 }
  elseif ($mood -lt 0) { $pSkip = 0.06; $pDelay = 0.08 }
  elseif ($mood -ge 0.6) { $pSkip = 0.01; $pDelay = 0.03 }

  # 问句、正事基本不回丢
  if ($isQuestion) { $pSkip = $pSkip / 4; $pDelay = 0.02 }
  # 刚说过话（<15 秒）更像人在连发，别玩延迟
  if ($gap -lt 15) { $pDelay = 0.01 }

  $r = Get-Random -Minimum 0 -Maximum 1000
  $act = 'reply'
  $why = '默认回'
  $delaySec = 0
  if ($r -lt [int]($pSkip * 1000)) { $act = 'skip'; $why = ('不想理（心情 ' + [Math]::Round($mood, 2) + '）') }
  elseif ($r -lt [int](($pSkip + $pDelay) * 1000)) {
    $act = 'delay'
    $delaySec = Get-Random -Minimum 4 -Maximum 11
    $why = ('晚点回（心情 ' + [Math]::Round($mood, 2) + '）')
  }

  # 2026-10-31 内核 v2 阶段 2：影子决策（decide.ps1，只记 state\decide-shadow.jsonl，不改行为）
  try {
    $dsh = Decide-Chat -ChatKey $ChatKey -Text $Text
    Write-DecideShadow -Scene 'chat' -Old $act -New $dsh -ChatKey $ChatKey
  } catch { }

  return @{ act = $act; delaySec = $delaySec; reason = $why; gapSec = $gap }
}

function Agency-Record([string]$Act, [string]$Reason = '') {
  $st = Agency-Get
  if ($Act -eq 'skip') { $st.silentStreak = [int]$st.silentStreak + 1; $st.totalSkip = [int]$st.totalSkip + 1 }
  elseif ($Act -eq 'delay') { $st.silentStreak = 0; $st.totalDelay = [int]$st.totalDelay + 1 }
  else { $st.silentStreak = 0; $st.totalReply = [int]$st.totalReply + 1 }
  $st['lastAct'] = $Act
  try { State-Write 'agency' $st } catch { }
  Agency-Log ('决定：' + $Act + '（' + $Reason + '）| 连续没理 ' + $st.silentStreak + ' 次 | 累计 回 ' + $st.totalReply + ' / 不回 ' + $st.totalSkip + ' / 晚回 ' + $st.totalDelay)
}

# 2026-10-31 内核 v2 阶段 2：影子决策入口（decide.ps1 只有纯函数，不写状态）
try { . (Join-Path $PSScriptRoot 'decide.ps1') } catch { }
