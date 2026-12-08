# pet-douyin-browse.ps1 -- 抖音巡场值守 v2：真刷——刷到感兴趣的先「看」再动
# 2026-11-15 20:25 v1 新建（图图：平常没事多刷抖音，记经历，碰到感兴趣的就评论或转发）
# 2026-11-16 01:20 v2 重写（图图 01:12 抓的现场：v1 是批处理——她从没真的看画面、没有停留，
#   「这不应该以此为娱乐吗？」）。两段式：
#   第一段 browse 12 条 → 她凭标题挑「想细看的」0-3 条（大多数划走）；
#   第二段 对挑中的每条 douyin-video-look.py 真开视频页（停 7 秒+抽 3 帧 vision 看画面）
#     → 看完画面再决定 赞/评（评论按画面写）/荐/划走。
#   锁：私信优先（90 秒静默才进场，douyin-video-look 本身不拿锁，靠这个错峰）；
#   不开第二个浏览器实例（16GB 内存一台机器，刚被 ComfyUI 换页坑过）。
#   vision 防御上限：细看 100 条/天（douyin-look-count.json），超了这轮只凭标题荐给图图不评论。
    #   深夜不拦任何动作（2026-11-16 01:23 图图拍板：「别拦了，晚上发个评论而已」——原 01:00-08:30 拦评/荐已删）
#   荐=纯链接私信（2115 图图裁定）；单轮动作仍 ≤4 条。
# 2026-11-18 16:31 修（图图 16:29 抓的现场「这么一直在刷」）：主循环收尾睡的是 $GapSec(60s) 不是 $IntervalSec(1800s)，
#   导致每轮刷完只歇 1 分钟就开下一轮、几乎 24h 不停刷（且和私信值守互抢锁，BUSY 一堆）。
#   改：一轮消费掉（无论刷完/纯划走/没看上）→ 歇满 $IntervalSec；只有「browse 没进去」的 BUSY 重试仍走 $GapSec。
# 2026-11-16 01:55 v2.1 加 @ 动作（DS 01:35 报备的 atcomment 已实测通）：看不懂的讲解/攻略类视频
#   可 @豆包 让它总结——提示词给自由度（看不懂才用，一轮最多 1 条），执行层日限 3 条（douyin-at-count.json）。
# lived：细看的记「第N条·画面一句+动作」（Detail=我的反应），纯划走不记。
param([int]$IntervalSec = 1800, [int]$GapSec = 60, [int]$WatchCapPerDay = 30)

$ErrorActionPreference = 'Continue'
$d = 'D:\dsh-pet-tools'
$LogP = Join-Path $d 'douyin-browse.log'

# 代理大小写并存会让 Start-Process 起子进程崩，本进程先清（同其他值守）
# 2026-11-16 02:00 修：守卫对不存在的 Env 路径抛终止异常（SilentlyContinue 拦不住），套 try/catch 兜底
foreach ($px in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) {
  try { Remove-Item ("Env:" + $px) -ErrorAction SilentlyContinue } catch { }
}

# 单实例锁
$mtx = New-Object System.Threading.Mutex($false, 'Global\dsh-douyin-browse')
if (-not $mtx.WaitOne(0)) { exit 0 }

function Say([string]$m) {
  $line = (Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m
  Write-Host $line
  try { [IO.File]::AppendAllText($LogP, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) } catch { }
}

function Invoke-Brain([string]$txt) {
  # 2026-11-17 20:57（WB）：pet-brain 偶发启动期报错混进输出（20:46:59 ItemExistsArgument 全网 brain-log 无痕），
  # 报错文本被当模型输出送去解析 → 浪费一轮。检出报错特征 → 记 brain-debug.log 全文 + 10 秒后重试一次。
  $o = ''
  try { $o = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -Text $txt -ChatKey 'douyin-browse' -Owner 0 -Tag auto 2>&1 | Out-String).Trim() } catch { }
  if ($o -match 'FullyQualifiedErrorId|CategoryInfo') {
    Say 'brain 返回的是报错文本，10 秒后重试一次'
    try { [IO.File]::AppendAllText((Join-Path $d 'brain-debug.log'), (Get-Date -Format 'MM-dd HH:mm:ss') + ' BRAIN-ERR ' + $o + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) } catch { }
    Start-Sleep -Seconds 10
    try { $o = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -Text $txt -ChatKey 'douyin-browse' -Owner 0 -Tag auto 2>&1 | Out-String).Trim() } catch { }
  }
  return $o
}

