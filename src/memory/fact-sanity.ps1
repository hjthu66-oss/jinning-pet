<#
  fact-sanity.ps1 —— 记忆依据与时间细节核对（2026-12-02 图图定稿：五档证据处理）
  原则：
    1) 时间有疑问只降时间精度，不否定事件；
    2) 检索不到不等于没发生过；
    3) 没问题的句子一律不动（宁可少改，不乱改）；
    4) 所有改写写审计日志，不进记忆索引。
  时间类型分开记：utterance_ts（他说这句话的时间） / event_ts（事情发生时间，未知就不编） / referenced_time（原话里明确提到的时间）。
#>

$script:SAN_FACT = Join-Path $PSScriptRoot 'state'
$script:SAN_LOG = Join-Path $script:SAN_FACT 'sanitize-changelog.jsonl'

# 指示性时间（相对"现在"，不需要历史依据）
$script:TIME_DEICTIC = '^(今天|今晚|今早|今天早上|今天下午|今天上午|今天中午|刚才|刚刚|这会儿|这时候|这个点|现在|待会儿|一会儿|明天|后天|大后天)'
# 需要依据的时间锚点
$script:TIME_ANCHOR = '(一晚上|一整晚|整晚|一整天|一天到晚|这几天|这两天|这阵子|这周|昨晚|昨天晚上|昨天|前天|大前天|那天晚上|那天|那次|上上次|上次|上周[一二三四五六日天]?|这周[一二三四五六日天]|上上周|周[一二三四五六日天]|上个月|[0-9]{1,2}月[0-9]{1,2}[日号]|[0-9]{1,2}月[0-9]{1,2}号|去年[0-9]{1,2}月|去年|今年[0-9]{1,2}月|凌晨[0-9]{1,2}点|[0-9]{1,2}点钟|半夜[0-9]{1,2}点)'
# 记忆断言（说她"记得"某事）
$script:MEM_ASSERT = '(我记得|我记着|你跟我说过|你跟我说过吧|你说过|上次你说|你之前说|你答应过|我们说好|咱们说好|你讲过)'

$script:AGG_TIME = '(一晚上|一整晚|整晚|一整天|一天到晚|这几天|这两天|这周|这阵子)'

function Get-SanEvidence {
  param([string]$Query, [int]$K = 6)
  $out = @()
  if (-not $Query) { return $out }
  try {
    $q = [uri]::EscapeDataString($Query)
    $r = Invoke-RestMethod -Uri ("http://127.0.0.1:8090/search?q=$q&k=$K") -TimeoutSec 3
    foreach ($row in @($r)) {
      if (-not $row) { continue }
      $out += [pscustomobject]@{
        text  = [string]$row.text
        score = [double]$row.score
        ts    = [double]$row.ts
        src   = [string]$row.src
        role  = [string]$row.role
      }
    }
  } catch { }
  return $out
}

function Get-SanCore([string]$s) {
  # 去标点、取 2 字切片，用于判断"这句话的内容在证据里有没有出现过"
  $t = ($s -replace '[^\u4e00-\u9fa5A-Za-z0-9]', '')
  $set = @{}
  for ($i = 0; $i -lt $t.Length - 1; $i++) { $set[$t.Substring($i, 2)] = $true }
  return $set
}

function Test-SanOverlap {
  param([string]$Sentence, [object[]]$Ev)
  $mine = Get-SanCore $Sentence
  if ($mine.Count -eq 0) { return $true }
  foreach ($e in $Ev) {
    $theirs = Get-SanCore ([string]$e.text)
    $hit = 0
    foreach ($k in $mine.Keys) { if ($theirs.ContainsKey($k)) { $hit++ } }
    if ($hit -ge 2) { return $true }
  }
  return $false
}

function Test-TimeSupported {
  param([string]$Token, [object[]]$Ev, [string]$UserText)
  if ($Token -match $script:TIME_DEICTIC) { return $true }
  if ($UserText -and ($UserText -like "*$Token*")) { return $true }
  foreach ($e in $Ev) { if (([string]$e.text) -like "*$Token*") { return $true } }
  # 用"他说话的时间"推断：只有 昨天/昨晚/前天 这类能被 ts 直接验证的才算有据
  $now = [DateTimeOffset]::Now.ToUnixTimeSeconds()
  $day = 86400.0
  foreach ($e in $Ev) {
    if (-not $e.ts) { continue }
    $age = ($now - $e.ts) / $day
    if ($Token -match '^(昨天|昨天晚上|昨晚)$' -and $age -ge 0.2 -and $age -le 2.0) { return $true }
    if ($Token -match '^前天$' -and $age -ge 1.0 -and $age -le 3.5) { return $true }
  }
  return $false
}

