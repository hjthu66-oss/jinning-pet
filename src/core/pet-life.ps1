param(
  # show her inner state and stop
  [switch]$Status,
  # decide what she would do, but do not do it
  [switch]$DryRun,
  # force one activity by name (talk / play / rest / perform / none)
  [string]$Force
)

# pet-life.ps1 -- an independent life loop for the desktop pet.
#
# She keeps a small internal state (energy / mood / boredom / affinity), notices
# when 图图 talked to her, and decides for herself what to do next: nap, talk,
# play with one of the 100+ activity clips, or once in a while carry something
# to the Recycle Bin. Run it every 10 minutes from a scheduled task.
$ErrorActionPreference = 'Stop'

$toolDir  = $PSScriptRoot
$stateP   = Join-Path $toolDir 'life-state.json'
$logP     = Join-Path $toolDir 'life-log.txt'
$memPath  = Join-Path $env:USERPROFILE '.dsh\dsh-pet\memory.json'
$petBase  = 'http://127.0.0.1:19387/dsh-pet-7340'
$webm     = '$env:USERPROFILE\.dsh\profiles\desktop\node_modules\dsh-pet\assets\webm'

function Add-ProactiveLog([string]$txt) {
  # 2026-11-05：主动说过的话必须落账，否则 free-will 的防重复永远是空的
  try {
    if (-not $txt) { return }
    $lp = Join-Path $PSScriptRoot 'proactive-log.txt'
    $line = '[' + (Get-Date -Format 'MM-dd HH:mm') + '] ' + $txt
    $prefix = ''
    if (Test-Path $lp) {
      $fi = New-Object System.IO.FileInfo($lp)
      if ($fi.Length -gt 0) {
        $fs = [System.IO.File]::OpenRead($lp)
        try { $fs.Seek(-1, [System.IO.SeekOrigin]::End) | Out-Null; $last = $fs.ReadByte() } finally { $fs.Close() }
        if ($last -ne 10) { $prefix = "`n" }
      }
    }
    [System.IO.File]::AppendAllText($lp, $prefix + $line + "`n", (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

function Read-Utf8([string]$p) { [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) }
function Write-Utf8([string]$p, [string]$t) { [System.IO.File]::WriteAllText($p, $t, (New-Object System.Text.UTF8Encoding($false))) }
function Clamp([double]$v, [double]$lo = 0, [double]$hi = 100) { [math]::Max($lo, [math]::Min($hi, $v)) }

function Say([string]$m) {
  $line = "[{0}] {1}" -f (Get-Date -Format 'MM-dd HH:mm'), $m
  Add-Content -Path $logP -Value $line -Encoding UTF8
  Write-Host $line
}

function Post([string]$path, [string]$json) {
  try {
    $wc = New-Object System.Net.WebClient
    $wc.Proxy = $null
    $wc.Headers.Add('Content-Type', 'application/json; charset=utf-8')
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $wc.UploadData(($petBase + $path), 'POST', $bytes) | Out-Null
    return $true
  } catch { return $false }
}

# --- state ---------------------------------------------------------------
$now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$st = $null
if (Test-Path $stateP) {
  try { $st = Read-Utf8 $stateP | ConvertFrom-Json } catch { $st = $null }
}
if ($null -eq $st) {
  $st = [pscustomobject]@{
    born = $now; energy = 72; mood = 66; boredom = 30; affinity = 12
    lastTickTs = $now; lastUserTs = 0; lastPerformTs = 0; lastActionTs = 0
    lastAction = ''; lastPostTs = 0; sulking = $false; sulkRounds = 0; sulkSince = 0
    counts = [pscustomobject]@{ talk = 0; play = 0; rest = 0; perform = 0; idle = 0; sulk = 0 }
  }
}

if ($null -eq $st.PSObject.Properties['lastPostTs']) { $st | Add-Member -NotePropertyName lastPostTs -NotePropertyValue 0 }
if ($null -eq $st.PSObject.Properties['sulking'])    { $st | Add-Member -NotePropertyName sulking -NotePropertyValue $false }
if ($null -eq $st.PSObject.Properties['sulkRounds']) { $st | Add-Member -NotePropertyName sulkRounds -NotePropertyValue 0 }
if ($null -eq $st.PSObject.Properties['sulkSince'])  { $st | Add-Member -NotePropertyName sulkSince -NotePropertyValue 0 }
if ($null -eq $st.counts.PSObject.Properties['sulk']) { $st.counts | Add-Member -NotePropertyName sulk -NotePropertyValue 0 }

$hour = (Get-Date).Hour
$minSinceTick = [math]::Max(0, ($now - [double]$st.lastTickTs) / 60000)

# --- did 图图 talk to her since the last tick? ---------------------------
$lastUser = [double]$st.lastUserTs

# 2026-12-06 23:52 图图批准（F8）：主来源改成「桥接到主人私聊时写的时间戳」。
#   旧的 ~/.dsh/dsh-pet/memory.json 在这台机器上根本不存在 → talkedTo 从 10-29 起恒 false。
$__loP = Join-Path $PSScriptRoot 'state\last-owner-msg.txt'
if (Test-Path -LiteralPath $__loP) {
  try {
    $__loTs = [double](([System.IO.File]::ReadAllText($__loP, [System.Text.Encoding]::UTF8)).Trim())
    if ($__loTs -gt $lastUser) { $lastUser = $__loTs }
  } catch { }
}
if (Test-Path $memPath) {
  Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
  for ($i = 1; $i -le 4; $i++) {
    try {
      $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
      $ser.MaxJsonLength = 50000000
      $obj = $ser.DeserializeObject((Read-Utf8 $memPath))
      $msgs = @($obj['main']['main']['messages'])
      foreach ($m in $msgs) {
        if ($m['role'] -eq 'user') {
          $ts = [double]$m['ts']
          if ($ts -gt $lastUser) { $lastUser = $ts }
        }
      }
      break
    } catch { Start-Sleep -Milliseconds 300 }
  }
}

$talkedTo = ($lastUser -gt [double]$st.lastUserTs)
if ($talkedTo) {
  $st.affinity = Clamp ([double]$st.affinity + 4)
  $st.mood     = Clamp ([double]$st.mood + 12)
  $st.boredom  = Clamp ([double]$st.boredom - 20)
  # while she is sulking, coming to talk to her counts as 哄 -- it lifts her faster
  if ($st.sulking) { $st.mood = Clamp ([double]$st.mood + 15) }
  # 2026-12-06 23:5x：原来这里打印的 mood 其实马上会被下面按 needs 重算覆盖，打出来是假数，改成只报好感。
  Say ("图图刚才跟我说话了（好感 {0:N0}）" -f $st.affinity)
  if ($st.sulking -and [double]$st.mood -ge 45) {
    $st.sulking = $false; $st.sulkRounds = 0
    Say '被我哄好了，不闹脾气了'
    Post '/anim' (@{ name = '点击回应-开心跃动' } | ConvertTo-Json -Compress) | Out-Null
  }
}
$st.lastUserTs = $lastUser

# --- drift over time -----------------------------------------------------
$awake = ($hour -ge 7 -and $hour -lt 23)
$st.boredom = Clamp ([double]$st.boredom + $minSinceTick * 1.15)
if ($awake) { $st.energy = Clamp ([double]$st.energy - [math]::Min($minSinceTick, 90) * 0.12) }
else        { $st.energy = Clamp ([double]$st.energy + [math]::Min($minSinceTick, 240) * 0.7) }
# no attention for hours on end makes her mood slip a little
# 2026-12-06 图图批准（F2）：睡觉（23~7）和刚醒（7~8 点）不掉 mood；闹脾气时减速一半。
#   以前 24 小时都在掉：醒着 16 小时 -115、睡着 7 小时 -50，一晚上负 165。
$__moodRate = 0.12
if (-not $awake) { $__moodRate = 0.0 }
elseif ($hour -lt 8) { $__moodRate = 0.0 }
if ($st.sulking) { $__moodRate = $__moodRate * 0.5 }
if (-not $talkedTo -and $minSinceTick -gt 0 -and $__moodRate -gt 0) {
  $st.mood = Clamp ([double]$st.mood - $minSinceTick * $__moodRate)
}

# --- 脾气 --------------------------------------------------------------
if (-not $st.sulking -and [double]$st.mood -lt 28 -and [double]$st.affinity -gt 5) {
  $st.sulking = $true; $st.sulkSince = $now; $st.sulkRounds = 0
  Say '心情掉到底了，开始闹脾气'
}
if ($st.sulking -and [double]$st.mood -ge 50) {
  $st.sulking = $false; $st.sulkRounds = 0
  Say '心情回来了，不闹了'
}

if ($Status) {
  $fm = if ($st.affinity -gt 60) { '黏你黏得厉害' } elseif ($st.affinity -gt 30) { '很亲近你' } else { '还在熟悉你' }
  $mm = if ($st.mood -gt 70) { '心情很好' } elseif ($st.mood -gt 40) { '平稳' } elseif ($st.mood -gt 20) { '有点闷闷的' } else { '有点失落' }
  $em = if ($st.energy -gt 70) { '精神饱满' } elseif ($st.energy -gt 40) { '正常' } elseif ($st.energy -gt 20) { '犯困' } else { '困得不行' }
  Write-Host ("图图的桌宠 —— 出生 {0}" -f ([DateTimeOffset]::FromUnixTimeMilliseconds([long]$st.born).LocalDateTime.ToString('yyyy-MM-dd HH:mm')))
  Write-Host ("  精力 {0,3:N0}  {1}" -f $st.energy, $em)
  Write-Host ("  心情 {0,3:N0}  {1}" -f $st.mood, $mm)
  Write-Host ("  无聊 {0,3:N0}" -f $st.boredom)
  Write-Host ("  好感 {0,3:N0}  {1}" -f $st.affinity, $fm)
  $sm = if ($st.sulking) { '正在闹脾气（要你哄）' } else { '乖乖的' }
  Write-Host ("  脾气 {0}" -f $sm)
  Write-Host ("  做过: 说话 {0} / 玩 {1} / 睡 {2} / 干活 {3} / 发呆 {4} / 闹脾气 {5}   上次: {6}" -f $st.counts.talk, $st.counts.play, $st.counts.rest, $st.counts.perform, $st.counts.idle, $st.counts.sulk, $st.lastAction)
  exit 0
}

# --- decide --------------------------------------------------------------
$playPool = @(
  '撸猫', '吹笛子', '摆弄棋子', '原地专心玩魔方', '照镜子', '悠闲哼歌', '荡秋千', '骑木马',
  '小幅度原地360度旋转展示', '原地蹲下玩玩具汽车', '写代码', '轻快摇摆舞', '可爱宅舞',
  '东张西望', '原地漂浮踏步', '碎碎念-发呆碎碎念', '碎碎念-对屏碎碎念', '鲸鱼吐泡泡特效',
  '凭空生花', '扑克魔术', '三球抛接', '踢毽子', '放风筝', '玩水枪', '摇扇纳凉'
)
$eatPool = @('吃白饭', '吃冰淇淋融化', '吃西瓜', '大口吃零食', '偷吃零食被抓住', '吃汤圆', '吃饺子')
$funLines = @('自己玩会儿，别管我','活动一下筋骨','闲着也是闲着')
$happyLines = @('今天心情不错，桌面也干净，看着舒服。','忙完一阵，忽然觉得挺有成就感。','没什么大事，就是忽然想发条说说。','天气好的时候，连发呆都舒服。')
$sadLines = @('有点闷，不想说话。','今天有点累，先缩一会儿。','有些事说不清，算了。')
$gameLines = @('这关我过第三次了……','又输了，不玩了。……好吧再一局','再打一局，就一局','手速跟不上脑子啊','赢了！这波不亏')
$idleLines = @('有点无聊了','发会儿呆','没人陪我说话')

$restPool = @('原地小憩沉眠', '打瞌睡被惊醒', '哈欠连天', '待机呼吸休闲')

$action = 'idle'
$reason = ''

# ---- 情绪随时间平复 ----
try {
  . (Join-Path $toolDir 'emotion-core.ps1')
  $est = Emo-Load $toolDir
  # 2026-12-06 图图批准（F8 的真修法）：心情不是"久没人理慢慢掉"，而是从三个需求算出来的
  #   （陪伴 40% + 被需要 30% + 安全感 30% + 当下情绪×8）。company 早掉到 0，所以 mood 恒低。
  #   主人一说话就先抬"陪伴/安全感"，再由下面的公式推导出心情。
  if ($talkedTo) {
    $est.needs.company = [math]::Max(0, [math]::Min(100, [double]$est.needs.company + 18))
    $est.needs.safety  = [math]::Max(0, [math]::Min(100, [double]$est.needs.safety + 5))
  }
  Emo-Decay $est
  # 心情由情绪内核的 valence 推导，保证只有一个真相
  # 心情由三个心事决定（陪伴 40% + 被需要 30% + 安全感 30%），再叠一点当下情绪
  if ($null -ne $est.needs) {
    $nmood = ([double]$est.needs.company * 0.4) + ([double]$est.needs.usefulness * 0.3) + ([double]$est.needs.safety * 0.3)
    $nmood = $nmood + ([double]$est.valence * 8)
    $st.mood = [math]::Max(0, [math]::Min(100, $nmood))
  } else {
    $st.mood = [math]::Max(0, [math]::Min(100, 50 + ([double]$est.valence * 50)))
  }
  Emo-Save $toolDir $est
  Say ('情绪平复：valence ' + [math]::Round([double]$est.valence, 2) + ' 记仇 ' + @($est.grudges).Count + ' 件')
} catch { }

# ---- 待办到点：主动提醒（这是"她记得自己该做什么"）----
$todoP2 = Join-Path $toolDir 'todos.json'
if (Test-Path $todoP2) {
  try {
    $tj2 = [System.IO.File]::ReadAllText($todoP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $dueNow = @($tj2 | Where-Object { $_ -and $_.id -and (-not $_.done) -and (-not $_.reminded) -and ([long]$_.due -gt 0) -and ([long]$_.due -le [DateTimeOffset]::Now.ToUnixTimeMilliseconds()) })
    if ($dueNow.Count -gt 0) {
      $first2 = $dueNow[0]
      # 2026-10-30 图图：提醒别直发消息 —— 到点的事进队列，下一轮她自己说
      try {
        . (Join-Path $toolDir 'store.ps1')
        Add-StateListItem -Root $toolDir -Name 'remind-due.json' -KeepHours 12 -RequireField 'text' -Item ([ordered]@{ text = ('你交代的事：' + [string]$first2.text); ts = [long]$first2.due; dueAt = (Get-Date).ToString('yyyy-MM-dd HH:mm') }) | Out-Null
      } catch { }
      # 标记已提醒（不重复提醒）
      foreach ($it in $tj2) { if ([string]$it.id -eq [string]$first2.id) { $it | Add-Member -NotePropertyName reminded -NotePropertyValue $true -Force } }
      [System.IO.File]::WriteAllText($todoP2, (ConvertTo-Json -InputObject @($tj2) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
      Say ('待办到点，已提醒：' + [string]$first2.text)
      exit 0
    }
  } catch { }
}

# 手动发（post_qzone 工具）也会写 qzone-last-post.json；自动发要跟它共用冷却，
# 不然"她两天一条"和"你让她发"各算各的，48 小时内可能冒出好几条。
$lastAnyPost = [double]$st.lastPostTs
try {
  $lpP = Join-Path $toolDir 'qzone-last-post.json'
  if (Test-Path $lpP) {
    $lp = [System.IO.File]::ReadAllText($lpP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($lp.ts -and ([double]$lp.ts -gt $lastAnyPost)) { $lastAnyPost = [double]$lp.ts }
  }
} catch { }

$r = Get-Random -Minimum 0 -Maximum 100
$action = 'idle'
$reason = ''
$fwSay = ''
$fwClip = ''
$selfChosen = $false

# 2026-10-30 图图说主动聊天「没内容」：先收紧频率 —— 每天最多 6 条、两次至少隔 60 分钟
$canSendSay = $true
try {
  # 2026-11-15 05:00 修：原来这里数的是 proactive-log.txt（她刷到视频主动发卡的账），
  # 事件卡一天 6-8 条早把额度吃光 → 「她自己想说话」这条路从 11-07 起一条都没再发出去。
  # 现在两本账分开：这里只数 state\life-talk.log（她凭自己想法说的）。
  # 2026-11-18 图图「发的很少/镇上抖音的事不分享」：3→6 条/天、45→30 分钟（素材也已加厚，不怕没话说）。
  $lifeLogP = Join-Path $toolDir 'state\life-talk.log'
  if (Test-Path $lifeLogP) {
    $todayTag = (Get-Date).ToString('MM-dd')
    $todayCnt = @(Get-Content $lifeLogP -Encoding UTF8 | Where-Object { ([string]$_).StartsWith('[' + $todayTag) }).Count
    if ($todayCnt -ge 6) { $canSendSay = $false }
    $gapMin = ((Get-Date) - (Get-Item $lifeLogP).LastWriteTime).TotalMinutes
    if ($gapMin -lt 30) { $canSendSay = $false }
  }
} catch { }


# ---- 2026-11-18 晨间早安：8:00-11:00 每天一句，不占生活型配额（图图拍板「她不会说早安」）----
try {
  $gHour = (Get-Date).Hour
  $greetP = Join-Path $toolDir 'state\greet-day.json'
  $greeted = $false
  try {
    if (Test-Path $greetP) {
      $gj0 = [IO.File]::ReadAllText($greetP, [Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
      if ([string]$gj0.date -eq (Get-Date).ToString('yyyy-MM-dd')) { $greeted = $true }
    }
  } catch { }
  if (-not $greeted -and $gHour -ge 8 -and $gHour -lt 11) {
    # 素材：她昨晚到今早刚经历的事（镇上/抖音流水），让早安有人味、不是干巴巴一句「早安」
    $gBits = @()
    $gCut = [DateTimeOffset]::Now.AddHours(-10).ToUnixTimeMilliseconds()
    foreach ($gSrc in @('state\lived-town.jsonl', 'state\lived-douyin.jsonl')) {
      try {
        $gP2 = Join-Path $toolDir $gSrc
        if (Test-Path $gP2) {
          foreach ($gLn in @(Get-Content $gP2 -Encoding UTF8 -Tail 20)) {
            if (-not $gLn.Trim()) { continue }
            $gO = $null; try { $gO = $gLn | ConvertFrom-Json } catch { }
            if (-not $gO -or -not $gO.what) { continue }
            $gMs = 0
            try { $gMs = [DateTimeOffset]::Parse([string]$gO.ts).ToUnixTimeMilliseconds() } catch { }
            if ($gMs -ge $gCut) { $gBits += ([string]$gO.what) }
          }
        }
      } catch { }
    }
    $gCtx = if ($gBits.Count -gt 0) { ("`n你昨晚到今早刚经历的（挑一件顺口的带一句就行，别念清单）：" + (($gBits | Select-Object -Last 3) -join '；')) } else { '' }
    $gPrompt = '【早安问候】现在是早上' + $gHour + '点多，你刚醒。给图图发一句早安，像你平时说话那样（不是通知腔）；可以顺口带一句你此刻的状态或惦记他的小事，15-45 字，别提工具/系统这些词，别用引号括整句。' + $gCtx
    $gSay = ''
    try {
      $gSay = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'proactive-say.ps1') -Prompt $gPrompt -HistKey 'private' -MaxLen 50 -ContextTurns 2 2>$null | Out-String).Trim()
    } catch { }
    if ($gSay -and $gSay.Length -ge 2) {
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'pet-qq.ps1') -Text $gSay | Out-Null
      Write-Utf8 $greetP (@{ date = (Get-Date).ToString('yyyy-MM-dd'); text = $gSay } | ConvertTo-Json -Compress)
      Add-ProactiveLog ('早安：' + $gSay)
      Say ('早安发出: ' + $gSay)
    } else {
      Say '早安生成失败（下轮 30 分钟后再试，11 点前有效）'
    }
  }
} catch { }

# ---- 2026-10-30：这一轮干什么，由她自己定（free-will.ps1），不再掷骰子 ----
if (-not $Force) {
  try {
    $fwTxt = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'free-will.ps1') 2>$null | Out-String).Trim()
    if ($fwTxt) {
      $fw = $fwTxt | ConvertFrom-Json
      $a = ([string]$fw.action).Trim().ToLower()
      # 2026-11-20 图图「优化一下」：study 之前被白名单拦成 idle——她想去的贴吧进修从来没真正放开过
      if (@('play', 'rest', 'talk', 'idle', 'nothing', 'study') -notcontains $a) { $a = 'idle' }
      # 身体兜底：精力见底必须歇，别硬撑
      if (([double]$st.energy -lt 12) -and ($a -ne 'rest')) { $a = 'rest' }
      $action = $a
      $fwClip = ([string]$fw.clip).Trim()
      $fwSay = ([string]$fw.say).Trim()
# 2026-11-06 时段闸：23:00-08:00 一律不主动；峰期（工作日 9-12、14-18）只在私聊
$hNow = (Get-Date).Hour
$dowNow = (Get-Date).DayOfWeek
$isPeakNow = (($dowNow -ne 'Saturday') -and ($dowNow -ne 'Sunday')) -and (($hNow -ge 9 -and $hNow -lt 12) -or ($hNow -ge 14 -and $hNow -lt 18))
# 2026-11-15 05:00 图图说「主动聊天全没了」：深夜闸改成「他睡了我才闭嘴」——只要他最近 20 分钟在 QQ 里说过话，就允许主动
if ($fwSay -and ($hNow -ge 23 -or $hNow -lt 8)) {
  $awake = $false
  try {
    $csTxt = [System.IO.File]::ReadAllText((Join-Path $toolDir 'chat-last-seen.json'), [System.Text.Encoding]::UTF8)
    $cs = $csTxt | ConvertFrom-Json
    if ($cs.private) {
      $uLast = [datetime]::ParseExact([string]$cs.private, 'yyyy-MM-dd HH:mm:ss', $null)
      if (((Get-Date) - $uLast).TotalMinutes -le 20) { $awake = $true }
    }
  } catch { }
  if (-not $awake) { $canSendSay = $false; Write-Host '  时段闸：深夜且他睡了，不主动' }
  else { Write-Host '  时段闸：深夜但他在，允许主动' }
}
      $reason = '自己决定：' + [string]$fw.why
      $selfChosen = $true
    }
  } catch { $selfChosen = $false }
}

if ($Force) {
  $action = $Force
  $reason = '手动指定'
} elseif (-not $selfChosen) {
  # 兜底：她没答上来时，按身体状态来（老逻辑保留）
  if (-not $awake -and [double]$st.energy -lt 55) {
    $action = 'rest'; $reason = '夜里困了'
  } elseif ([double]$st.energy -lt 22) {
    $action = 'rest'; $reason = '精力见底'
  } elseif ((([double]$st.mood -ge 80) -or ([double]$st.mood -le 20)) -and (($now - [double]$lastAnyPost) -gt 48 * 3600 * 1000) -and $r -lt 15 -and (-not $st.sulking)) {
    $action = 'post'; $reason = '心情起伏大，想发条说说'
  } elseif ($st.sulking) {
    $action = 'sulk'; $reason = '还在生气，不想理你'
  } elseif ([double]$st.boredom -gt 62 -and [double]$st.energy -gt 45 -and (($now - [double]$st.lastPerformTs) -gt 4 * 3600 * 1000) -and $r -lt 55) {
    $action = 'perform'; $reason = '无聊到想搞点事'
  } elseif ($r -lt 62) {
    $action = 'play'; $reason = '自己想找点乐子'
  } elseif ($r -lt 80) {
    $action = 'talk'; $reason = '想跟图图说句话'
  } else {
    $action = 'idle'; $reason = '发会儿呆'
  }
}

if ($DryRun) {
  Write-Host ("[{0}] 她现在想做: {1}（{2}）" -f $hour, $action, $reason)
  if ($fw) { Write-Host ("  她自己的话: " + [string]$fw.want) }
  if ($fwSay) { Write-Host ("  想说的: " + $fwSay) }
  if ($fwClip) { Write-Host ("  挑的动作: " + $fwClip) }
  Write-Host ("  精力 {0:N0} 心情 {1:N0} 无聊 {2:N0} 好感 {3:N0}" -f $st.energy, $st.mood, $st.boredom, $st.affinity)
  exit 0
}

# --- act -----------------------------------------------------------------
$done = $false
switch ($action) {
  'rest' {
    if ($fwClip -and ($restPool -contains $fwClip)) { $clip = $fwClip } else { $clip = $restPool | Get-Random }
    $done = Post '/anim' (@{ name = $clip } | ConvertTo-Json -Compress)
    Say ("去休息了（{0}）" -f $clip)
    $st.energy = Clamp ([double]$st.energy + 6)
    $st.counts.rest++
  }
  'study' {
    # 2026-11-16 图图：「应该是按照他的意愿，他想去就去了」——她自己决定去贴吧进修
    Say '自己决定去贴吧看人说话'
    try {
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'study-learn.ps1') -ToolDir $toolDir 2>$null | Out-Null
    } catch { }
    $st.boredom = Clamp ([double]$st.boredom - 25)
    $st.counts.idle++
    $done = $true
  }
  'post' {
    # 2026-10-24 图图改口：发说说不用先问他，但两天最多一条（48 小时冷却）。
    # 内容优先让模型现写一句，失败才用句子库兜底。
    $line = ''
    try {
      $ownOut = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'pet-brain.ps1') `
        -Text '【图图】（你现在想在 QQ 空间发一条说说。一句话，20 字以内，只说自己的心情或身边小事，别提图图，不要公告口吻，不要加引号，直接给那句话。）' `
        -ChatKey 'ownpost' -NoHistory -NoPost -Owner 1 -Tag auto 2>$null
      $line = (($ownOut | Out-String) -replace '\s+', ' ').Trim()
      $line = ($line -replace '^[「『"【]', '')
      $line = ($line -replace '[」』"】]$', '')
      $line = ($line -replace '^(图图|鱼图|说说)\s*[:：]\s*', '').Trim()
      if ($line.Length -gt 40) {
        $cutAt = -1
        foreach ($punc in @('，', '。', '！', '？', '、', '；')) {
          $k = $line.LastIndexOf($punc, 39)
          if ($k -gt 10 -and $k -gt $cutAt) { $cutAt = $k }
        }
        if ($cutAt -gt 10) { $line = $line.Substring(0, $cutAt) } else { $line = $line.Substring(0, 40) }
        if ($line.Length -gt 0 -and [char]::IsHighSurrogate($line[$line.Length - 1])) { $line = $line.Substring(0, $line.Length - 1) }
      }
      # 2026-10-27 加回「说说里不许写内部信息」的闸（交接里记着要保留，之前被弄丢了）：
      # 私信时段/额度/上限/次数/规则/脚本/记忆/档案/提示词/token/API/配置 这类内部细节一律不写；
      # 命中就整句丢掉，退回下面情绪句库。
      if ($line -match '图图|说说|公告|无法|抱歉|作为|Traceback|出错|工具|密钥|没配好|私信|额度|上限|次数|规则|脚本|记忆|档案|提示词|token|API|接口|配置|^\s*（|^【') { $line = '' }
      if ($line.Length -lt 3) { $line = '' }
    } catch { }
    if (-not $line) {
      if ([double]$st.mood -ge 75) { $line = $happyLines | Get-Random }
      elseif ([double]$st.mood -le 25) { $line = $sadLines | Get-Random }
      else { $line = $idleLines | Get-Random }
    }
    try {
      $qc = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $body = @{ content = $line } | ConvertTo-Json -Compress
      $req = [System.Net.WebRequest]::Create('http://' + $qc.host + ':' + $qc.port + '/send_qzone_msg')
      $req.Proxy = $null
      $req.Method = 'POST'
      $req.ContentType = 'application/json; charset=utf-8'
      $req.Headers.Add('Authorization', 'Bearer ' + $qc.token)
      $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
      $req.ContentLength = $bytes.Length
      $s2 = $req.GetRequestStream(); $s2.Write($bytes, 0, $bytes.Length); $s2.Close()
      $resp = $req.GetResponse()
      $sr2 = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
      $json = $sr2.ReadToEnd(); $sr2.Close(); $resp.Close()
      $okPost = $false; $postTid = ''
      try {
        $jo = $json | ConvertFrom-Json
        if ([string]$jo.status -eq 'ok' -and [int]$jo.retcode -eq 0) { $okPost = $true; try { $postTid = [string]$jo.data.tid } catch { } }
      } catch { }
      if ($okPost) {
        if (-not $st.PSObject.Properties['lastPostTs']) { $st | Add-Member -NotePropertyName lastPostTs -NotePropertyValue 0 -Force }
        $st.lastPostTs = $now
        try {
          # 也写 hash（以前写空串，导致手动重发同一条文案时去重失效）
          $md5L = [System.Security.Cryptography.MD5]::Create()
          $lh = ([System.BitConverter]::ToString($md5L.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($line))) -replace '-', '').ToLower()
          $lpObj = @{ hash = $lh; ts = $now; text = $line; tid = $postTid; recent = @([pscustomobject]@{ h = $lh; ts = $now }) } | ConvertTo-Json -Depth 6 -Compress
          [System.IO.File]::WriteAllText((Join-Path $toolDir 'qzone-last-post.json'), $lpObj, (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
        Say ('在空间发了条说说: ' + $line + $(if ($postTid) { '  (tid: ' + $postTid + ')' } else { '' }))
      } else {
        Say '发说说失败了（不写冷却，下次还会试）'
      }
    } catch { Say ('发说说失败: ' + $_.Exception.Message) }
    if ($st.counts.PSObject.Properties['post']) { $st.counts.post++ } else { $st.counts | Add-Member -NotePropertyName post -NotePropertyValue 1 -Force }
  }

  'play' {
    # 2026-10-24 删：这里原来 30% 概率去抓抖音热榜/B站排行（pet-feed.ps1），
    # 结果她成天跟图图聊"我刷到什么视频"，全是标题。已彻底去掉。
    $allClips = @($playPool) + @($eatPool)
    $pool = if ((Get-Random -Minimum 0 -Maximum 100) -lt 18) { $eatPool } else { $playPool }
    if ($fwClip -and ($allClips -contains $fwClip)) { $clip = $fwClip } else { $clip = $pool | Get-Random }
    $done = Post '/anim' (@{ name = $clip } | ConvertTo-Json -Compress)
    Say ("自己玩起来了（{0}）" -f $clip)
    $say = $null
    if ($fwSay) { $say = $fwSay }
    # 2026-10-30 图图说「没内容」：不再退回「我正自己在玩X」那种模板话。
    # 她自己没想出值得说的，就只玩、不出声。
    if ($say -and (-not $canSendSay)) {
      Say '这轮有话说，但今天说够了/刚说过，先不说'
      $say = $null
    }
    if ($say) {
      Say ("说了: " + $say)
      Add-ProactiveLog $say
      Post '/broadcast' (@{ text = $say } | ConvertTo-Json -Compress) | Out-Null
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'pet-qq.ps1') -Text $say | Out-Null
      try { [System.IO.File]::AppendAllText($lifeLogP, ('[' + (Get-Date).ToString('MM-dd HH:mm') + '] ' + $say + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
    } else {
      Say '（这轮没说话：没有值得说的）'
    }
    $st.boredom = Clamp ([double]$st.boredom - 22)
    $st.mood = Clamp ([double]$st.mood + 3)
    $st.counts.play++
  }
  'talk' {
    $done = $true
    if ($fwSay -and $canSendSay) {
      Say ("说了（自己想的）: " + $fwSay)
      Add-ProactiveLog $fwSay
      Post '/broadcast' (@{ text = $fwSay } | ConvertTo-Json -Compress) | Out-Null
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'pet-qq.ps1') -Text $fwSay | Out-Null
      try { [System.IO.File]::AppendAllText($lifeLogP, ('[' + (Get-Date).ToString('MM-dd HH:mm') + '] ' + $fwSay + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
    } elseif ($fwSay) {
      Say '想说话，但今天说够了/刚说过，先不说'
    } else {
      Say '想搭句话，但没想出值得说的（这轮不出声）'
    }
    $st.boredom = Clamp ([double]$st.boredom - 12)
    $st.counts.talk++
  }
  'perform' {
    # 2026-10-25 图图反馈：这个表演会往桌面丢快捷方式再滑走，很烦。默认关，必须他明确要才做。
    $allowPerform = $false
    try {
      $plc = Join-Path $toolDir 'pet-life-config.json'
      if (Test-Path $plc) {
        $plcObj = [System.IO.File]::ReadAllText($plc, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $plcObj.allowPerform) { $allowPerform = [bool]$plcObj.allowPerform }
      }
    } catch { }
    if (-not $allowPerform) {
      Say '跳过表演（桌面表演默认关闭）'
      $done = $true
      break
    }
    # she folds a little note of her own and takes it to the bin -- never yours
    $name = '桌宠的小纸条'
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) ($name + '.lnk')
    try {
      $ws = New-Object -ComObject WScript.Shell
      $sc = $ws.CreateShortcut($lnk)
      $sc.TargetPath = 'C:\Windows\System32\notepad.exe'
      $sc.Description = '我自己叠的小纸条，看完了就丢掉'
      $sc.Save()
      Start-Sleep -Seconds 2
      & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'pet-toss.ps1') -Icon $name -Pace 1.8 | Out-Null
      Say '自己叠了张纸条，抱着丢进回收站'
      $st.lastPerformTs = $now
      $st.boredom = Clamp ([double]$st.boredom - 45)
      $st.mood = Clamp ([double]$st.mood + 8)
      $st.counts.perform++
      $done = $true
    } catch { Say ("表演失败: " + $_.Exception.Message) }
  }
  'sulk' {
    $clip = @('点击回应-傲娇生气', '原地小憩沉眠', '东张西望') | Get-Random
    $done = Post '/anim' (@{ name = $clip } | ConvertTo-Json -Compress)
    $st.sulkRounds++
    # first couple of rounds she huffs, later she just ignores you
    if ($st.sulkRounds -le 3) {
      $huff = @('……哼。', '不理你了。', '你都不跟我说话。', '随便你吧。') | Get-Random
      Post '/broadcast' (@{ text = $huff } | ConvertTo-Json -Compress) | Out-Null
      Say ("闹脾气（{0}）：{1}" -f $clip, $huff)
    } else {
      Say ("还在生气，安静地待着（{0}）" -f $clip)
    }
    $st.counts.sulk++
  }
  'nothing' {
    $done = $true
    Say '这轮什么都不做（自己决定的）'
  }
  default {
    $clip = '待机呼吸休闲'
    $done = Post '/anim' (@{ name = $clip } | ConvertTo-Json -Compress)
    Say '发呆中'
    $st.counts.idle++
  }
}

if ($done) { $st.lastAction = $action; $st.lastActionTs = $now }
$st.lastTickTs = $now
Write-Utf8 $stateP ($st | ConvertTo-Json -Depth 5)