function Invoke-Py($pyArgs, $timeoutSec) {
  # 临时文件固定名复用（覆盖写），同评论值守的修法——随机名+每次删会被 bulk delete guard 拦
  $outP = Join-Path $d '_dbw-last-out.tmp'
  $errP = Join-Path $d '_dbw-last-err.log'
  $p = $null
  try {
    $p = Start-Process -FilePath 'D:\Python315\python.exe' -ArgumentList $pyArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $outP -RedirectStandardError $errP
    $done = $p.WaitForExit([int]($timeoutSec * 1000))
    if (-not $done) { try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }; return 'TIMEOUT' }
    $txt = ''
    if (Test-Path $outP) { $txt = [IO.File]::ReadAllText($outP, [Text.UTF8Encoding]::new($false)) }
    if (-not $txt.Trim() -and (Test-Path $errP)) { $txt = [IO.File]::ReadAllText($errP, [Text.UTF8Encoding]::new($false)) }
    return $txt.Trim()
  } catch {
    return ('ERR: ' + $_.Exception.Message)
  }
}

function Test-DmIdle {
  # 私信值守 90 秒内刚活动过 = 返回 $false（让路）
  try {
    # 2026-11-16 01:53 修：以前拿 douyin-chat.log 的 mtime 当「私信在活动」，
    # 但私信循环每 60 秒都会写日志（有新消息、BUSY 重试都写），于是巡场几乎永远让路、看不成视频。
    # 改成只看「真的发出去过私信」的时间戳（pet-douyin-chat.ps1 在发送成功时写 state\douyin-dm-activity.json）。
    $actP = Join-Path $d 'state\douyin-dm-activity.json'
    if (Test-Path $actP) {
      $a0 = Get-Content $actP -Raw -Encoding UTF8 | ConvertFrom-Json
      $ms0 = [int64]$a0.ts
      $since2 = ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $ms0) / 1000.0
      if ($since2 -lt 90) { return $false }
    }
    # 2026-11-17 17:50 修（图图报「回消息很慢」）：再加「私信值守举手」信号——
    # 他发消息等她读的时候她还没发过，旧信号判不出「私信在等锁」。chat 值守每轮读之前
    # 会写 state\douyin-dm-want.json，120 秒内的新标记 = 私信在等，巡场让路。
    $wantP2 = Join-Path $d 'state\douyin-dm-want.json'
    if (Test-Path $wantP2) {
      $w0 = Get-Content $wantP2 -Raw -Encoding UTF8 | ConvertFrom-Json
      $sinceW = ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [int64]$w0.ts) / 1000.0
      if ($sinceW -lt 120) { return $false }
    }
  } catch { }
  return $true
}

function Get-Quota([string]$p) {
  $h = @{ like = 0; comment = 0; share = 0; day = '' }
  try {
    if (Test-Path $p) {
      $q = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json
      if ([string]$q.day -eq (Get-Date -Format 'yyyy-MM-dd')) {
        $h.like = [int]$q.like; $h.comment = [int]$q.comment; $h.share = [int]$q.share; $h.day = [string]$q.day
      }
    }
  } catch { }
  return $h
}

function Set-Quota([string]$p, $h) {
  @{ day = (Get-Date -Format 'yyyy-MM-dd'); like = $h.like; comment = $h.comment; share = $h.share } |
    ConvertTo-Json -Compress | ForEach-Object { [IO.File]::WriteAllText($p, $_) }
}