function Write-SanitizeLog {
  param([string]$Original, [string]$Modified, [string]$Rule, [string]$Class, [object[]]$Refs, [string]$UserText,
        [string]$ReferencedTime = '', [string]$EventTs = '')
  try {
    if (-not (Test-Path $script:SAN_FACT)) { New-Item -ItemType Directory -Path $script:SAN_FACT -Force | Out-Null }
    $entry = [pscustomobject]@{
      ts              = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
      decision_class  = $Class
      rule            = $Rule
      original        = $Original
      modified        = $Modified
      user_text       = $UserText
      evidence_refs   = @($Refs)
      utterance_ts    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
      event_ts        = $EventTs
      referenced_time = $ReferencedTime
    }
    $json = ($entry | ConvertTo-Json -Compress -Depth 5)
    $mtx = New-Object System.Threading.Mutex($false, 'Global\dshpet-factsanity-log')
    $got = $false
    try {
      $got = $mtx.WaitOne(2000)
      # 轮转：>2MB 就换文件，保留 3 份
      $doRotate = ((Test-Path $script:SAN_LOG) -and ((Get-Item $script:SAN_LOG).Length -gt 2MB))
      if ($doRotate) {
        for ($i = 3; $i -ge 1; $i--) {
          $a = "$script:SAN_LOG.$i"; $b = "$script:SAN_LOG.$($i + 1)"
          if (Test-Path $a) { Move-Item $a $b -Force }
        }
        Move-Item $script:SAN_LOG "$script:SAN_LOG.1" -Force
      }
      [System.IO.File]::AppendAllText($script:SAN_LOG, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))

      # 保留期：90 天（按大小轮转时顺带清理，不频繁 IO）
      if ($doRotate) {
        $cut = (Get-Date).AddDays(-90).ToString('yyyy-MM-dd')
        $keep = @()
        foreach ($ln in [System.IO.File]::ReadAllLines($script:SAN_LOG, [System.Text.Encoding]::UTF8)) {
          if (-not $ln.Trim()) { continue }
          try {
            $o = $ln | ConvertFrom-Json
            if ([string]$o.ts -ge $cut) { $keep += $ln }
          } catch { $keep += $ln }
        }
        if ($keep.Count -ne ([System.IO.File]::ReadAllLines($script:SAN_LOG, [System.Text.Encoding]::UTF8)).Count) {
          [System.IO.File]::WriteAllLines($script:SAN_LOG, $keep, (New-Object System.Text.UTF8Encoding($false)))
        }
        # ACL：只给当前用户（去掉继承），失败就算了
        try {
          $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
          & icacls $script:SAN_LOG /inheritance:r /grant:r ("`"$me`":F") | Out-Null
        } catch { }
      }
    } finally {
      if ($got) { $mtx.ReleaseMutex() }
      $mtx.Dispose()
    }
  } catch { }
}

# 2026-12-02 数量核对（COUNT-VERIFY-20261202）：她编"四五张/好几趟"时用证据里的真实条数纠正
function ConvertTo-SanNumber([string]$t) {
  if (-not $t) { return -1 }
  if ($t -match '^[0-9]+$') { return [int]$t }
  $map = @{ '零'=0;'一'=1;'二'=2;'两'=2;'三'=3;'四'=4;'五'=5;'六'=6;'七'=7;'八'=8;'九'=9;'十'=10 }
  if ($t.Length -eq 1) { if ($map.ContainsKey($t)) { return [int]$map[$t] } else { return -1 } }
  if ($t.Length -eq 2 -and $t[1] -eq '十') { $a = $map[[string]$t[0]]; if ($null -ne $a) { return [int]$a * 10 } }
  if ($t.Length -eq 2) { $a = $map[[string]$t[0]]; $b = $map[[string]$t[1]]; if (($null -ne $a) -and ($null -ne $b)) { return [int]$a + [int]$b } }
  return -1
}

function Invoke-FactSanity {
  param([string]$Reply, [string]$UserText, [object[]]$Evidence)
  $res = [pscustomobject]@{ text = $Reply; changed = $false; decisions = @(); referenced_times = @(); event_ts = '' }
  if (-not $Reply -or $Reply -eq '@@SILENT@@') { return $res }
  $ev = @($Evidence)
  $res.referenced_times = @([regex]::Matches([string]$Reply, $script:TIME_ANCHOR) | ForEach-Object { $_.Value } | Select-Object -Unique)
  foreach ($e2 in $ev) {
    $dm = [regex]::Match([string]$e2.text, '([0-9]{4})[-/年]([0-9]{1,2})[-/月]([0-9]{1,2})')
    if ($dm.Success) { $res.event_ts = $dm.Value; break }
  }
  $done = New-Object System.Collections.Generic.List[object]

  # 按句切分，保留标点
  $parts = [regex]::Split($Reply, '(?<=[。！？!?\n])')
  $outParts = @()
  foreach ($p in $parts) {
    if (-not $p) { continue }
    $s = $p
    $changedThis = $false
    $cls = ''
    $rule = ''

    # ---- 第 5 档：记忆断言但完全没有依据 ----
    if (($s -match $script:MEM_ASSERT) -and (-not (Test-SanOverlap -Sentence $s -Ev $ev))) {
      $s = '这条我这儿没找到记录，你再提一句，我记着。'
      $changedThis = $true; $cls = 'tier5_no_evidence'; $rule = 'memory_assertion_without_evidence'
    } else {
      # ---- 第 2 档：时间锚点没有依据 → 只删时间，不删事件 ----
      # 只对'关于别人（你/图图）的旧事'或'明确记忆断言'做时间核对；她讲自己当下的小事不动，免得像审档机器人
      $aboutOther = ($s -match '(你|图图|他)') -or (($Reply -match '(你|图图|他|我)') -and ($s -match '(净|老是|总是|一直|又|还|天天|每次)')) -or (($s -match $script:AGG_TIME) -and (($Reply -match '(你|图图|他)') -or ($UserText -match '(我|你)')))
      $m = if ($aboutOther -or ($s -match $script:MEM_ASSERT)) { [regex]::Matches($s, $script:TIME_ANCHOR) } else { @() }
      foreach ($mm in $m) {
        $tok = $mm.Value
        if ($tok -match $script:AGG_TIME) {
          $cnt = 0
          foreach ($e3 in $ev) {
            $tsv = [string]$e3.ts
            $dt = [datetime]::MinValue
            if ([datetime]::TryParse($tsv, [ref]$dt)) {
              if (($dt -le [datetime]::Now) -and (($dt) -ge ([datetime]::Now.AddHours(-12)))) { $cnt++ }
            }
          }
          if ($cnt -lt 3) {
            $s = $s.Replace($tok, '刚才')
            $changedThis = $true; $cls = 'tier2_time_unsupported'; $rule = ('soften_aggregate:' + $tok)
          }
        } elseif (-not (Test-TimeSupported -Token $tok -Ev $ev -UserText $UserText)) {
          $before = $s
          $s = $s.Replace($tok, '')
          # 清掉因删除时间留下的碎屑：句子开头的"的/，"，连续标点
          $s = $s -replace '^[的，,、\s]+', ''
          $s = $s -replace '^(上午|下午|晚上|凌晨|中午|早上|夜里|半夜)?\s*的\s*', ''
          $s = $s -replace '(上午|下午|晚上|凌晨|中午|早上|夜里|半夜)$', ''
          $s = $s -replace '([，,、])\1+', '$1'
          $s = $s -replace '，\s*。', '。'
          if ($s -ne $before) { $changedThis = $true; $cls = 'tier2_time_unsupported'; $rule = ('drop_time_token:' + $tok) }
        }
      }
      # ---- 第 4 档：证据里有明确更正「不是 X，是 Y」→ 换成 Y ----
      foreach ($e in $ev) {
        $cm = [regex]::Match([string]$e.text, '不是(.{1,8}?)[，, ]?是([^，,。！？\s]{1,8})')
        if ($cm.Success) {
          $wrong = $cm.Groups[1].Value.Trim()
          $right = $cm.Groups[2].Value.Trim()
          $right = ($right -split '的')[0].Trim() -replace '(去|在|说|是|到|回)$', ''
          if ($wrong -and $right -and $right.Length -le 5 -and $s.Contains($wrong) -and -not $s.Contains($right)) {
            $s = $s.Replace($wrong, $right)
            $changedThis = $true; $cls = 'tier4_corrected'; $rule = 'apply_user_correction'
          }
        }
      }
    }

    if ($changedThis -and $s.Trim() -and $s.Trim() -ne '。') {
      $outParts += $s
      $done.Add([pscustomobject]@{ class = $cls; rule = $rule; before = $p; after = $s })
    } elseif ($changedThis) {
      $done.Add([pscustomobject]@{ class = $cls; rule = $rule; before = $p; after = '' })
    } else {
      $outParts += $p
    }
  }

  $newText = ($outParts -join '').Trim()
  if (-not $newText) { $newText = $Reply }

  # ---- 数量核对（只看图片/表情包；证据条数说了算）----
  try {
    $imgCnt = 0
    foreach ($e4 in $ev) { if (([string]$e4.text) -match '(表情包|图片|一张图|画面：|发了个图)') { $imgCnt++ } }
    $cnN = @{ 1 = '一'; 2 = '两'; 3 = '三'; 4 = '四'; 5 = '五'; 6 = '六'; 7 = '七'; 8 = '八'; 9 = '九'; 10 = '十' }
    $fixImg = '一两张'
    if ($imgCnt -ge 1) { $fixImg = [string]$cnN[$imgCnt] + '张'; if (-not $cnN.ContainsKey($imgCnt)) { $fixImg = [string]$imgCnt + '张' } }
    foreach ($cm2 in [regex]::Matches($newText, '([0-9]+|[一二两三四五六七八九十]{1,2})\s*张')) {
      $claimed = ConvertTo-SanNumber $cm2.Groups[1].Value
      if (($claimed -gt 0) -and ($claimed -gt $imgCnt)) {
        $old = $cm2.Value
        if ($newText.Contains($old)) {
          $newText = $newText.Replace($old, $fixImg)
          $done.Add([pscustomobject]@{ class = 'tier6_count_mismatch'; rule = ('count_images:' + $claimed + '->' + $imgCnt); before = $old; after = $fixImg })
        }
      }
    }
    if ($imgCnt -lt 3) {
      foreach ($sc in [regex]::Matches($newText, '好几\s*([张趟回次遍])')) {
        $unit = $sc.Groups[1].Value
        $fix2 = '两' + $unit
        if ($imgCnt -ge 1) { if ($cnN.ContainsKey($imgCnt)) { $fix2 = [string]$cnN[$imgCnt] + $unit } else { $fix2 = [string]$imgCnt + $unit } }
        $old2 = $sc.Value
        if ($newText.Contains($old2)) {
          $newText = $newText.Replace($old2, $fix2)
          $done.Add([pscustomobject]@{ class = 'tier6_count_mismatch'; rule = 'soften_several'; before = $old2; after = $fix2 })
        }
      }
    }
  } catch { }

  $res.text = $newText
  $res.changed = ($newText -ne $Reply)
  $res.decisions = $done.ToArray()
  return $res
}

function Test-FactSanity {
  $fake = @(
    [pscustomobject]@{ text = '周三去了鱼缸岛，见到了小肥鱼'; score = 1.2; ts = 0; src = 'private'; role = 'user' },
    [pscustomobject]@{ text = '不是周三，是周四去的鱼缸岛'; score = 1.1; ts = 0; src = 'private'; role = 'user' }
  )
  $cases = @(
    @{ name = '1 明确日期+事件'; reply = '你周四说要去鱼缸岛。'; ev = $fake; expectSame = $true },
    @{ name = '2 事件明确日期缺失'; reply = '你上周三晚上说鱼缸岛的水特别清。'; ev = @([pscustomobject]@{ text = '鱼缸岛的水特别清'; score = 0.9; ts = 0; src = 'x'; role = 'user' }); expectSame = $false; mustKeep = '鱼缸岛' },
    @{ name = '3 部分有依据'; reply = '你昨天凌晨三点在鱼缸岛钓了一条大鱼。'; ev = @([pscustomobject]@{ text = '鱼缸岛钓鱼'; score = 0.8; ts = 0; src = 'x'; role = 'user' }); expectSame = $false; mustKeep = '鱼缸岛' },
    @{ name = '4 用户明确更正'; reply = '你周三去的鱼缸岛。'; ev = $fake; expectSame = $false; mustContain = '周四' },
    @{ name = '5 两条记录矛盾'; reply = '你那天说你周三去。'; ev = $fake; expectSame = $false },
    @{ name = '6 检索无结果'; reply = '你跟我说过你要把鲸鱼岛搬回家。'; ev = @(); expectSame = $false; mustContain = '没找到记录' },
    @{ name = '7 原文完全正确'; reply = '行，我知道了。'; ev = @(); expectSame = $true }
  )
  $rows = @()
  foreach ($c in $cases) {
    $r = Invoke-FactSanity -Reply $c.reply -UserText '' -Evidence $c.ev
    $ok = $true
    if ($c.expectSame) { $ok = (-not $r.changed) }
    else { $ok = $r.changed }
    if ($c.mustKeep -and -not ($r.text -like "*$($c.mustKeep)*")) { $ok = $false }
    if ($c.mustContain -and -not ($r.text -like "*$($c.mustContain)*")) { $ok = $false }
    $rows += [pscustomobject]@{ 场景 = $c.name; 通过 = $ok; 改后 = $r.text }
  }
  return $rows
}