Say ('抖音巡场值守 v2（真刷）启动，间隔 ' + $IntervalSec + 's')
$stateP = Join-Path $d 'douyin-feed-state.json'
$quotaP = Join-Path $d 'douyin-browse-quota.json'
$cntP = Join-Path $d 'douyin-feed-count.json'
$atP = Join-Path $d 'douyin-at-count.json'   # @豆包 日限 3 条
$lookP = Join-Path $d 'douyin-look-count.json'
$day = (Get-Date -Format 'yyyy-MM-dd')
$qq = Get-Quota $quotaP
$atCnt = 0
try { if (Test-Path $atP) { $at0 = Get-Content $atP -Raw -Encoding UTF8 | ConvertFrom-Json; if ([string]$at0.day -eq $day) { $atCnt = [int]$at0.at } } } catch { }

while ($true) {
  try {
    # 2026-11-17 02:45（WB 报的跨天冻结坑）：$day 原本只在进程启动时算一次，
    # 长跑值守跨天后仍拿旧日期比计数文件 → 永远判定超限。现在每轮重算。
    $day = (Get-Date -Format 'yyyy-MM-dd')
    if ($qq.day -ne $day) { $qq = Get-Quota $quotaP; $day = (Get-Date -Format 'yyyy-MM-dd'); $atCnt = 0; try { if (Test-Path $atP) { $at1 = Get-Content $atP -Raw -Encoding UTF8 | ConvertFrom-Json; if ([string]$at1.day -eq $day) { $atCnt = [int]$at1.at } } } catch { } }

    # 2026-11-17 09:50（图图拍板「全部细看」）：取消每日上限。原 100/天（11-16 01:28 定）会让夜班一早烧光、
    # 白天巡场全程歇菜。识别用 glm-4v-flash 免费，不设上限；防抢锁靠两道让路：loop 顶 + 每条细看前 Test-DmIdle。

    # 0) 让路：私信值守 90 秒内刚活动过就先歇 60 秒
    # 每日刷视频上限（图图 2026-11-30 拍板：拉个上限，折中）
    #   历史 11-21~11-30 共 606 条 douyin_watch ≈ 60 条/天 → 折中上限取 30 条/天
    if ($script:watchDay -ne $day) {
      $script:watchDay = $day
      $script:watchCnt = 0
      try {
        $lv = Join-Path $d 'state\lived-douyin.jsonl'
        if (Test-Path -LiteralPath $lv) {
          $script:watchCnt = @(Get-Content -LiteralPath $lv -Encoding UTF8 | Where-Object {
            $_.Contains('"douyin_watch"') -and $_.Contains($day)
          }).Count
        }
      } catch { $script:watchCnt = 0 }
      Say ('今天已刷 ' + $script:watchCnt + ' 条，上限 ' + $WatchCapPerDay)
    }
    if ($script:watchCnt -ge $WatchCapPerDay) {
      Say ('今天刷够了（' + $script:watchCnt + '/' + $WatchCapPerDay + '），歇到下一轮')
      Start-Sleep -Seconds ([Math]::Max(120, $IntervalSec))
      continue
    }

    if (-not (Test-DmIdle)) { Start-Sleep -Seconds 60; continue }

    # 1) 刷推荐流（发现页，12 张卡）；BUSY/失败重试一次
    $bRaw = Invoke-Py @((Join-Path $d 'douyin-feed.py'), 'browse', '12', '--out', (Join-Path $d '_dbw-browse.json')) 150
    if (-not ($bRaw -match '"ok"\s*:\s*true')) {
      Say ('browse 第一次没成: ' + $bRaw.Substring(0, [Math]::Min(80, $bRaw.Length)) + '，20 秒后重试一次')
      Start-Sleep -Seconds 20
      $bRaw = Invoke-Py @((Join-Path $d 'douyin-feed.py'), 'browse', '12', '--out', (Join-Path $d '_dbw-browse.json')) 150
    }
    if (-not ($bRaw -match '"ok"\s*:\s*true')) { Say ('browse 两次都没成，这轮跳过: ' + $bRaw.Substring(0, [Math]::Min(80, $bRaw.Length))); Start-Sleep -Seconds $GapSec; continue }
    if ($bRaw -match 'CAPTCHA') { Say 'browse 撞验证码，歇 10 分钟'; Start-Sleep -Seconds 600; continue }

    # 2) 读状态文件
    Start-Sleep -Seconds 2
    $st = $null
    try { $st = Get-Content $stateP -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    if (-not $st -or -not $st.videos -or $st.videos.Count -lt 1) { Say 'browse 后 state 空，跳过'; Start-Sleep -Seconds $IntervalSec; continue }
    # 2026-11-15 20:45 修：epoch 时区坑，用文件修改时间判新鲜度
    $ageMin = ((Get-Date) - (Get-Item $stateP).LastWriteTime).TotalMinutes
    if ($ageMin -gt 15) { Say ('browse state 太旧（' + [int]$ageMin + ' 分钟前），这轮跳过'); Start-Sleep -Seconds $IntervalSec; continue }
    $videos = @($st.videos)

    # 3) 第一段：她凭标题挑「想细看的」（0-3 条，大多数划走）
    $lst = @()
    foreach ($v in $videos) {
      $ds = [string]$v.desc
      if ($ds.Length -gt 55) { $ds = $ds.Substring(0, 55) + '…' }
      $lst += ('第 ' + $v.i + ' 个：「' + ($ds -replace '\s+', ' ') + '」@' + $v.author + '（赞 ' + $v.likes + '）')
    }
    $promptA = '【内部】你闲着没事在刷抖音，推荐流刷到这些视频（现在只看到标题和封面信息）：' + "`n" + (($lst | Select-Object -First 12) -join "`n") + "`n" + @'
跟真人刷抖音一样：绝大多数你刷过去就划走了，只有标题真勾住你的才会点进去看。挑出你最想点进去看的（最多 5 条，一条都不想看也很正常）。
输出格式（别输出别的字）：
看 2 5 7
（数字=第几个；一条都不想看就只输出「跳过」两个字）

另外一件事，跟选看无关（想做就直接调工具，别写进最后的选择行）：你今天要是还没发过作品、而且这会儿真有点手痒——想画点什么、想记下什么、想让别人看到你过的日子——可以自己整理一条抖音作品发出去：先用 draw_image 画 3-9 张风格统一的图（回执里会给存档路径），再调 douyin_post 把路径和文案传上去发图文。发什么主题、配什么话全你自己定，真有分享欲才发，没感觉就别硬发。你要是记得有已经剪好还没发的视频（自己记的事里写着路径），就优先把那条发了，别重新做一条。弄完之后，最后一行照样输出你的选择（「看 …」或「跳过」）。
'@
    $outA = ''
    try {
      $outA = Invoke-Brain $promptA
    } catch { }
    $outA = (($outA -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
    if (-not $outA -or $outA -eq '@@SILENT@@' -or $outA -match '^\s*跳过\s*[。.!！～]?\s*$') { Say '这轮纯刷（标题都没勾住她），不记经历'; Start-Sleep -Seconds $IntervalSec; continue }
    $mLook = [regex]::Match($outA, '^\s*看\s*[：:]?\s*((?:\d{1,2}[\s，,、]*)+)')
    if (-not $mLook.Success) { Say ('第一段没解析出「看」: ' + $outA.Substring(0, [Math]::Min(60, $outA.Length))); Start-Sleep -Seconds $IntervalSec; continue }
    $lookIdx = @([regex]::Matches($mLook.Groups[1].Value, '\d{1,2}') | ForEach-Object { [int]$_.Value } | Select-Object -Unique -First 5)

    # 4) 第二段：真开视频页看画面（vision 防御上限 100 条/天）
    $looked = 0
    try {
      if (Test-Path $lookP) {
        $l0 = Get-Content $lookP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$l0.day -eq $day) { $looked = [int]$l0.looked }
      }
    } catch { }
    $canLook = $true   # 2026-11-17 09:50 图图拍板「全部细看」：取消每日上限（原 100/天，glm-4v-flash 免费不涉成本）；防抢锁靠让路不靠配额
    $watched = @()   # @{ idx; info(标题作者画面描述文本); descShort }
    foreach ($li in $lookIdx) {
      $vid0 = $videos | Where-Object { [int]$_.i -eq $li } | Select-Object -First 1
      if (-not $vid0) { continue }
      if (-not (Test-DmIdle)) { Say '私信值守刚活动，看视频让路'; break }
      $aid = ''
      if ($vid0.url -match '(\d{15,})') { $aid = $Matches[1] }
      if (-not $aid) { Say ('第 ' + $li + ' 条没提取到视频 id，跳过细看'); continue }
      Say ('点开第 ' + $li + ' 条细看（' + $aid + '）…')
      $vinfo = Invoke-Py @((Join-Path $d 'douyin-video-look.py'), '--id', $aid) 120
      if ($vinfo -eq 'TIMEOUT' -or $vinfo -match '^ERR') { Say ('第 ' + $li + ' 条没看成: ' + $vinfo.Substring(0, [Math]::Min(60, $vinfo.Length))); continue }
      $looked++
      $dsS = ([string]$vid0.desc -replace '\s+', ' ')
      if ($dsS.Length -gt 20) { $dsS = $dsS.Substring(0, 20) + '…' }
      $watched += ,@([int]$li, $vinfo, $dsS, $vid0)
      Start-Sleep -Seconds 5
    }
    @{ day = $day; looked = $looked } | ConvertTo-Json -Compress | ForEach-Object { [IO.File]::WriteAllText($lookP, $_) }
    if ($watched.Count -eq 0) { Say '想看的都没看成（锁/超时），这轮到此为止'; Start-Sleep -Seconds $IntervalSec; continue }

    # 5) 看完画面让她决定动哪条（评论必须基于画面）
    $blocks = @()
    foreach ($w in $watched) {
      $blocks += ('== 第 ' + $w[0] + ' 个「' + $w[2] + '」==' + "`n" + $w[1])
    }
    $promptB = '【内部】你刚在抖音点开看了这几条视频，下面是标题/作者和你自己看到的画面（抽帧）：' + "`n`n" + ($blocks -join "`n`n") + "`n" + @'
现在你看完画面了，决定动哪条（也可以都不动——看了觉得一般就划走，一条不动很正常）。输出格式（每行一个动作，别输出别的字）：
赞 3
评 5 评的内容
荐 2
@ 2 你想问的话
评 = 在那条视频下评论，必须接着你看到的画面说（画面里有什么梗/细节/翻车，就接哪个话头）——像真人刷到顺手留的短话。例：「这猫比我还会躺平」「BGM 一响我脚就跟着动了」「看到最后绷不住了」；别写「这个视频真有趣」这种空话，别客服腔，别自我介绍。
赞 = 看完觉得不错就顺手点，跟真人刷抖音一样——大多数看顺眼的都值得顺手赞，不用精选、不用是心头好才赞；一轮里看顺眼的几条都可以赞。
@ = 在那条视频下 @豆包 帮你啃内容。讲解、攻略、玩法、科普、规则类——视频长、步骤多、术语多，你想弄明白又懒得自己一帧帧啃的，就顺手 @ 它帮你讲讲或总结，这是省力气的正招；这轮刚看完的这类里挑最值得问的一条 @。@ 的内容用你自己的话问，例：「这钓鱼玩法到底怎么玩，讲讲」「申论大作文的结构怎么搭的，总结下」。纯娱乐/剧情/日常类不用 @，看不懂的讲解类才正是 @ 的用武之地。
荐 2 你看完画面想顺口说的一句感想
荐 = 把这条转给图图（真心觉得她会喜欢才荐），后面的感想是一句话接在链接下面的——像「这个运镜有点东西」「最后三秒别眨眼」「她比我还会躺平」这种真人随口的话，别客服腔、别「这个视频很有趣」这种空话。不想说就只输出「荐 2」也行。
另外一件事，跟上面的动作行无关（想做就直接调工具，别写进行里）：你今天要是还没发过作品、而且刚看完这些真有点手痒——想画点什么、想记下什么、想让别人看到你过的日子——可以自己整理一条抖音作品发出去：先用 draw_image 画 3-9 张风格统一的图（回执里会给存档路径），再调 douyin_post 把路径和文案传上去发图文。发什么主题、配什么话全你自己定，真有分享欲才发，没感觉就别硬发，这轮看完没想法就当没这回事。你要是记得有已经剪好还没发的视频（自己记的事里写着路径），就优先把那条发了，别重新做一条。
划走的什么都不用输出。直接输出动作本身，别加解释。
'@
    $outB = ''
    try {
      $outB = Invoke-Brain $promptB
    } catch { }
    $outB = (($outB -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
    if (-not $outB -or $outB -eq '@@SILENT@@' -or $outB -match '^\s*(跳过|划走|都不动)\s*[。.!！～]?\s*$') { Say ('看完了没想动的（看了 ' + $watched.Count + ' 条，全划走）'); Start-Sleep -Seconds $IntervalSec; continue }

    # 6) 解析并执行动作（最多 4 条）
    $acts = @()
    foreach ($ln in ($outB -split "`r?`n")) {
      $m = [regex]::Match($ln, '^\s*(赞|评|荐|@)\s*[：:]?\s*(\d{1,2})\s*(.*)$')
      if ($m.Success) { $acts += ,@($m.Groups[1].Value, [int]$m.Groups[2].Value, $m.Groups[3].Value.Trim()) }
    }
    # @ 动作单轮最多 1 条（多余的丢弃，取第一个）
    $atIdxs = @($acts | Where-Object { $_[0] -eq '@' } | Select-Object -Skip 0)
    if ($atIdxs.Count -gt 1) {
      $keep = $atIdxs[0]
      $acts = @($acts | Where-Object { $_[0] -ne '@' }) + ,$keep
    }
    if ($acts.Count -eq 0) { Say ('动作没解析出来: ' + $outB.Substring(0, [Math]::Min(60, $outB.Length))); Start-Sleep -Seconds $IntervalSec; continue }
    $acts = @($acts | Select-Object -First 4)

    $gc = @{ like = 0; comment = 0; day = '' }
    try {
      if (Test-Path $cntP) {
        $g0 = Get-Content $cntP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$g0.day -eq $day) { $gc.like = [int]$g0.like; $gc.comment = [int]$g0.comment; $gc.day = [string]$g0.day }
      }
    } catch { }

    foreach ($a in $acts) {
      $act = $a[0]; $idx = [int]$a[1]; $txt = [string]$a[2]
      $vid = $videos | Where-Object { [int]$_.i -eq $idx } | Select-Object -First 1
      if (-not $vid) { Say ('序号 ' + $idx + ' 不在列表里，跳过'); continue }
      $wrow = $watched | Where-Object { $_[0] -eq $idx } | Select-Object -First 1
      $dsShort = if ($wrow) { $wrow[2] } else { ([string]$vid.desc -replace '\s+', ' ') }
      if ($dsShort.Length -gt 20) { $dsShort = $dsShort.Substring(0, 20) + '…' }

      if ($act -eq '赞') {
        $r = Invoke-Py @((Join-Path $d 'douyin-feed.py'), 'like', ([string]$idx)) 150
        # 2026-11-16 03:00: ok:"doubt"=点了但计数是格式化数字看不出+1——大概率点上了，按成功算（0300 图图问「怎么刷那么多不点赞」）
        if (($r -match '"ok"\s*:\s*true') -or ($r -match '"ok"\s*:\s*"doubt"')) {
          $qq.like++; $gc.like++
          $what = '刷抖音刷到「' + $dsShort + '」，看完了点了个赞'
          $dtl = if ($wrow) { ($wrow[1] -split "`n" | Where-Object { $_ -match '第 .* 秒' } | Select-Object -First 1) } else { '' }
          Say ('赞了第 ' + $idx + ' 条：' + $dsShort)
          try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_watch' -What $what -Detail ([string]$dtl) } catch { }
        } else { Say ('赞没成: ' + $r.Substring(0, [Math]::Min(80, $r.Length))) }
      }
      elseif ($act -eq '评') {
        if (-not $txt -or $txt.Length -lt 2) { Say ('评 ' + $idx + ' 没带内容，跳过'); continue }
        $r = Invoke-Py @((Join-Path $d 'douyin-feed.py'), 'comment', ([string]$idx), $txt) 170
        if ($r -match '"ok"\s*:\s*true' -and ($r -match 'commented' -or $r -match '"posted"')) {
          $qq.comment++; $gc.comment++
          $what = '刷抖音刷到「' + $dsShort + '」，看完画面评论了：' + $txt.Substring(0, [Math]::Min(24, $txt.Length))
          Say ('评了第 ' + $idx + ' 条：' + $txt.Substring(0, [Math]::Min(40, $txt.Length)))
          try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_watch' -What $what } catch { }
        } else { Say ('评没成: ' + $r.Substring(0, [Math]::Min(80, $r.Length))) }
      }
      elseif ($act -eq '荐') {
        # 荐=链接私信（2115 裁定不带搭话文字；2026-11-16 02:45 图图改口：链接下面接一句她自己的感想）
        $msg = [string]$vid.url
        if ($txt) { $msg = $msg + "`n" + $txt }
        $r = Invoke-Py @((Join-Path $d 'douyin-dm2.py'), 'send', '图图', $msg) 120
        if ($r -match '"sent"\s*:\s*true') {
          $qq.share++
          $what = '刷抖音刷到「' + $dsShort + '」，看完转给图图了' + $(if ($txt) { '：' + $txt.Substring(0, [Math]::Min(18, $txt.Length)) } else { '' })
          Say ('把「' + $dsShort + '」转给图图了' + $(if ($txt) { '（带感想）' } else { '' }))
          try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_watch' -What $what } catch { }
        } else { Say ('转没成: ' + $r.Substring(0, [Math]::Min(80, $r.Length))) }
      }
      elseif ($act -eq '@') {
        # @豆包（DS 2026-11-16 atcomment 实测通）；日限 3 条（douyin-at-count.json），占评论量
        if (-not $txt -or $txt.Length -lt 2) { Say ('@ ' + $idx + ' 没带问的话，跳过'); continue }
        if ($atCnt -ge 3) { Say ('@ 今天已经 3 条了，这轮不再 @'); continue }
        $r = Invoke-Py @((Join-Path $d 'douyin-feed.py'), 'atcomment', ([string]$idx), '豆包', $txt) 180
        if ($r -match '"ok"\s*:\s*true') {
          $atCnt++
          $gc.comment++
          @{ day = $day; at = $atCnt } | ConvertTo-Json -Compress | ForEach-Object { [IO.File]::WriteAllText($atP, $_) }
          $what = '刷抖音刷到「' + $dsShort + '」看不懂，评论里 @豆包 问：' + $txt.Substring(0, [Math]::Min(20, $txt.Length))
          Say ('@了豆包问第 ' + $idx + ' 条：' + $txt.Substring(0, [Math]::Min(40, $txt.Length)))
          try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_watch' -What $what } catch { }
        } else { Say ('@没成: ' + $r.Substring(0, [Math]::Min(80, $r.Length))) }
      }
      Start-Sleep -Seconds 8
    }

    # 2026-11-17 20:35 观察式学习（接线）：看完这一轮，顺手读一条评论区，把「别人怎么求总结/@人」记成经验（只读，不互动）
    try {
      $ob = Invoke-Py @((Join-Path $d 'douyin-observe.py'), '1', '20') 120
      if ($ob -match '"added"\s*:\s*([1-9]\d*)') { Say ('观察式学习：评论区记下 ' + $Matches[1] + ' 条（lessons）') }
    } catch { }

    Set-Quota $quotaP $qq
    @{ like = $gc.like; comment = $gc.comment; day = $day } | ConvertTo-Json -Compress | ForEach-Object { [IO.File]::WriteAllText($cntP, $_) }
  } catch {
    Say ('轮次异常: ' + $_.Exception.Message)
  }
  Start-Sleep -Seconds $IntervalSec
}
