# pet-qq-bridge.ps1 -- QQ 桥接：收消息、攒批、判断该不该回、交给她的大脑、发回去
# 端口 3240 是 NapCat 往这里上报事件的入口；关掉它她就收不到任何消息。
param()

# 2026-11-16 01:30 单实例互斥：keeper/DSH/手工各拉一份会双回复，进程退出自动释放。
try {
  $script:BridgeMutex = New-Object System.Threading.Mutex($false, 'Local\yutu_qq_bridge_single')
  if (-not $script:BridgeMutex.WaitOne(0)) { exit 0 }
} catch { }

# pet-qq-bridge.ps1
#
# OneBot events -> her brain -> replies back to QQ.
#
# 关键行为：
#   - 攒消息：她一次只回一条。你连发 10 条，会在 1.5 秒安静期后合并成一次回应（私聊 1500ms / 群按长度 200-1200ms）
#   - 表情包连发只算"发了 N 个表情"，不会一句一句回
#   - 私聊只认主人；群里只认 @，或"自由发言"时段按概率搭话
#   - 只有主人能指挥她操作电脑
#   - 戳一戳按心情回戳，忽略自己戳出去的事件
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# ---- 单实例锁：只允许一个桥接进程，防止同一句话回两遍 ----
try {
  $script:bridgeMutex = New-Object System.Threading.Mutex($false, 'Global\yutu-qq-bridge')
  if (-not $script:bridgeMutex.WaitOne(0)) {
    Write-Output '已有一个 QQ 桥接在跑，这个进程退出'
    exit 0
  }
} catch { }


$toolDir = $PSScriptRoot

# 群规则（静音/自由发言）唯一出口：group-mode.ps1（2026-10-27 简化）
$gmFile = Join-Path $toolDir 'group-mode.ps1'
if (Test-Path $gmFile) { . $gmFile }
$logP    = Join-Path $toolDir 'qq-bridge.log'
$brainP  = Join-Path $toolDir 'pet-brain.ps1'
$replyP  = Join-Path $toolDir 'last-reply.txt'
$pendP   = Join-Path $toolDir 'pending-sticker.txt'
$sentP   = Join-Path $toolDir 'sent-log.txt'
$freeP   = Join-Path (Join-Path $toolDir 'state') 'group-free.json'
$stateP  = Join-Path $toolDir 'life-state.json'
$port = 3795   # 2026-11-08 04:10 NapCat 实际上报 3507（配置里写的 3512 没生效），桥接改回 3507 兼容
  # 2026-10-27：记住自己发出去的消息 id —— 别人「回复她那条」就算对她说，不用 @
  $script:selfSentIds = New-Object System.Collections.Generic.HashSet[string]
  # 静音群被点名破例回的日志限频（每群 60 秒最多记一次）
  $script:muteAllowLog = @{}
$script:cmdSkipLog = @{}
$quietMs = 1500     # 安静多久算一条说完
$maxMs   = 8000     # 最多攒这么久

$qq = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
# 群里回复节奏（2026-10-27 图图说「群里的回复速度太快了」）：概率 + 最小间隔
$talkCfg = @{}
try {
  $tcp = Join-Path $toolDir 'talk-config.json'
  if (Test-Path $tcp) { $talkCfg = [System.IO.File]::ReadAllText($tcp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
} catch { $talkCfg = @{} }
$script:gapLog = @{}
$script:lastTurnTools = 0   # 2026-11-13 本轮工具调用计数（假行动闸用）
$script:skipLog = @{}
$script:lightJoinLog = @{}
$script:lastMsgTs = @{}   # 2026-11-09 20:20 私聊攒批自适应（每 chat 上批最大 time）
$apiBase = 'http://' + $qq.host + ':' + $qq.port
$selfId  = [long]$qq.selfId

function Say([string]$m) {
  # 日志太大就轮转（超过 2MB 时留一份旧的）
  try {
    if ((Test-Path $logP) -and ((Get-Item $logP).Length -gt 2MB)) {
      Move-Item $logP ($logP + '.1') -Force -ErrorAction SilentlyContinue
    }
  } catch { }
  $line = '[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $m + "`r`n"
  [System.IO.File]::AppendAllText($logP, $line, (New-Object System.Text.UTF8Encoding($false)))
}
# 2026-11-13 02:20 报错转人话：工具报错原文不进对话（WB 02:25 回执第 2 件）
# 只在「整句就是报错」时改写；原文写进日志，便于追。
function Convert-ErrorSpeech([string]$t) {
  if (-not $t) { return $t }
  $s = $t.Trim()
  if ($s.Length -gt 160) { return $t }
  $map = @(
    @{ p = '^(空间|qzone|说说|动态|qq空间)[^。！？]{0,14}(没登录|未登录|打不开)'; r = '空间这边我还没登进去，你帮我登一下？登好了我马上看。' },
    @{ p = '^(打不开|连接失败|请求失败|操作失败|超时|timed out)'; r = '这边网卡了，没打开，等会儿再试。' },
    @{ p = '(Traceback|Exception|Error:|error code|APIStatusError|ECONNREFUSED)'; r = '我这会儿脚本报错了，事儿没办成（细节我记日志里了）。' },
    @{ p = '失败[：:]\s*$'; r = '这事没办成，我等会儿再试。' }
  )
  foreach ($m in $map) {
    if ($s -match $m.p) {
      Say ('[error-humanize] 原文：' + ($s -replace "`r?`n", ' | '))
      return $m.r
    }
  }
  return $t
}


# 2026-11-09 22:20 余额闸：每 30 分钟查一次，低于 2.0 写 state\balance-low.flag（bridge 群里只回点名）
$script:balChkAt = 0
function Update-BalanceFlag {
  try {
    $nowB = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    if (($nowB - $script:balChkAt) -lt 1800000) { return }
    $script:balChkAt = $nowB
    $kf = Join-Path $toolDir 'deepseek-key.txt'
    if (-not (Test-Path $kf)) { return }
    $k = ([System.IO.File]::ReadAllText($kf, [Text.Encoding]::UTF8)).Trim()
    $br = Invoke-RestMethod 'https://api.deepseek.com/user/balance' -Headers @{ Authorization = ('Bearer ' + $k) } -TimeoutSec 15
    $v = [double]@($br.balance_infos)[0].total_balance
    $fp = Join-Path $toolDir 'state\balance-low.flag'
    if ($v -lt 2.0) {
      [System.IO.File]::WriteAllText($fp, ([string]$v + ' ' + (Get-Date -Format 'MM-dd HH:mm:ss')), (New-Object System.Text.UTF8Encoding($false)))
      Say ('[balance-low] 余额 ¥' + [Math]::Round($v, 2) + ' < 2.0 → 省电模式')
    } else {
      if (Test-Path $fp) { Remove-Item $fp -Force -ErrorAction SilentlyContinue; Say ('[balance-low] 余额 ¥' + [Math]::Round($v, 2) + ' 恢复，退出省电') }
    }
  } catch { }
}
try { Update-BalanceFlag } catch { }

# 记下"她真的发出去的东西"（表情/语音），给大脑下次参考，免得她说自己没发过
function Save-People([string]$gid, [string]$nick, [string]$qq = '') {
  # 2026-11-01 图图：群里的人她一下又不认识了。按群记最近说过话的昵称，prompt 每轮注入。
  try {
    if (-not $gid -or -not $nick) { return }
    if ($qq) { $nick = ($nick.Trim() + '#' + $qq.Trim()) }
    $p = Join-Path $toolDir ('state\qq-people-' + $gid + '.txt')
    $lines = @()
    if (Test-Path $p) { $lines = @(Get-Content $p -Encoding UTF8 | Where-Object { $_.Trim() }) }
    $lines = @($lines | Where-Object { $_.Trim() -ne $nick.Trim() })
    $lines = @($nick.Trim()) + $lines
    if ($lines.Count -gt 40) { $lines = @($lines[0..39]) }
    [System.IO.File]::WriteAllLines($p, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}
function Note-Sent([string]$what) {
  try {
    $ln = '[' + (Get-Date -Format 'MM-dd HH:mm') + '] ' + $what + "`r`n"
    [System.IO.File]::AppendAllText($sentP, $ln, (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

function Api([string]$action, $obj) {
  try {
    $body = ($obj | ConvertTo-Json -Compress -Depth 8)
    return Invoke-RestMethod ($apiBase + '/' + $action) -Method POST `
      -Headers @{ Authorization = 'Bearer ' + $qq.token } `
      -ContentType 'application/json; charset=utf-8' `
      -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 20
  } catch { return $null }
}

# 2026-11-16 17:30 图图：「她说让我等她之后就没音讯了」
# 她自己在私聊里说了「你等我 / 我这就去看」这类话，就应该在 1-3 分钟内真去看、然后回来报结果。
# 这里只负责记下这张欠条（due = 现在 + 2.5 分钟），到点由 pet-remind.ps1 去执行并回报。
function Save-SelfPromise([string]$text) {
  try {
    if (-not $text) { return }
    if ($text -notmatch '等我|稍等|我这就|这就去|这就回|马上|一会儿|等会儿|回头(告诉|说|给)|我去(看看|看|问|查|瞧)|我先去|去看看|再去看看') { return }
    $spP = Join-Path $toolDir 'state\self-followup.json'
    $sp = @{ due = ([DateTimeOffset]::Now.ToUnixTimeMilliseconds() + 150000); text = $text; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); tries = 0; day = (Get-Date -Format 'yyyy-MM-dd'); dayCount = 0 }
    $old = $null
    if (Test-Path $spP) { try { $old = [System.IO.File]::ReadAllText($spP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { } }
    if ($old -and [string]$old.day -eq [string]$sp.day) { $sp.dayCount = [int]$old.dayCount }
    [System.IO.File]::WriteAllText($spP, (ConvertTo-Json -InputObject $sp -Compress), (New-Object System.Text.UTF8Encoding($false)))
    Say ('自述承诺已记下（2.5 分钟后回执）：' + $text.Substring(0, [Math]::Min(24, $text.Length)))
  } catch { }
}

function SendMsg([int]$isGroup, [long]$target, [string]$msg) {
  if (-not $msg) { return $false }
  # 2026-10-28 加：发送失败自动重试 2 次（间隔 0.6s / 1.4s），避免 NapCat 抖动直接把消息丢掉
  $ok = $false
  $r = $null
  for ($ai = 1; $ai -le 3; $ai++) {
    $r = $null
    if ($isGroup -eq 1) { $r = Api 'send_group_msg' @{ group_id = $target; message = $msg } }
    else { $r = Api 'send_private_msg' @{ user_id = $target; message = $msg } }
    $ok = ($r -and $r.retcode -eq 0 -and -not ([string]$r.message -match '网络连接异常|Failed'))
    if ($ok) {
      if ($isGroup -eq 0 -and $target -eq 1000000001) {
        try { $mo = [ordered]@{ ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); text = [string]$msg };
              $mline = ($mo | ConvertTo-Json -Compress) + [Environment]::NewLine
              [System.IO.File]::AppendAllText('D:\mc-yutu\yutu-brain\mc-out.jsonl', $mline, (New-Object System.Text.UTF8Encoding($false))) } catch { }
      }
      if ($ai -gt 1) { Say ('发送第 ' + $ai + ' 次才成功') }
      break
    }
    $whyNow = if ($r) { [string]$r.message } else { '接口无响应' }
    $whyShort = ($whyNow -replace '\s+', ' ')
    if ($whyShort.Length -gt 80) { $whyShort = $whyShort.Substring(0, 80) }
    if ($isGroup -eq 1 -and ($whyNow -match '已被移出该群|不属于该群|not in group')) { break }
    if ($ai -lt 3) {
      Say ('发送失败（第 ' + $ai + ' 次）：' + $whyShort + ' → 重试')
      Start-Sleep -Milliseconds (400 + 900 * $ai)
    }
  }
  if (-not $ok) {
    $why = if ($r) { [string]$r.message } else { '接口无响应' }
    Say ('发送失败: ' + $why)
    # 2026-11-27 加：彻底没发出去的，写进外发队列，等 NapCat 恢复后由 qq-outbox-drain.ps1 补发
    try {
      $obP = 'D:\dsh-pet-tools\state\qq-outbox.jsonl'
      $obD = Split-Path $obP -Parent
      if (-not (Test-Path $obD)) { New-Item -ItemType Directory -Path $obD -Force | Out-Null }
      $ob = [ordered]@{ ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); isGroup = $isGroup; target = $target; msg = [string]$msg }
      [System.IO.File]::AppendAllText($obP, (($ob | ConvertTo-Json -Compress) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
      Say ('已放进外发队列，等 NapCat 恢复后补发')
    } catch { }
    if ($isGroup -eq 1 -and ($why -match '已被移出该群|不属于该群|not in group')) {
      # 2026-10-27 加：她不在这个群了（图图让她退了）→ 记进跳过名单，别每次都发一遍再失败
      try {
        if (Add-DeadGroup $toolDir ([string]$target)) {
          Say ('这个群她已经不在了，加进跳过名单：' + $target)
        }
      } catch { }
    } else {
      Notify-Owner ('发不出消息了：' + $why + '，该重新扫码了')
      [System.IO.File]::WriteAllText((Join-Path $toolDir 'send-failed.flag'), $why, (New-Object System.Text.UTF8Encoding($false)))
    }
  } else {
    try { Remove-Item (Join-Path $toolDir 'send-failed.flag') -Force -ErrorAction SilentlyContinue } catch { }
    # 记下这条是她自己发的，之后有人「回复」它就算在对她说话
    try {
      $mid = [string]$r.data.message_id
      if ($mid) {
        [void]$script:selfSentIds.Add($mid)
        if ($script:selfSentIds.Count -gt 5000) { $script:selfSentIds.Clear(); [void]$script:selfSentIds.Add($mid) }
      }
    } catch { }
  }
  # 2026-11-15 06:20 记下「她最后一条私聊」→ pet-remind 用它判断他多久没回，好让她追一句
  # 2026-11-15 06:40 修：只记发给主人的（原来所有好友的私聊都记，会拿「回张鲸语的话」去追问图图，张冠李戴）
  if ($ok -and $isGroup -eq 0 -and @($qq.targets) -contains $target) {
    try {
      $lhP2 = Join-Path $toolDir 'state\last-her-msg.json'
      $lhObj = @{ ms = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); text = [string]$msg } | ConvertTo-Json -Compress
      [System.IO.File]::WriteAllText($lhP2, $lhObj, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
  }
  return $ok
}

# ---- 她后台唱的歌合成好了：主循环没消息时来查一次并自动发出（2026-10-31 加）----
function Send-PendingSong {
  $jp = Join-Path $toolDir 'pending-song.json'
  if (-not (Test-Path $jp)) {
    $ep = Join-Path $toolDir 'pending-song.err'
    if (Test-Path $ep) { Say '唱歌失败（后台），这次没唱成'; Remove-Item $ep -Force -ErrorAction SilentlyContinue }
    return
  }
  $obj = $null
  try { $obj = (Get-Content $jp -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { }
  Remove-Item $jp -Force -ErrorAction SilentlyContinue
  if (-not $obj -or -not $obj.path) { return }
  $w = [string]$obj.path
  if (-not (Test-Path $w)) { Say '唱歌：合成好的 wav 不见了'; return }
  $tg = [long]$qq.targets[0]
  $ok = $false
  try { $ok = SendMsg 0 $tg ('[CQ:record,file=' + $w + ']') } catch { }
  if ($ok) { Say '发了一首歌（后台合成）'; Note-Sent '唱歌' } else { Say '发歌失败（后台合成）' }
  Start-Sleep -Milliseconds 300
  Remove-Item $w -Force -ErrorAction SilentlyContinue
}
# ---- 她已经退掉的群（发送时报「已被移出该群」）2026-10-27 加 ----
# 注意：PowerShell 5.1 里 `ReadAllText | ConvertFrom-Json` 返回数组时会被 @() 再包一层，
# 用 ConvertFrom-Json 读数组容易变成「数组里套数组」，所以这里直接用正则抽群号，最稳。
function Get-DeadGroups([string]$td) {
  $out = @()
  try {
    $p2 = Join-Path $td 'dead-groups.json'
    if (Test-Path $p2) {
      $raw2 = [System.IO.File]::ReadAllText($p2, [System.Text.Encoding]::UTF8)
      $out = @([regex]::Matches($raw2, '\d{5,12}') | ForEach-Object { $_.Value })
    }
  } catch { }
  return @($out)
}
function Add-DeadGroup([string]$td, [string]$gid) {
  $cur = @(Get-DeadGroups $td)
  if ($cur -contains $gid) { return $false }
  $cur = @($cur) + @($gid)
  $json = '[' + ((($cur | ForEach-Object { '"' + $_ + '"' })) -join ',') + ']'
  [System.IO.File]::WriteAllText((Join-Path $td 'dead-groups.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
  return $true
}

# ---------- 识图：下载图片并做 OCR ----------
function Get-VideoText([string]$rawMsg, $msgId, $GroupId = 0) {
  # 他真的发了视频：尽力拿到原文件 → 抽帧交给视觉模型
  $vm = [regex]::Match($rawMsg, '\[CQ:video,([^\]]+)\]')
  if (-not $vm.Success) { return '' }
  $attr = $vm.Groups[1].Value
  $file = ''
  $fileId = ''
  $url = ''
  if ($attr -match 'file=([^,\]]+)') { $file = $matches[1] }
  if ($attr -match 'file_id=([^,\]]+)') { $fileId = $matches[1] }
  if ($attr -match 'url=(https?://[^,\]]+)') { $url = ($matches[1] -replace '&amp;', '&') }
  if (-not $fileId) { $fileId = $file }
  $localPath = ''

  if ($file) {
    if (Test-Path $file) { $localPath = $file }
    elseif (Test-Path (Join-Path $toolDir $file)) { $localPath = (Join-Path $toolDir $file) }
  }
  # 群视频：先 get_group_file_url（要群号），再 get_file
  if (-not $url -and -not $localPath) {
    $tries = @()
    if ([long]$GroupId -gt 0 -and $fileId) {
      $tries += @{ api = 'get_group_file_url'; body = @{ group_id = [long]$GroupId; file_id = $fileId } }
      $tries += @{ api = 'get_file'; body = @{ group_id = [long]$GroupId; file_id = $fileId } }
      $tries += @{ api = 'get_file'; body = @{ group_id = [long]$GroupId; file = $file } }
    }
    if ($fileId) { $tries += @{ api = 'get_private_file_url'; body = @{ file_id = $fileId } } }
    $tries += @{ api = 'get_file'; body = @{ file = $file } }
    foreach ($t in $tries) {
      if (-not $t.body.file -and -not $t.body.file_id) { continue }
      try {
        $gf = Api $t.api $t.body
        if ($gf -and $gf.data) {
          $u2 = ''
          try { $u2 = [string]$gf.data.url } catch { }
          if (-not $u2) { try { $u2 = [string]$gf.data.file_url } catch { } }
          if ($u2 -and $u2 -match '^https?://') { $url = $u2; break }
          try {
            $fp2 = [string]$gf.data.file
            if ($fp2 -and (Test-Path $fp2)) { $localPath = $fp2; break }
          } catch { }
        }
      } catch { }
    }
  }
  # 回查原消息，看 segment 里有没有 url
  if (-not $url -and -not $localPath -and $msgId) {
    try {
      $gm2 = Api 'get_msg' @{ message_id = $msgId }
      if ($gm2 -and $gm2.data -and $gm2.data.message) {
        foreach ($seg2 in @($gm2.data.message)) {
          if ([string]$seg2.type -eq 'video' -and $seg2.data) {
            if ($seg2.data.url) { $url = [string]$seg2.data.url; break }
            if ($seg2.data.file -and (Test-Path ([string]$seg2.data.file))) { $localPath = [string]$seg2.data.file; break }
          }
        }
      }
    } catch { }
  }
  if ($url -and -not $localPath) {
    try {
      $tmpV = Join-Path $toolDir ('vid-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.mp4')
      $wc2 = New-Object System.Net.WebClient
      $wc2.Proxy = $null
      $wc2.DownloadFile($url, $tmpV)
      if ((Get-Item $tmpV).Length -gt 1024) { $localPath = $tmpV }
    } catch { }
  }
  if (-not $localPath) { return '（视频文件我拿不到，看不了画面）' }
  $vt = ''
  try { $vt = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'video-look.ps1') -Video $localPath 2>&1 | Out-String).Trim() } catch { }
  try { if ($localPath -like (Join-Path $toolDir 'vid-*.mp4')) { Remove-Item $localPath -Force -ErrorAction SilentlyContinue } } catch { }
  return $vt
}

function Get-ImageText([string]$rawMsg, $msgId, [int]$Max = 3, [switch]$NoVision, [switch]$Mood, [switch]$AskContent) {
  $out = @()
  $imgs = [regex]::Matches($rawMsg, '\[CQ:image,([^\]]+)\]')
  $done = 0
  foreach ($m in $imgs) {
    if ($done -ge $Max) { break }
    $attr = $m.Groups[1].Value
    # 2026-11-06 一张一张判：这段是表情包还是普通图片（普通图片一律走完整视觉描述）
    $segMood = ($attr -match 'summary=[^,\]]*(表情|emoji|sticker)')
    $file = ''
    $url = ''
    if ($attr -match 'file=([^,\]]+)') { $file = $matches[1] }
    if ($attr -match 'url=(https?://[^,\]]+)') { $url = ($matches[1] -replace '&amp;','&') }
    $localPath = ''

    # 1) file 本身就是本地路径
    if ($file) {
      if (Test-Path $file) { $localPath = $file }
      elseif (Test-Path (Join-Path $toolDir $file)) { $localPath = (Join-Path $toolDir $file) }
    }
    # 2) get_image 拿地址
    if (-not $url -and -not $localPath -and $file) {
      try {
        $gi = Api 'get_image' @{ file = $file }
        if ($gi -and $gi.data) {
          if ($gi.data.url) { $url = [string]$gi.data.url }
          elseif ($gi.data.file -and (Test-Path ([string]$gi.data.file))) { $localPath = [string]$gi.data.file }
        }
      } catch { }
    }
    # 3) get_msg 回查原消息
    if (-not $url -and -not $localPath -and $msgId) {
      try {
        $gm = Api 'get_msg' @{ message_id = $msgId }
        if ($gm -and $gm.data -and $gm.data.message) {
          foreach ($seg in @($gm.data.message)) {
            if ([string]$seg.type -eq 'image' -and $seg.data) {
              if ($seg.data.url) { $url = [string]$seg.data.url; break }
              if ($seg.data.file) {
                $fp = [string]$seg.data.file
                if (Test-Path $fp) { $localPath = $fp; break }
              }
            }
          }
        }
      } catch { }
    }
    # 4) 下载
    if ($url -and -not $localPath) {
      try {
        $tmp = Join-Path $toolDir ('img-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.tmp')
        $wc = New-Object System.Net.WebClient
        $wc.Proxy = $null
        $wc.DownloadFile($url, $tmp)
        # 按文件头判断真实格式（表情包多是 gif/webp，光看扩展名会喂错 mime）
        $hd = [System.IO.File]::ReadAllBytes($tmp)
        $ext2 = '.jpg'
        if ($hd.Length -ge 6 -and [System.Text.Encoding]::ASCII.GetString($hd, 0, 3) -eq 'GIF') { $ext2 = '.gif' }
        elseif ($hd.Length -ge 8 -and $hd[0] -eq 0x89 -and $hd[1] -eq 0x50) { $ext2 = '.png' }
        elseif ($hd.Length -ge 12 -and [System.Text.Encoding]::ASCII.GetString($hd, 0, 4) -eq 'RIFF' -and [System.Text.Encoding]::ASCII.GetString($hd, 8, 4) -eq 'WEBP') { $ext2 = '.webp' }
        $named = [System.IO.Path]::ChangeExtension($tmp, $ext2)
        Move-Item $tmp $named -Force
        $localPath = $named
      } catch { Say ('图片下载失败（' + [string]$url.Substring(0,[Math]::Min(80,[string]$url.Length)) + '）：' + $_.Exception.Message) }
    }
    if (-not $localPath -or -not (Test-Path $localPath)) { Say '图片没取到本地（下载/路径都失败），这条只带文字进去' }
    if ($localPath -and (Test-Path $localPath)) {
      # 图片描述缓存：同一张图（同一张表情/同一张照片）不重复花 OCR + 视觉的钱和时间
      $imgKey = ''
      try {
        $md5o = [System.Security.Cryptography.MD5]::Create()
        $imgKey = [System.BitConverter]::ToString($md5o.ComputeHash([System.IO.File]::ReadAllBytes($localPath))).Replace('-', '').ToLower()
        $md5o.Dispose()
      } catch { }
      $vcP = Join-Path $toolDir 'state\vision-cache.json'
      $vc = @{}
      if ($imgKey -and (Test-Path $vcP)) {
        try {
          $vcObj = [System.IO.File]::ReadAllText($vcP, (New-Object System.Text.UTF8Encoding($false))) | ConvertFrom-Json
          foreach ($pp in $vcObj.PSObject.Properties) { $vc[$pp.Name] = $pp.Value }
        } catch { }
      }
      $vcHit = $null
      if ($imgKey -and $vc.ContainsKey($imgKey)) {
        $vcHit = $vc[$imgKey]
        $hitO = ([string]$vcHit.o).Trim(); $hitV = ([string]$vcHit.v).Trim(); $hitM = ([string]$vcHit.m).Trim()
        # 2026-11-15 修：只有哨兵词「表情包」的旧缓存（o/v 全空）等于没看见，当没命中重新看图
        if ($hitM -match '^(表情包|表情|无法判断|不知道|看不清|识别不了)$') { $hitM = '' }
        if (-not $hitO -and -not $hitV -and -not $hitM) { $vcHit = $null }   # 空缓存/哨兵缓存当没命中
      }
      $ocrTxt = ''
      $visTxt = ''
      if ($vcHit) {
        $ocrTxt = [string]$vcHit.o
        $visTxt = [string]$vcHit.v
        $moodTxt = ''
        try { if ($vcHit.m) { $moodTxt = [string]$vcHit.m } } catch { }
        try { Say ('图片缓存命中 ' + $imgKey.Substring(0, 8)) } catch { }
      } else {
      $ocrTxt = ''
      try {
        $rawOcr = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'ocr.ps1') -Path $localPath 2>&1
        $dbgO = (($rawOcr -join ' ') -replace '\s+', ' ')
        if (([string]$dbgO).Trim()) { Say ('读字输出：' + $dbgO) }
        $txt = ($rawOcr | Where-Object { $_ -notmatch '^(At line|所在位置|CategoryInfo|FullyQualifiedErrorId|\+ )' }) -join ' '
        $txt = ([string]$txt) -replace '\s+', ' '
        $txt = [regex]::Replace($txt, '(?<=[\u4e00-\u9fa5])\s+(?=[\u4e00-\u9fa5])', '')
        $ocrTxt = $txt.Trim()
        if ($ocrTxt -match '^\d{1,3}$') { $ocrTxt = '' }
      } catch { }
      # 画面描述：只要填了 Key 就一定看一遍（别因为图里有字就不看画面）
      $visTxt = ''
      $vk2 = Join-Path $toolDir 'vision-key.txt'
      if ((-not $NoVision) -and (Test-Path $vk2) -and ((Get-Item $vk2).Length -gt 0)) {
        try {
          $visP = Join-Path $toolDir 'vision.ps1'
          if (Test-Path $visP) {
            if ($segMood) {
              $moodPrompt = '这是一个聊天表情包。不要描述画面内容、不要描述里面是谁，只用不超过 8 个字说他发这个表情是在表达什么情绪（例：在笑、无语、委屈、难过、生气、得意、撒娇、惊讶、敷衍、无奈、挑眉、加油）。判断不出来就只回：表情包。'
              $rawMood = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $visP -Path $localPath -Prompt $moodPrompt 2>&1
              $moodTxt = (($rawMood | Where-Object { $_ -notmatch '^(At line|所在位置|CategoryInfo|FullyQualifiedErrorId|\+ )' }) -join ' ')
              $moodTxt = ([string]$moodTxt) -replace '\s+', ' '
              $moodTxt = $moodTxt.Trim()
              $rawVis = ''
              # 2026-11-15 修「识别不了表情包」：mood 提示词教模型「判断不出来就只回：表情包」，
              # 可这个哨兵词是非空结果，走不进空值兜底——纯图无字的表情包她只拿到「表情：表情包」五个字，
              # 等于没看见（21:12 河下心现场实锤）。哨兵词一律当失败，退回完整描述
              if ((-not $moodTxt) -or ($moodTxt -match '^(表情包|表情|无法判断|不知道|看不清|识别不了)$')) {
                # 表情判断没给结果（模型抽风/缓存空）→ 退回完整描述，别让她只说没看清
                $rawVis = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $visP -Path $localPath 2>&1
              }
              if ($AskContent) {
                $rawVis = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $visP -Path $localPath 2>&1
              }
            } else {
              $rawVis = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $visP -Path $localPath 2>&1
            }
            $dbgV = (($rawVis -join ' ') -replace '\s+', ' ')
            if (([string]$dbgV).Trim()) { Say ('看图输出：' + $dbgV) } else { Say '看图没输出（先检查 vision-key.txt 是否被别的内容覆盖）' }
            $desc = ($rawVis | Where-Object { $_ -notmatch '^(At line|所在位置|CategoryInfo|FullyQualifiedErrorId|\+ )' }) -join ' '
            $desc = ([string]$desc) -replace '\s+', ' '
            $visTxt = $desc.Trim()
          }
        } catch { }
      }
      # 2026-11-06 别把「空结果」写进缓存，否则这张图以后永远命中空缓存 → 一直说「看不出内容」
      if ($imgKey -and (([string]$ocrTxt).Trim() -or ([string]$visTxt).Trim() -or ([string]$moodTxt).Trim())) {
        try {
          $vc[$imgKey] = @{ o = [string]$ocrTxt; v = [string]$visTxt; m = [string]$moodTxt; t = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
          $vKeys = @($vc.Keys | Sort-Object { [long]$vc[$_].t } -Descending)
          if ($vKeys.Count -gt 200) { for ($kk = 200; $kk -lt $vKeys.Count; $kk++) { $vc.Remove([string]$vKeys[$kk]) } }
          [System.IO.File]::WriteAllText($vcP, (ConvertTo-Json -InputObject $vc -Depth 5 -Compress), (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
      }
      }
      if ($segMood) {
        if ($moodTxt) { $out += ('表情：' + $moodTxt) }
        if ($visTxt) { $out += ('画面：' + $visTxt) }
      } elseif ($visTxt) { $out += ('画面：' + $visTxt) }
      if ($ocrTxt) { $out += ('图中的文字：' + $ocrTxt) }
      # 2026-11-06 图图「为什么一直读取桌面」：以前把她收到的图删了，她没路径就用 look 截了桌面
      if ($localPath) { $out += ('（这张图的本地文件：' + $localPath + '；要仔细看就用 look 工具把 path 填这个，别截屏）') }
    }
    $done++
  }
  if ($out.Count -gt 0) {
    $joined = ($out -join ' / ')
    if ($joined.Length -gt 400) { $joined = $joined.Substring(0, 400) + '…' }
    return $joined
  }
  return ''
}

function GetStickers {
  $r = Api 'fetch_custom_face' @{ count = 200 }
  if ($r -and $r.retcode -eq 0) { return @($r.data) }
  return @()
}

# 好友列表缓存（2026-10-28 加：好友私聊要回；10 分钟缓存一次）
$script:friendCache = @{ ids = $null; at = 0 }
$script:dmCooldown = @{}
function Get-FriendIds {
  $nowF = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  if ($script:friendCache.ids -and ($nowF - [long]$script:friendCache.at) -lt 600000) { return @($script:friendCache.ids) }
  $r = Api 'get_friend_list' @{}
  if ($r -and $r.retcode -eq 0 -and $r.data) {
    $ids = @(@($r.data) | ForEach-Object { [string]$_.user_id })
    $script:friendCache.ids = $ids
    $script:friendCache.at = $nowF
    Say ('好友列表已刷新：' + $ids.Count + ' 人')
    return $ids
  }
  if ($script:friendCache.ids) { return @($script:friendCache.ids) }
  return @()
}

# 2026-11-06 表情漏发计数（借鉴「大肥鱼」sticker-nudge）：连续几轮没发表情就提醒她一次
function Get-StickerStreakPath { return (Join-Path $toolDir 'state\sticker-streak.json') }
function Get-StickerStreak([string]$k) {
  try {
    $p = Get-StickerStreakPath
    if (-not (Test-Path $p)) { return 0 }
    $o = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $v = $o.PSObject.Properties[$k]
    if ($v) { return [int]$v.Value }
  } catch { }
  return 0
}
function Set-StickerStreak([string]$k, [int]$v) {
  try {
    $p = Get-StickerStreakPath
    $all = @{}
    if (Test-Path $p) {
      $o = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($pp in $o.PSObject.Properties) { $all[[string]$pp.Name] = [int]$pp.Value }
    }
    $all[$k] = $v
    $dir = Split-Path $p -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($p, ($all | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}
function Get-StickerNudge([string]$k) {
  if ((Get-StickerStreak $k) -ge 3) { return "`n【表情提醒】你已经连着三轮没发表情了，这轮挑一张接得上的发出去。" }
  return ''
}

function AskBrain([string]$text, [string]$chatKey = 'default', [string]$ownerFlag = '0', [string]$peer = '', [string]$note = '') {
  # 2026-11-11 00:20 记规矩：图图私聊「记规矩：xxx」→ 原文直传给大脑，不给她改写机会
  $ruleP0 = Join-Path $toolDir 'rule-in.txt'
  $ruleDelP0 = Join-Path $toolDir 'rule-del.txt'
  # 2026-11-14 10:22 修：safe-delete 守卫拦 Remove-Item 时抛的是终止性异常（-EA SilentlyContinue 拦不住），
  # 以前的裸 Remove-Item 会把 AskBrain 炸断 → 这条消息直接不回（图图 QQ 不回的根因）。所有清理一律 try/catch。
  try { Remove-Item $ruleP0 -Force -ErrorAction SilentlyContinue } catch { }
  try { Remove-Item $ruleDelP0 -Force -ErrorAction SilentlyContinue } catch { }
  try { if (Test-Path $ruleDelP0) { [System.IO.File]::WriteAllText($ruleDelP0, '', (New-Object System.Text.UTF8Encoding($false))) } } catch { }
  if ($ownerFlag -eq '1' -and $chatKey -eq 'private' -and $text -match '^\s*记规矩\s*[:：]\s*([\s\S]+)$') {
    $ruleTxt0 = ([string]$Matches[1]).Trim()
    if ($ruleTxt0 -match '^(删掉|删了|删除|去掉|忘掉|取消|不要)') {
      $delKw = ($ruleTxt0 -replace '^(删掉|删了|删除|去掉|忘掉|取消|不要)\s*','').Trim()
      [System.IO.File]::WriteAllText($ruleDelP0, $delKw, (New-Object System.Text.UTF8Encoding($false)))
    }
    elseif ($ruleTxt0) { [System.IO.File]::WriteAllText($ruleP0, $ruleTxt0, (New-Object System.Text.UTF8Encoding($false))) }
  }
  $inbox = Join-Path $toolDir 'inbox.txt'
  $script:brainLogP = Join-Path $toolDir 'brain-log.txt'
  $blPos = 0
  try { if (Test-Path $script:brainLogP) { $blPos = (Get-Item $script:brainLogP).Length } } catch { }

  try { Remove-Item $replyP -Force -ErrorAction SilentlyContinue } catch { }
  # 删除被守卫拦下时文件还在：清空它，防止读到上一轮的旧回复
  try { if (Test-Path $replyP) { [System.IO.File]::WriteAllText($replyP, '', (New-Object System.Text.UTF8Encoding($false))) } } catch { }
  $textForBrain = $text
  if ($chatKey -match '^g(\d+)$') {
    try {
      $gf0 = Join-Path $toolDir ('state\gctx-' + $Matches[1] + '.txt')
      if (Test-Path $gf0) {
        $ctxLines = @(Get-Content $gf0 -Encoding UTF8 | Where-Object { $_ -and $_.Trim() })
        if ($ctxLines.Count -gt 1) {
          $ctxLines = @($ctxLines[0..($ctxLines.Count - 2)])   # 最后一条是这次要回的，别重复
          if ($ctxLines.Count -gt 30) { $ctxLines = @($ctxLines[($ctxLines.Count - 30)..($ctxLines.Count - 1)]) }
          $textForBrain = '【群里刚才在聊（只读，别逐条回）】' + "`r`n" + ($ctxLines -join "`r`n") + "`r`n【现在要回的是下面这条】`r`n" + $text
        }
      }
    } catch { }
  }
  [System.IO.File]::WriteAllText($inbox, $textForBrain, (New-Object System.Text.UTF8Encoding($false)))
  $noteP = Join-Path $toolDir 'qnote.txt'
  try { Remove-Item $noteP -Force -ErrorAction SilentlyContinue } catch { }
  if ($note) { [System.IO.File]::WriteAllText($noteP, $note, (New-Object System.Text.UTF8Encoding($false))) }
  try {
    $argList = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $brainP + '" -TextFile "' + $inbox + '" -ChatKey ' + $chatKey + ' -Owner ' + $ownerFlag + ' -Peer ' + $peer + $(if ($note) { ' -NoteFile "' + $noteP + '"' } else { '' }) + $(if (Test-Path $ruleP0) { ' -RuleFile "' + $ruleP0 + '"' } else { '' }) + $(if (Test-Path $ruleDelP0) { ' -RuleDelFile "' + $ruleDelP0 + '"' } else { '' })
    # 2026-11-16 03:10 修串台：巡场/抖音循环也调 pet-brain 并写同一个 last-reply.txt，
    # 桥等超时后读到的是别人那轮的文本（02:56 把巡场「赞 4 / 评 12 / 荐 7」发进了私聊）。
    # 现在每次调用给一个独立回复文件（-OutFile），只读自己这份；超时直接判本轮不回。
    $replyOut = Join-Path $toolDir ('state\reply-' + [guid]::NewGuid().ToString('N') + '.txt')
    $argList = $argList + ' -OutFile "' + $replyOut + '"'
    $psi = Start-Process powershell -ArgumentList $argList -WindowStyle Hidden -PassThru
    $exited = $psi.WaitForExit(300000)
    if (-not $exited) {
      try { & taskkill /PID $psi.Id /T /F 2>&1 | Out-Null } catch { }
      Say ('大脑超时（300 秒）→ 回一句诚实话，别晾着他')
      try { if (Test-Path $replyOut) { Remove-Item $replyOut -Force -ErrorAction SilentlyContinue } } catch { }
      return '@@TIMEOUT@@'
    }
  } catch { Say ('启动大脑失败: ' + $_.Exception.Message) }
  try {
    if ($blPos -gt 0 -and (Test-Path $script:brainLogP)) {
      $fs = [System.IO.File]::Open($script:brainLogP, 'Open', 'Read', 'ReadWrite')
      try {
        if ($fs.Length -gt $blPos) {
          [void]$fs.Seek($blPos, 'Begin')
          $buf = [byte[]]::new([int]($fs.Length - $blPos))
          [void]$fs.Read($buf, 0, $buf.Length)
          $seg = [System.Text.Encoding]::UTF8.GetString($buf)
          $nT = ([regex]::Matches($seg, '工具: ')).Count
          if ($nT -gt 0) { $script:lastTurnTools += $nT; Say ('本轮工具调用：' + $nT + ' 个') }
        }
      } finally { $fs.Close() }
    }
  } catch { }

  # 2026-11-14 10:22 修（图图 QQ 不回的根因）：先读回复、再清理，且每笔删除单独 try/catch——
  # 以前 Remove-Item $inbox 被守卫拦炸断在 589 行，回复读都没读就丢了
  $replyTxt = ''
  if (Test-Path $replyOut) {
    try { $replyTxt = [System.IO.File]::ReadAllText($replyOut, [System.Text.Encoding]::UTF8).Trim() } catch { }
  }
  # 兜底：老路径（静默闸等提前退出的分支只写 last-reply.txt）仍可能留下内容，但只在本次没拿到回复时用
  if (-not $replyTxt -and (Test-Path $replyP)) {
    try { $replyTxt = [System.IO.File]::ReadAllText($replyP, [System.Text.Encoding]::UTF8).Trim() } catch { }
  }
  # 巡场动作回执（赞 N / 评 N / 荐 N）绝不该进私聊
  if ($replyTxt -match '^\s*赞\s*\d+' -and $replyTxt -match '评\s*\d+|荐\s*\d+') {
    Say ('拦下巡场回执（误入私聊）：' + $replyTxt.Substring(0, [Math]::Min(30, $replyTxt.Length)))
    $replyTxt = ''
  }
  foreach ($fp3 in @($inbox, $ruleP0, $ruleDelP0)) {
    try { if (Test-Path $fp3) { Remove-Item $fp3 -Force -ErrorAction SilentlyContinue } } catch { }
    try { if (Test-Path $fp3) { [System.IO.File]::WriteAllText($fp3, '', (New-Object System.Text.UTF8Encoding($false))) } } catch { }
  }
  try { if (Test-Path $replyP) { Remove-Item $replyP -Force -ErrorAction SilentlyContinue } } catch { }
  try { if (Test-Path $replyOut) { Remove-Item $replyOut -Force -ErrorAction SilentlyContinue } } catch { }
  return $replyTxt
}

# ---------- 戳一戳 ----------
$pokeGuard = @{}
function Notify-Owner([string]$msg) {
  # 2026-11-27 22:52 去掉 WScript.Popup 弹窗（图图在打游戏时动不动弹一个「鱼图发不出消息了」对话框，很烦）。
  # 失败信息只落 send-failed.flag（self-check 会展示）+ 桥接日志，不再弹任何前台窗口。
  try {
    [System.IO.File]::WriteAllText((Join-Path $toolDir 'send-failed.flag'), ((Get-Date -Format 'HH:mm:ss ') + $msg), (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
  try { Say ('发送失败：' + $msg) } catch { }
}
function HandlePoke($e) {
  $who = [long]$e.user_id
  # 只有戳的是她自己才理；别人之间互戳跟她无关
  $tgt = 0
  if ($e.target_id) { $tgt = [long]$e.target_id }
  if ($tgt -ne 0 -and $tgt -ne $selfId) { return }
  if ($who -eq $selfId) { return }
  $gid = if ($e.group_id) { [long]$e.group_id } else { 0 }
  if ($gid -eq 0 -and ($qq.targets -notcontains $who)) { return }
  $key = [string]$gid + '|' + [string]$who
  $prev = 0
  if ($pokeGuard.ContainsKey($key)) { $prev = [long]$pokeGuard[$key] }
  $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  if (($nowMs - $prev) -lt 5000) { return }
  $pokeGuard[$key] = $nowMs

  $mood = 60
  if (Test-Path $stateP) {
    try { $mood = [double](([System.IO.File]::ReadAllText($stateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).mood) } catch { }
  }
  Say ('被戳了 (mood ' + [int]$mood + ')')
  # 2026-12-06 22:10 图图要求：双击戳她，就一定要戳回去——不再按心情掷骰子。
  #   心情只影响回戳快慢（低心情慢半拍），不影响"回不回"。
  #   仍然只回"戳的是她"的事件（上面已按 target_id 过滤），别人互戳不掺和。
  $__delay = 250 + (Get-Random -Minimum 0 -Maximum 500)
  if ($mood -lt 40) { $__delay += 700 }
  Start-Sleep -Milliseconds $__delay
  if ($gid -gt 0) { Api 'group_poke' @{ group_id = $gid; user_id = $who } | Out-Null }
  else { Api 'friend_poke' @{ user_id = $who } | Out-Null }
  Say ('戳回去了（mood ' + [int]$mood + '，' + $__delay + 'ms）')
}

# ---------- 收一条事件 ----------
function Read-Event($ctx) {
  $reader = New-Object System.IO.StreamReader($ctx.Request.InputStream, [System.Text.Encoding]::UTF8)
  $raw = $reader.ReadToEnd()
  $reader.Close()
  $ctx.Response.StatusCode = 204
  $ctx.Response.Close()
  if (-not $raw) { return $null }
  try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

$stickers = @(GetStickers)
# ---------- 表情：按"意思"挑，不再纯随机 ----------
# 说明存在 sticker-meanings.json（由 make-sticker-meanings.ps1 生成）
$faceMean = @{}
$faceCat = @{}   # 2026-10-31 图图「发表情包发的不太对」：加人工情绪标签，挑表情更准
$faceMeanPath = Join-Path $toolDir 'sticker-meanings.json'
if (Test-Path $faceMeanPath) {
  try {
    $fmObj = [System.IO.File]::ReadAllText($faceMeanPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($fp in $fmObj.PSObject.Properties) {
      $faceMean[$fp.Name] = [string]$fp.Value.desc
      $cc = @($fp.Value.cat | Where-Object { $_ })
      if ($cc.Count -gt 0) { $faceCat[$fp.Name] = $cc }
    }
  } catch { }
}

# 情绪类别 → 关键词（命中哪个类别，就只在那个类别的表情里挑）
$stickerCats = @(
  @{ name = '笑';   want = '笑|哈哈|嘿嘿|嘻嘻|乐死|逗|梗|好笑|搞笑|沙雕|滑稽|笑死|噗|绝了|233|绷不住'; have = '笑|哈哈|乐|搞笑|滑稽|逗|笑容|开心|兴奋' },
  @{ name = '无语'; want = '无语|白眼|服了|行吧|算了|离谱|没辙|尴尬|沉默|汗|醉了|真行|我服'; have = '无语|白眼|尴尬|汗|沉默|无奈|服了|离谱' },
  @{ name = '烦';   want = '烦|气死|讨厌|过分|凭什么|怼|骂|怒|滚|别烦|烦人|受不了'; have = '生气|怒|凶|烦|鄙视|不爽|阴脸|发火' },
  @{ name = '难过'; want = '难过|哭|委屈|伤心|难受|失落|emo|心疼|想哭|呜呜|崩了|低落'; have = '哭|委屈|难过|伤心|泪|悲伤|眼红|低落' },
  @{ name = '累';   want = '累|困|睡|躺|歇|不想动|摆烂|没力气|熬夜|乏'; have = '困|睡|躺|累|瘫|慵懒|懒' },
  @{ name = '可爱'; want = '可爱|萌|抱抱|亲|贴贴|喜欢你|乖|宝贝|想你'; have = '可爱|萌|抱|亲|害羞|脸红了|心动|温柔' },
  @{ name = '惊讶'; want = '惊|震惊|吓|啊？|真的假的|我靠|不会吧|卧槽|天哪|竟然'; have = '惊|震惊|吓|呆|瞪|张大' },
  @{ name = '吃';   want = '吃|饭|饿|馋|好吃|夜宵|外卖|奶茶'; have = '吃|饭|饿|馋|美食|嚼' },
  @{ name = '傲娇'; want = '哼|才不|不理你|讨厌啦'; have = '哼|傲娇|生气|怒' },
  @{ name = '困惑'; want = '困惑|问号|为啥|怎么回事|不懂|懵|什么情况'; have = '困惑|问号|懵|呆|好奇' }
)

# ---------- 语义选表情（2026-11-05：本地 bge 向量，按"想表达的情绪"找图）----------
$script:stickerVec = @{}
function Get-EmbLocal([string]$text) {
  try {
    $body = @{ input = @($text) } | ConvertTo-Json -Compress
    $r = Invoke-RestMethod -Uri 'http://127.0.0.1:8088/v1/embeddings' -Method Post -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 4
    return @($r.data[0].embedding)
  } catch { return $null }
}
function Get-StickerSemanticTop([string]$text, [int]$k = 5) {
  if ($script:stickerVec.Count -eq 0) { return @() }
  $q = Get-EmbLocal $text
  if (-not $q -or $q.Count -lt 64) { return @() }
  $qa = 0.0
  foreach ($x in $q) { $qa += [double]$x * [double]$x }
  $qa = [Math]::Sqrt($qa)
  if ($qa -le 0) { return @() }
  $list = New-Object System.Collections.ArrayList
  foreach ($kd in $script:stickerVec.Keys) {
    $v = $script:stickerVec[$kd]
    if (-not $v -or $v.Count -ne $q.Count) { continue }
    $dot = 0.0; $nn = 0.0
    for ($i = 0; $i -lt $v.Count; $i++) {
      $vi = [double]$v[$i]
      $dot += $vi * [double]$q[$i]
      $nn += $vi * $vi
    }
    if ($nn -le 0) { continue }
    $s = $dot / ([Math]::Sqrt($nn) * $qa)
    [void]$list.Add([pscustomobject]@{ url = [string]$kd; score = $s })
  }
  return @($list | Sort-Object -Property score -Descending | Select-Object -First $k)
}

function Pick-Sticker([string]$replyText, [string]$scene = '', [string[]]$Avoid = @()) {
  # 2026-10-28 图图：「她发表情包有时候不合时宜」——不再"没匹配就随机抽一张"。
  # 2026-10-31 她自己的库也参与挑（收到的表情包会存进来）
  $libPool = @()
  foreach ($it in $script:stickerLib) {
    $cc = @($it.cat)
    if ($it.file -and $cc.Count -gt 0) { $libPool += [pscustomobject]@{ file = [string]$it.file; desc = [string]$it.desc; cat = $cc } }
  }
  if ($stickers.Count -eq 0 -and $libPool.Count -eq 0) { return $null }
  if ($faceMean.Count -eq 0 -and $libPool.Count -eq 0) { return $null }

  # 2026-11-06 图图：「说吃饭发了个拿法杖的」——点名要某个场景时，先在描述里硬过滤场景词
  if ($scene) {
    $sceneMap = @(
      @{ k = '吃|饭|筷|碗|餐|外卖|夜宵|好吃|喝粥'; r = '吃|饭|筷|碗|餐|外卖|夜宵|夹起|夹着|端着碗|扒饭|喝粥' },
      @{ k = '喝|水|杯|奶茶|咖啡|饮料'; r = '喝|水|杯|茶|咖啡|饮' },
      @{ k = '睡|床|枕|被|困|觉'; r = '睡|床|枕|被|困|觉' },
      @{ k = '猫|喵'; r = '猫|喵' },
      @{ k = '狗|汪'; r = '狗|汪' },
      @{ k = '鱼|鲸'; r = '鱼|鲸' }
    )
    $sceneRe = ''
    foreach ($sm in $sceneMap) { if ($scene -match $sm.k) { $sceneRe = $sm.r; break } }
    if ($sceneRe) {
      $hit = @()
      foreach ($s in $stickers) {
        $dsc = [string]$faceMean[$s]
        if ($dsc -and ($dsc -match $sceneRe)) { $hit += $s }
      }
      foreach ($it in $libPool) { if ($it.desc -and ($it.desc -match $sceneRe)) { $hit += $it.file } }
      if ($hit.Count -gt 0) {
        $strong = @()
        foreach ($it2 in $hit) {
          $d2 = [string]$faceMean[$it2]
          if (-not $d2) { foreach ($lp in $libPool) { if ($lp.file -eq $it2) { $d2 = [string]$lp.desc } } }
          if ($d2 -match '吃|饭|筷|碗|餐|夹起|夹着|端着碗|扒饭|喝粥') { $strong += $it2 }
        }
        $pool2 = if ($strong.Count -gt 0) { $strong } else { $hit }
        if ($Avoid.Count -gt 0) { $pool2 = @($pool2 | Where-Object { $Avoid -notcontains $_ }) }
        Say ('按场景挑图（' + $sceneRe + '）：' + $pool2.Count + ' 张可选（强匹配 ' + $strong.Count + '）')
        # 2026-11-06 图图「哪像吃饭的了」：在候选里用语义向量挑最像的，不再随机
        $picked = $null
        try {
          foreach ($cd in @(Get-StickerSemanticTop $scene 10 | Where-Object { $_.score -ge 0.55 })) {
            if ($Avoid -contains [string]$cd.url) { continue }
            if ($pool2 -contains [string]$cd.url) { $picked = [string]$cd.url; break }
          }
        } catch { }
        if (-not $picked) { $picked = $pool2[(Get-Random -Minimum 0 -Maximum $pool2.Count)] }
        Say ('按场景语义挑中最像的一张（' + $scene + '）')
        return $picked
      }
      # 库里没有对得上的图 → 现场画一张（图图点名要吃饭/喝水这类场景时，比乱发强）
      Say ('点名场景「' + $scene + '」库里没有 → 现场画一张')
      $drawP = Join-Path $toolDir 'draw-image.ps1'
      if (Test-Path $drawP) {
        $num = $script:stickerDrawIdx + 1
        $script:stickerDrawIdx = $num
        $lastDraw = Join-Path $toolDir ('generated\stk-' + $num + '.png')
        try {
          $pr = 'Q版可爱的蓝发女仆，正在' + $scene + '，表情生动，浅色背景，二次元卡通表情包风格'
          & powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $drawP -Prompt $pr -OutFile $lastDraw | Out-Null
          if (Test-Path $lastDraw) {
            Say ('现场画好了一张（' + $scene + '）')
            return $lastDraw
          }
        } catch { Say ('现场画失败：' + $_.Exception.Message) }
      }
      return $null
    }
  }
  # 1) 她这句话命中某类情绪 → 只在该类里挑
  $cat = $null
  foreach ($c in $stickerCats) {
    if ($replyText -match $c.want) { $cat = $c; break }
  }
  if ($cat) {
    $pool = @()
    # 1a) 先用人工情绪标签精确匹配
    foreach ($s in $stickers) {
      $cc = $faceCat[$s]
      if ($cc -and ($cc -contains $cat.name)) { $pool += $s }
    }
    # 1b) 标签没匹配到 → 退回旧的外形描述关键词
    if ($pool.Count -eq 0) {
      foreach ($s in $stickers) {
        $dsc = [string]$faceMean[$s]
        if ($dsc -and ($dsc -match $cat.have)) { $pool += $s }
      }
    }
    if ($pool.Count -eq 0 -and $libPool.Count -gt 0) {
      foreach ($it in $libPool) { if ($it.cat -contains $cat.name) { $pool += $it.file } }
    }
    if ($Avoid.Count -gt 0) { $pool = @($pool | Where-Object { $Avoid -notcontains $_ }) }
    if ($pool.Count -gt 0) {
      # 同类里也别随机：按语义挑跟她这句话最贴的
      $pk = $null
      try {
        foreach ($cd2 in @(Get-StickerSemanticTop $replyText 8 | Where-Object { $_.score -ge 0.55 })) {
          if ($pool -contains [string]$cd2.url) { $pk = [string]$cd2.url; break }
        }
      } catch { }
      if (-not $pk) { $pk = $pool[(Get-Random -Minimum 0 -Maximum $pool.Count)] }
      return $pk
    }
  }
  # 1c) 语义兜底：标签没命中就用向量找最接近的（门槛 0.62，2026-11-06 图图说乱发表情 0.55→0.62）
  try {
    $safeSemRe = '可爱|萌|开心|笑|微笑|挥手|打招呼|愉快|高兴|点头|比心|庆祝|加油|耶|欢呼|眨眼|wink|鼓掌|拥抱|期待|害羞|爱|赞|困|累|摸|乖'
    $badSemRe  = '刀|血|死|杀|枪|怒|凶|骂|滚|鄙视|嘲讽|中指|擦边|黄|裸|悲伤|哭|泪|绝望|病|毒|恐怖|诡异'
    foreach ($cand in @(Get-StickerSemanticTop $replyText 5 | Where-Object { $_.score -ge 0.58 })) {
      if ($cand.score -lt 0.62) { break }
      if ($Avoid -contains [string]$cand.url) { continue }
      $dsc0 = [string]$faceMean[$cand.url]
      $cats0 = @($faceCat[$cand.url])
      $okCat = ($cats0.Count -gt 0) -and (@($cats0 | Where-Object { $safeSemRe -match $_ }).Count -gt 0)
      $okDesc = ($dsc0 -and ($dsc0 -match $safeSemRe) -and -not ($dsc0 -match $badSemRe))
      if ($cand.url -and ($okCat -or $okDesc)) { return $cand.url }
    }
  } catch { }

  # 2) 没匹配 → 只在"温和通用"的表情里挑；一张合适的都没有就干脆不发
  $safeRe = '可爱|萌|开心|笑|微笑|微笑|挥手|打招呼|愉快|高兴|点头|比心|庆祝|加油|耶|欢呼|眨眼|wink|鼓掌|拥抱|期待'
  $badRe  = '刀|血|死|杀|枪|怒|凶|骂|滚|鄙视|嘲讽|中指|擦边|黄|裸|悲伤|哭|泪|绝望|病|毒|恐怖|诡异'
  $pool = @()
  foreach ($s in $stickers) {
    $cc = $faceCat[$s]
    if ($cc -and (($cc -contains '可爱') -or ($cc -contains '笑') -or ($cc -contains '耶') -or ($cc -contains '赞') -or ($cc -contains '开心') -or ($cc -contains '招呼'))) { $pool += $s; continue }
    $dsc = [string]$faceMean[$s]
    if ($dsc -and ($dsc -match $safeRe) -and -not ($dsc -match $badRe)) { $pool += $s }
  }
  foreach ($it in $libPool) {
    if (($it.cat -contains '可爱') -or ($it.cat -contains '笑') -or ($it.cat -contains '耶') -or ($it.cat -contains '赞') -or ($it.cat -contains '开心') -or ($it.cat -contains '招呼')) { $pool += $it.file; continue }
  }
  if ($Avoid.Count -gt 0) { $pool = @($pool | Where-Object { $Avoid -notcontains $_ }) }
  if ($pool.Count -gt 0) { return $pool[(Get-Random -Minimum 0 -Maximum $pool.Count)] }
  return $null
}

# ---------- 她自己的表情库（2026-10-31 图图：「自己也能存表情包」）----------
$script:stickerLib = @()
$script:stickerLibPath = Join-Path $toolDir 'sticker-lib\sticker-lib.json'
function Load-StickerLib {
  $script:stickerLib = @()
  try {
    if (Test-Path $script:stickerLibPath) {
      $rawLib = [System.IO.File]::ReadAllText($script:stickerLibPath, [System.Text.Encoding]::UTF8)
      if ($rawLib.Trim()) { $script:stickerLib = @($rawLib | ConvertFrom-Json) }
    }
  } catch { }
  if ($null -eq $script:stickerLib) { $script:stickerLib = @() }
}
Load-StickerLib

# 加载表情语义向量（state\sticker-vectors.json，由 sticker-index.py build 生成）
try {
  $vecP = Join-Path $toolDir 'state\sticker-vectors.json'
  if (Test-Path $vecP) {
    $rawVec = [System.IO.File]::ReadAllText($vecP, [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($o in $rawVec) {
      if ($o.url -and $o.v) { $script:stickerVec[[string]$o.url] = $o.v }
    }
    Say ('表情向量加载 ' + $script:stickerVec.Count + ' 张')
  }
} catch { }
$groupCooldown = @{}   # 2026-10-31 19:48 补回：sticker-lib 补丁误删了这一行，导致群消息全崩

function Get-LibCatByDesc([string]$d) {
  $c = @()
  if ($d -match '哭|泪|委屈|难过|伤心|低落') { $c += '难过' }
  if ($d -match '生气|怒|凶|烦|不爽|鄙视') { $c += '烦' }
  if ($d -match '无语|尴尬|汗|沉默|无奈|白眼') { $c += '无语' }
  if ($d -match '惊|震惊|吓|呆|瞪') { $c += '惊讶' }
  if ($d -match '笑|哈哈|乐|开心|搞笑|滑稽') { $c += '笑' }
  if ($d -match '困|睡|躺|累|瘫|懒') { $c += '累' }
  if ($d -match '吃|饭|饿|馋|美食|嚼') { $c += '吃' }
  if ($d -match '可爱|萌|抱|亲|害羞|心动|温柔') { $c += '可爱' }
  if ($c.Count -eq 0) { $c += '通用' }
  return $c
}
function Save-StickerToLib([string]$raw, [string]$desc) {
  try {
    if (-not $raw) { return }
    $u = ''
    if ($raw -match 'url=(https?://[^,\]\s]+)') { $u = $matches[1] -replace '&amp;', '&' }
    if (-not $u) { return }
    if ($u -notmatch 'qq_expression|gchat\.qpic\.cn') { return }
    foreach ($it in $script:stickerLib) { if ([string]$it.url -eq $u) { return } }
    $dayP = Join-Path $toolDir 'state\sticker-lib-day.json'
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $dayN = 0
    try {
      if (Test-Path $dayP) {
        $dj = [System.IO.File]::ReadAllText($dayP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([string]$dj.date -eq $today) { $dayN = [int]$dj.n }
      }
    } catch { }
    if ($dayN -ge 30) { return }
    $dir = Join-Path $toolDir 'sticker-lib\recv'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $sha = [System.Security.Cryptography.SHA1]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($u)))).Replace('-', '').Substring(0, 16).ToLower()
    $ext = '.jpg'
    if ($u -match '\.(png|gif|webp)') { $ext = '.' + $matches[1] }
    $file = Join-Path $dir ('st-' + $hash + $ext)
    if (Test-Path $file) { return }
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add('User-Agent', 'Mozilla/5.0')
    $wc.DownloadFile($u, $file)
    if (-not (Test-Path $file)) { return }
    $fsz = (Get-Item $file).Length
    if ($fsz -lt 8000 -or $fsz -gt 6291456) { Remove-Item $file -Force -ErrorAction SilentlyContinue; return }
    $cats = Get-LibCatByDesc $desc
    $script:stickerLib = @($script:stickerLib) + @([pscustomobject]@{ file = $file; url = $u; desc = $desc; cat = @($cats); source = 'recv'; addedAt = (Get-Date).ToString('s') })
    $json = $script:stickerLib | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText($script:stickerLibPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($dayP, ('{"date":"' + $today + '","n":' + ($dayN + 1) + '}'), (New-Object System.Text.UTF8Encoding($false)))
    Say ('表情库存了一张（共 ' + $script:stickerLib.Count + ' 张）')
  } catch { }
}

$script:lastStickerAt = @{}   # 每个会话上次发表情的时间（毫秒），防止连着发
$pendingAR = $null
# 群里"先发图、再@她"的常见玩法：记下最近一张图，等下人家 @她 时能看到
$imgCache = @{}
$vidCache = @{}   # 群里最近发的视频：等下他 @ 她说"这个视频"时能看见

# 攒批时"读到但不属于当前这个对话"的事件先放这儿，处理完手上的再挨个处理
$backlog = New-Object System.Collections.ArrayList

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$port/")
# NapCat 那个 HTTP 客户端还指着老端口 3240（配置改过、进程没重载），这里两个端口一起收
try { $listener.Prefixes.Add("http://127.0.0.1:3512/") } catch { }
try { $listener.Prefixes.Add("http://127.0.0.1:3240/") } catch { }
# 2026-12-08 10:08 图图问「为什么不接收信息了」：NapCat 上报的是 3507，而桥接只听 3795/3512/3240
# → 今天 09:53 重启后所有消息 ECONNREFUSED 127.0.0.1:3507，一条都没进来。补上 3507。
try { $listener.Prefixes.Add("http://127.0.0.1:3507/") } catch { }
try { $listener.Start() } catch {
  Say ('端口 ' + $port + ' 被占用，退出')
  exit 1
}
Say ('桥接启动 :' + $port + ' 机器人 ' + $selfId + ' 表情 ' + $stickers.Count + ' 个（懂 ' + $faceMean.Count + ' 个）')
# 2026-11-07 图图：掉线期间别人发的私信会漏。启动后补收一次（后台跑，不挡收消息）
try {
  $cuCmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File D:\dsh-pet-tools\pet-catchup.ps1'
  ([wmiclass]'Win32_Process').Create($cuCmd) | Out-Null
  Say '补收：已派出去查掉线期间的私信'
} catch { Say ('补收派出失败: ' + $_.Exception.Message) }

while ($true) {
  try {
    # ---- 先等到一条消息（全程只保持一个挂起请求，避免堵死队列）----
    $ev = $null
    if ($backlog.Count -gt 0) {
      $ev = $backlog[0]
      $backlog.RemoveAt(0)
    } else {
      if (-not $pendingAR) { $pendingAR = $listener.BeginGetContext($null, $null) }
      if (-not $pendingAR.AsyncWaitHandle.WaitOne(800)) {
        # 没新消息：顺手看看她后台唱的歌合成好没有（2026-10-31 加）
        try { Send-PendingSong } catch { }
        continue
      }
      $ctx = $listener.EndGetContext($pendingAR)
      $pendingAR = $null

      $ev = Read-Event $ctx
    }
    if (-not $ev) { continue }
    # 到达即记录：用来查"到底有没有收到"
    try {
      Say ('收到事件 ' + $ev.post_type + '/' + $ev.message_type + ' 来自' + $ev.user_id)
    $evAge = 0
    try { if ($ev.time) { $evAge = [DateTimeOffset]::Now.ToUnixTimeSeconds() - [long]$ev.time } } catch { }
    if ($ev.post_type -eq 'message' -and $evAge -gt 600) { Say ('过期事件跳过（' + $evAge + ' 秒前）：' + [string]$ev.raw_message); continue }
    # 收到即标记已读：否则看这个号的 QQ 客户端里，好友/群消息会一直挂红点
    if ($ev.post_type -eq 'message') {
      try {
        if ([string]$ev.message_type -eq 'group') { $null = Api 'mark_group_msg_as_read' @{ group_id = [long]$ev.group_id } }
        else { $null = Api 'mark_private_msg_as_read' @{ user_id = [long]$ev.user_id } }
      } catch { }
    }
    # 2026-12-07 23:52 图图：她在群里看不见别人之间的对话（只收「对她说的」）→ 每个群留最近 30 条只读背景
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'group') {
      try {
        $gid0 = [string]$ev.group_id
        if ($gid0) {
          $nick0 = ''
          try { $nick0 = ([string]$ev.sender.card).Trim(); if (-not $nick0) { $nick0 = ([string]$ev.sender.nickname).Trim() } } catch { }
          if (-not $nick0) { $nick0 = [string]$ev.user_id }
          $body0 = [string]$ev.raw_message
          $body0 = [regex]::Replace($body0, '\[CQ:[^\]]+\]', '')
          $body0 = ($body0 -replace '\s+', ' ').Trim()
          if ($body0.Length -gt 100) { $body0 = $body0.Substring(0, 100) }
          if ($body0) {
            $gcf0 = Join-Path $toolDir ('state\gctx-' + $gid0 + '.txt')
            [System.IO.File]::AppendAllText($gcf0, ($nick0 + ': ' + $body0 + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
          }
        }
      } catch { }
    }
    # 2026-12-06 图图批准（F8）：主人一发私聊就落时间戳，给 pet-life 判「有人理她」用。
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'private') {
      try {
        $__ownerIds = @()
        try { $__ownerIds = @($qq.targets | ForEach-Object { [long]$_ }) } catch { }
        if ($__ownerIds -contains [long]$ev.user_id) {
          [System.IO.File]::WriteAllText((Join-Path $toolDir 'state\last-owner-msg.txt'), ([DateTimeOffset]::Now.ToUnixTimeMilliseconds().ToString()), (New-Object System.Text.UTF8Encoding($false)))
        }
      } catch { }
    }
    # ---- 私信总闸（2026-11-07 01:20 图图：按开关，她就从现在开始不回所有私信；不按就照常回）----
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'private') {
      $dmFlag = Join-Path $toolDir 'state\dm-off.flag'
      if (Test-Path $dmFlag) {
        $dmTxt = [string]$ev.raw_message
        $isOwnerDm = ([string]$ev.user_id -eq '1000000001')
      if ($isOwnerDm -and ($dmTxt -match '私信开|开私信|解除静音|可以回了')) {
          try { Remove-Item $dmFlag -Force -ErrorAction SilentlyContinue } catch { }
          try { SendMsg 0 ([long]$ev.user_id) '好，私信恢复正常，我在。' } catch { }
          Say '私信总闸：已打开'
        } else {
          Say ('私信总闸关着 → 这条不回（' + $dmTxt.Substring(0, [Math]::Min(20, $dmTxt.Length)) + '）')
        }
        continue
      }
    }
            # ---- 鱼友专属静默（2026-11-09 图图：只对那两条鱼；其他人说晚安还是要回）----
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'private') {
      try {
        $fishIds = @()
        $fp2 = Join-Path $toolDir 'state\fish-limit.json'
        if (Test-Path $fp2) { $fj2 = [System.IO.File]::ReadAllText($fp2, [Text.Encoding]::UTF8) | ConvertFrom-Json; $fishIds = @($fj2.users.PSObject.Properties.Name) }
        if ($fishIds -contains [string]$ev.user_id) {
          $pfTxt = ([string]$ev.raw_message -replace '\[CQ:[^\]]+\]', '').Trim()
          if ($pfTxt.Length -gt 0 -and $pfTxt.Length -le 3 -and $pfTxt -match '^(嗯|哦|好|行|收到|知道了|好吧|好呀|嗯嗯|行吧|可以|没事|随你|那正好|ok|OK)[。！？!?~～]*$') {
            Say ('[short-ack] 鱼友只回「' + $pfTxt + '」→ 不回')
            continue
          }
          if ($pfTxt.Length -gt 0 -and $pfTxt.Length -le 40 -and $pfTxt -notmatch '[?？]' -and $pfTxt -match '(先这样|回头聊|回头说|下次聊|改天聊|我去忙|我先忙|去忙了|干活去了|睡觉了|睡了|晚安|拜拜|886|不聊了|晚点说|晚点聊|先撤|撤了)') {
            Say ('[close] 鱼友在收尾 → 不回：' + $pfTxt)
            continue
          }
        }
      } catch { }
    }
    # ---- 不回名单（2026-11-09 图图：让某些人别回了）----
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'private') {
      try {
        $blkP = Join-Path $toolDir 'state\dm-block.json'
        if (Test-Path $blkP) {
          $blk = [System.IO.File]::ReadAllText($blkP, [Text.Encoding]::UTF8) | ConvertFrom-Json
          $blkQq = [string]$ev.user_id
          if ($blk.on -and $blk.users.PSObject.Properties.Name -contains $blkQq) {
            Say ('[dm-block] ' + [string]$blk.users.$blkQq + ' 在不回名单 → 不回')
            continue
          }
        }
      } catch { }
    }
# ---- 鱼友私聊限流（2026-11-09 图图：那两条鱼只在谷期聊、每天 100 条以内）----
    if ($ev.post_type -eq 'message' -and [string]$ev.message_type -eq 'private') {
      try {
        $fishCfgP = Join-Path $toolDir 'state\fish-limit.json'
        if (Test-Path $fishCfgP) {
          $fishCfg = [System.IO.File]::ReadAllText($fishCfgP, [Text.Encoding]::UTF8) | ConvertFrom-Json
          $fishQq = [string]$ev.user_id
          if ($fishCfg.on -and $fishCfg.users.PSObject.Properties.Name -contains $fishQq) {
            # 2026-11-12 支持每人单独额度：users 值可以是名字（沿用全局），也可以是 {name, perDay, window}
            $uCfg = $fishCfg.users.$fishQq
            $uPerDay = [int]$fishCfg.perDay
            $uWin = @($fishCfg.window)
            if ($uCfg -is [string]) {
              $fishName = [string]$uCfg
            } else {
              $fishName = [string]$uCfg.name
              try { if ($null -ne $uCfg.perDay) { $uPerDay = [int]$uCfg.perDay } } catch { }
              try { if ($null -ne $uCfg.window) { $uWin = @($uCfg.window) } } catch { }
            }
            $nowT = Get-Date
            $inWin = $false
            foreach ($w in $uWin) {
              $s = [datetime]::ParseExact([string]$w[0], 'HH:mm', $null)
              $e = [datetime]::ParseExact([string]$w[1], 'HH:mm', $null)
              $ts = $nowT.Date.AddHours($s.Hour).AddMinutes($s.Minute)
              $te = $nowT.Date.AddHours($e.Hour).AddMinutes($e.Minute)
              if ($te -le $ts) { if ($nowT -ge $ts -or $nowT -lt $te) { $inWin = $true } }
              elseif ($nowT -ge $ts -and $nowT -lt $te) { $inWin = $true }
            }
            $qP = Join-Path $toolDir ('state\fish-quota-' + $fishQq + '.json')
            $qd = @{ date = $nowT.ToString('yyyy-MM-dd'); count = 0 }
            if (Test-Path $qP) { try { $tmp = [System.IO.File]::ReadAllText($qP, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ([string]$tmp.date -eq $qd.date) { $qd.count = [int]$tmp.count } } catch { } }
            $limit = $uPerDay
            if (-not $inWin) {
              Write-Host ('[fish-limit] ' + $fishName + ' 非谷期 → 不回')
              continue
            }
            if ($qd.count -ge $limit) {
              Write-Host ('[fish-limit] ' + $fishName + ' 今天已 ' + $qd.count + '/' + $limit + ' 条 → 不回')
              continue
            }
            $qd.count = $qd.count + 1
            [System.IO.File]::WriteAllText($qP, ($qd | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
            Write-Host ('[fish-limit] ' + $fishName + ' 今天第 ' + $qd.count + '/' + $limit + ' 条（允许）')
          }
        }
      } catch { }
    }
    try {
      if ($ev.post_type -eq 'message' -and (@($qq.targets) -contains [long]$ev.user_id)) {
        [System.IO.File]::WriteAllText((Join-Path $toolDir 'last-his-msg.txt'), [string][DateTimeOffset]::Now.ToUnixTimeMilliseconds(), (New-Object System.Text.UTF8Encoding($false)))
      }
    } catch { }
      $dbg = ''
      if ($ev.post_type -eq 'notice') { $dbg = [string]$ev.notice_type + '/' + [string]$ev.sub_type }
      else { $dbg = ([string]$ev.raw_message) }
      if ($dbg.Length -gt 40) { $dbg = $dbg.Substring(0,40) }
      Say ('  -> ' + $dbg)
    } catch { }

    # 群里有人发图 → 第一时就记下（放在所有过滤之前），等下他 @ 她说"这个"时能看见
    if ($ev.post_type -eq 'message' -and $ev.message_type -eq 'group' -and ([string]$ev.raw_message -match '\[CQ:image,')) {
      try { $imgCache[[string]$ev.group_id + '|' + [string]$ev.user_id] = @{ raw = [string]$ev.raw_message; id = $ev.message_id; ts = [DateTime]::UtcNow } } catch { }
    }
    if ($ev.post_type -eq 'notice' -and $ev.notice_type -eq 'notify' -and $ev.sub_type -eq 'poke') {
      HandlePoke $ev
      continue
    }
    if ($ev.post_type -ne 'message' -and $ev.post_type -ne 'request') { continue }

    # ---- 群邀请：别人拉她进群，先问图图 ----
    if ($ev.post_type -eq 'request' -and $ev.request_type -eq 'group') {
      $gid2 = [long]$ev.group_id
      $cmt2 = [string]$ev.comment
      Say ('群邀请 群' + $gid2 + ' 留言: ' + $cmt2)
      $rqP2 = Join-Path $toolDir 'pending-requests.json'
      $list3 = @()
      if (Test-Path $rqP2) { try { $list3 = @([System.IO.File]::ReadAllText($rqP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { } }
      $list3 += @{ flag = [string]$ev.flag; group_id = $gid2; type = 'group'; comment = $cmt2; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
      [System.IO.File]::WriteAllText($rqP2, (ConvertTo-Json -InputObject @($list3) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
      $msg2 = '有人拉我进群（群号 ' + $gid2 + '）'
      if ($cmt2) { $msg2 += "`n留言：" + $cmt2 }
      $msg2 += "`n要进吗？回我一句「同意」或「拒绝」。"
      SendMsg 0 ([long]$qq.targets[0]) $msg2 | Out-Null
      continue
    }
    # ---- 好友申请：转给图图决定 ----
    if ($ev.post_type -eq 'request') {
      $nick = 'QQ 用户'
      try {
        $u = Api 'get_stranger_info' @{ user_id = [long]$ev.user_id }
        if ($u -and $u.data -and $u.data.nickname) { $nick = [string]$u.data.nickname }
      } catch { }
      $cmt = [string]$ev.comment
      Say ('好友申请 来自 ' + $nick + '(' + $ev.user_id + ') 留言: ' + $cmt)
      # ---- 自动通过好友（策略在 friend-policy.json）----
      try {
        $polP2 = Join-Path $toolDir 'friend-policy.json'
        $autoAccept = $true
        if (Test-Path $polP2) {
          $pol = [System.IO.File]::ReadAllText($polP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          if ($null -ne $pol.auto) { $autoAccept = [bool]$pol.auto }
        }
        if ($autoAccept) {
          try {
            $null = Api 'set_friend_add_request' @{ flag = [string]$ev.flag; approve = $true }
            Say ('自动通过好友 ' + $nick + '(' + $ev.user_id + ')')
            $note = '加了个人：' + $nick + '（' + $ev.user_id + '）'
            if ($cmt) { $note += "，他说：" + $cmt }
            try { SendMsg 0 ([long]$qq.targets[0]) $note | Out-Null } catch { }
            try {
              $histP2 = Join-Path $toolDir 'people.json'
              $ppl = @{}
              if (Test-Path $histP2) { try { $ppl = [System.IO.File]::ReadAllText($histP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { } }
              $key2 = 'qq' + $ev.user_id
              $ppl | Add-Member -NotePropertyName $key2 -NotePropertyValue @{ name = $nick; group = 'private'; count = 1 } -Force
              [System.IO.File]::WriteAllText($histP2, (ConvertTo-Json -InputObject $ppl -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
            continue
          } catch {
            Say ('自动通过失败，转人工: ' + $_.Exception.Message)
          }
        }
      } catch { }

      $rqP = Join-Path $toolDir 'pending-requests.json'
      $list = @()
      if (Test-Path $rqP) { try { $list = @([System.IO.File]::ReadAllText($rqP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { } }
      $list += @{ flag = [string]$ev.flag; user_id = [long]$ev.user_id; nickname = $nick; comment = $cmt; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
      [System.IO.File]::WriteAllText($rqP, (ConvertTo-Json -InputObject @($list) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
      $msg = '有人加你好友：' + $nick + '（' + $ev.user_id + '）'
      if ($cmt) { $msg += "`n留言：" + $cmt }
      $msg += "`n要同意吗？回我一句「同意」或「拒绝」就行。"
      SendMsg 0 ([long]$qq.targets[0]) $msg | Out-Null
      continue
    }


    # 点名判定（静音豁免/快速丢弃/攒批都用）——2026-10-27 加：被 @ 或别人「回复她那条」都算对她说
    $rawEarly = [string]$ev.raw_message
    $atEarly = ($rawEarly -match ('\[CQ:at,qq=' + $selfId + '(?:,|\])'))
    $replyToMeEarly = $false
    if (-not $atEarly -and ($rawEarly -match '\[CQ:reply,id=(-?\d+)\]')) {
      try { $replyToMeEarly = $script:selfSentIds.Contains([string]$matches[1]) } catch { }
    }
    # 2026-10-27 加：手打的「@鱼图」也认（QQ 里手打 @ 不会变成 CQ 码）；图图本人在群里说话也算对她说
    $literalAtEarly = ($rawEarly -match '[@＠]\s*鱼图')
    $directedEarly = ($atEarly -or $replyToMeEarly -or $literalAtEarly)

    # 群规则（唯一出口 group-mode.ps1）：quiet=一句都不回；free=全回；默认只有被点名才回
    # 2026-10-27 简化：静音群不再有「被点名也回」的特例，静音就是一句都不回
    $gmQuiet = $false
    $gmFree = $false
    if ($ev.message_type -eq 'group') {
      $lightJoin = $false
      try {
        $gmQuiet = [bool](GM-IsQuiet $toolDir ([string]$ev.group_id))
        $gmFree  = [bool](GM-IsFree  $toolDir ([string]$ev.group_id))
      } catch { }
      # 2026-11-16 10:58 图图：鼓瑟琴声群开着静音，他让「去摸摸陌阳正午」整条被静默丢掉 → 她连他在群里说的话都听不见。
      # 改成：静音只静「群友」，主人（$qq.targets[0]）在静音群里照常处理；群友的消息仍不回，但每 10 分钟记一条日志（别无声无息）。
      if ($gmQuiet) {
        $qOwnerId = [string]$qq.targets[0]
        if ([string]$ev.user_id -ne $qOwnerId) {
          $nowQ = Get-Date
          $qKey = 'quiet|' + [string]$ev.group_id
          $lastQ = $null
          if ($script:cmdSkipLog.ContainsKey($qKey)) { $lastQ = $script:cmdSkipLog[$qKey] }
          if (-not $lastQ -or (($nowQ - $lastQ).TotalSeconds -gt 600)) {
            $script:cmdSkipLog[$qKey] = $nowQ
            Say ('群' + [string]$ev.group_id + ' 静音中 → 群友消息不回（会话仍可被主人触发）')
          }
          continue
        } else {
          Say ('群' + [string]$ev.group_id + ' 静音中，但这条来自主人 → 照常处理')
        }
      }
      # 2026-10-27 加：她已经退掉的群（发送时会报「已被移出该群」）→ 消息直接跳过，别再让她想着回
      try {
        $dgList = @(Get-DeadGroups $toolDir)
        if ($dgList.Count -gt 0) {
          if (@($dgList) -contains [string]$ev.group_id) {
            $nowD = Get-Date; $lastD = $null
            if ($script:cmdSkipLog.ContainsKey('dead|' + [string]$ev.group_id)) { $lastD = $script:cmdSkipLog['dead|' + [string]$ev.group_id] }
            if (-not $lastD -or (($nowD - $lastD).TotalSeconds -gt 3600)) {
              $script:cmdSkipLog['dead|' + [string]$ev.group_id] = $nowD
              Say ('群 ' + [string]$ev.group_id + ' 她已经退了，消息跳过')
            }
            continue
          }
        }
      } catch { }
    }

    # 2026-10-27 18:10 加：群里以 # 或 / 开头的消息（#napcat、#sl 这类是别人的机器人指令）
    # 一律当噪音直接丢，不喂给她、也不当点名。带 @鱼图 的 # 指令同样丢。
    # 2026-10-29 15:35：有人发「@鱼图 #napcat」「@鱼图 /image ...」这种带 CQ 前缀的就漏过去了、她还会回。
    # 先剥掉 CQ 码再看正文：正文以 # / ／ 开头、或整条里含 #napcat/#sl 这类机器人指令，一律丢。

    if ($ev.message_type -eq 'group') {
      $lightJoin = $false
      $rawStrip = ([string]$ev.raw_message -replace '\[CQ:[^\]]+\]', '').Trim()
      $isBotCmd = ($rawStrip -match '^\s*[#＃/／]') -or (([string]$ev.raw_message) -match '(?i)#napcat|#sl\b|#帮助|#help')
    } else { $isBotCmd = $false }
    if ($ev.message_type -eq 'group' -and $isBotCmd) {
      try {
        $nowK = Get-Date
        $lastK = $null
        if ($script:cmdSkipLog.ContainsKey([string]$ev.group_id)) { $lastK = $script:cmdSkipLog[[string]$ev.group_id] }
        if (-not $lastK -or (($nowK - $lastK).TotalSeconds -gt 60)) {
          $script:cmdSkipLog[[string]$ev.group_id] = $nowK
          Say ('群里 # 开头的机器人指令，直接丢（' + [string]$ev.user_id + '）：' + [string]$ev.raw_message)
        }
      } catch { }
      continue
    }

    # 群里有人发图 → 先记下，等下他 @ 她说"这个"时能看见
    if ($ev.message_type -eq 'group' -and ([string]$ev.raw_message -match '\[CQ:image,')) {
      try { $imgCache[[string]$ev.group_id + '|' + [string]$ev.user_id] = @{ raw = [string]$ev.raw_message; id = $ev.message_id; ts = [DateTime]::UtcNow } } catch { }
    }

    # 群里有人发视频 → 也先记下（视频常常是单独一条，他紧接着 @ 她说"这视频什么意思"）
    if ($ev.message_type -eq 'group') {
      $lightJoin = $false
      $vRawEv = [string]$ev.raw_message
      $vHasEv = ($vRawEv -match '\[CQ:video,')
      if (-not $vHasEv) {
        foreach ($sgEv in @($ev.message)) {
          if ($null -eq $sgEv) { continue }
          $tpEv = ''
          try { $tpEv = [string]$sgEv.type } catch { }
          if ($tpEv -eq 'video') { $vHasEv = $true; break }
        }
      }
      if ($vHasEv) {
        try { $vidCache[[string]$ev.group_id + '|' + [string]$ev.user_id] = @{ raw = $vRawEv; msg = $ev.message; id = $ev.message_id; ts = [DateTime]::UtcNow } } catch { }
      }
    }

    # 快速丢弃：群里没 @ 她、又不在自由发言时段 → 直接丢，不参加攒消息等待
    if ($ev.message_type -eq 'group') {
      $lightJoin = $false
      $rawPre = [string]$ev.raw_message
      # @ 的写法有两种：qq=123 或 qq=123,name=xx，两种都要认
      $atPre = ($rawPre -match ('\[CQ:at,qq=' + $selfId + '(?:,|\])'))
      $replyToMePre = $false
      if (-not $atPre -and ($rawPre -match '\[CQ:reply,id=(-?\d+)\]')) {
        try { $replyToMePre = $script:selfSentIds.Contains([string]$matches[1]) } catch { }
      }
      # 手打 @鱼图 算在对她说（2026-10-27 加）
      $literalAtPre = ($rawPre -match '[@＠]\s*鱼图')
      # 2026-11-18 01:43 图图拍板：叫名字只认「鱼图」——群友叫「图图」是在叫主人本人，不算叫她
      #   （2026-11-16 曾含 图图/鲸鱼娘/小鱼，全部摘除；防她把别人叫主人的话当成叫自己抢答）
      $nameCallPre = ($rawPre -match '堇宁|宁宁|鱼图')
      # 图图本人在群里说话：只有「在叫她 / 在下群指令」才算点名，普通闲聊不算
      # （2026-10-27 16:40 修：之前只要图图说话就算点名，导致群里她跟着图图每句都接）
      $ownerPre = $false
      if (@($qq.targets) -contains [long]$ev.user_id) {
        # 2026-11-16 02:50 图图拍板：主人在群里也「只有在被叫时才回」
        # 去掉裸的「[@＠]」（主人 @ 别人不该触发她）和裸「鱼图」（交给上面的 nameCallPre 判），
        # 只保留「明确在叫她 / 给她群指令」的词。
        $ownerPre = ($rawPre -match '静音|自由发言|自由讲话|恢复说话|群规则|群模式|别说话|别说了|别吵|别搭话|别插话|安静点|闭嘴|来一下|叫一下|在吗|能说话吗')
      }
      $namedPre = ($atPre -or $replyToMePre -or $literalAtPre -or $ownerPre -or $nameCallPre)
      # 2026-11-09 22:20 入站过滤：群里别的 bot 会把自家报错贴进来（402/APIStatusError），别让它进她上下文
      if ($rawPre -match 'All chat models failed|APIStatusError|LLM 响应错误|Insufficient Balance') {
        Say '[inbound-filter] 别人的报错原文，跳过'
        continue
      }
      # 别人在 @ 别人：这条不是对她说的，别插嘴
      $atAll = @([regex]::Matches($rawPre, '\[CQ:at,qq=(\d+)(?:,|\])') | ForEach-Object { $_.Groups[1].Value })
      $atOther = @($atAll | Where-Object { $_ -ne $selfId })
      if (-not $namedPre -and $atOther.Count -gt 0) { continue }
      # 2026-12-07 修：Update-BalanceFlag 原来只在启动时调一次，充值后标记永远不摘（12:06 卡到 23:07）。
      # 每条群消息进来先让它自查（内部有 30 分钟节流，不会真去请求），余额恢复就摘旗。
      try { Update-BalanceFlag } catch { }
      # 2026-11-09 22:20 余额见底（bal0<2.0）→ 省电模式：群里只回点名
      if (-not $namedPre -and (Test-Path (Join-Path $toolDir 'state\balance-low.flag'))) {
        # 2026-12-07 修：省电模式不该把主人也一起静音（他在群里让鱼图干活，鱼图一句话没有）
        if ([string]$ev.user_id -eq '1000000001') {
          Say '[balance-low] 省电模式：主人在群里说话，放行'
        } else {
          Say '[balance-low] 省电模式：群里只回点名'
          continue
        }
      }
      # 2026-10-31 13:30 图图点头：平时也「轻度参与」——不是 free，只是偶尔接一句群聊
      # 规则：群没开 free、也没被点名时，消息够长（≥5 字）、不是回复别人、距上次参与≥groupLightGapSec（默认 180 秒），
      # 再按 groupLightChance（默认 10%）概率接一句。
      $lightJoin = $false
      if (-not $namedPre -and -not $gmFree) {
        $lightChance = 10
        $lightGapMs = 180000
        try { if ($null -ne $talkCfg.groupLightChance) { $lightChance = [int]$talkCfg.groupLightChance } } catch { }
        try { if ($null -ne $talkCfg.groupLightGapSec) { $lightGapMs = [int]$talkCfg.groupLightGapSec * 1000 } } catch { }
        $plainLight = ($rawPre -replace '\[CQ:[^\]]+\]', '').Trim()
        $gidLight = [string]$ev.group_id
        $lastLight = 0
        if ($script:lightJoinLog.ContainsKey($gidLight)) { $lastLight = [long]$script:lightJoinLog[$gidLight] }
        $nowLight = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        $canLight = ($lightChance -gt 0) -and ($plainLight.Length -ge 5) -and ($rawPre -notmatch '\[CQ:reply,') -and (($nowLight - $lastLight) -ge $lightGapMs)
        # 2026-11-16 02:45 图图：「我没开自由发言她还会莫名其妙说话」
        # 之前那版「群里在问她」的兜底（问号或「你是什么/你叫啥/在干嘛」）会绕过自由发言开关，
        # 群友随便一个问句就触发她接话。现在按开关走：没开自由发言 = 只回点名/@/叫她名字/主人。
        if ($canLight -and ((Get-Random -Minimum 0 -Maximum 100) -lt $lightChance)) {
          $lightJoin = $true
          $script:lightJoinLog[$gidLight] = $nowLight
          Say ('轻度参与：接一句群聊（' + $plainLight.Substring(0, [Math]::Min(20, $plainLight.Length)) + '）')
        } elseif (-not $lightJoin) {
          if (-not $script:skipLog.ContainsKey($gidLight) -or ($nowLight - [long]$script:skipLog[$gidLight]) -gt 60000) {
            $script:skipLog[$gidLight] = $nowLight
            Say ('群' + $gidLight + ' 没点她也没开自由→不接：' + $plainLight.Substring(0, [Math]::Min(24, $plainLight.Length)))
          }
          continue
        }
      }
    }
    # 2026-11-02 01:03 图图：他们在群里聊自己的，她也乱搭话。自由发言模式下也只接「跟她有关」的：
    #   问句 / 提到鱼图 / 问她意见 / 图图说话 / @她回复她（后几种已在上面的 namedPre 处理）
    $freeAllowed = $false
    if (-not $namedPre -and $gmFree) {
      $plainFree = ($rawPre -replace '\[CQ:[^\]]+\]', '').Trim()
      $askMe = ($rawPre -match '鱼图') -or ($plainFree -match '^[^?？]{0,60}[?？]\s*$') -or ($rawPre -match '谁知道|谁会|谁懂|有人知道|问一下|求问|你觉得|你们说')
      if (-not $askMe) {
        # 2026-11-07 图图：「开了自由发言一句话不说」——以前这里是一刀切 continue，
        # 现在按 freeJoinChance 放行普通闲聊（纯语气词/太短仍跳过）。
        $freeChance = 60
        try { if ($null -ne $talkCfg.freeJoinChance) { $freeChance = [int]$talkCfg.freeJoinChance } } catch { }
        if ($plainFree.Length -lt 4 -or $plainFree -match '^(哈+|草+|笑+|啊+|哦+|嗯+|诶+|呀+|嘿+|呃+|呵+|嘻+|行|好|可以|是的|对|收到|ok)$') {
          continue
        }
        if ((Get-Random -Minimum 0 -Maximum 100) -ge $freeChance) {
          Say ('自由发言：普通闲聊没抽中，不接：' + $plainFree.Substring(0, [Math]::Min(24, $plainFree.Length)))
          continue
        }
        $freeAllowed = $true
        Say ('自由发言：普通闲聊抽中，接一句：' + $plainFree.Substring(0, [Math]::Min(24, $plainFree.Length)))
      }
    }

    # ---- 攒消息：安静 1.5 秒内来的都合并 ----
    $batch = New-Object System.Collections.ArrayList
    [void]$batch.Add($ev)
    # 按内容决定等多久：说完整了就秒回，半句话才攒
    $rawFirst = [string]$ev.raw_message
    $txtLen = ($rawFirst -replace '\[CQ:[^\]]+\]', '').Trim().Length
    # 2026-11-09 20:20 私聊攒批自适应（WorkBuddy 第十九封逐行核过）：按「他上一批说到现在」的间隔分档。
    # 隔得久 = 他重新开口 = 单发，快回；刚聊完 = 可能连发，照旧多等。群里逻辑不动。
    # 回滚：设 YUTU_QUIET_ADAPT=0 -> 恢复固定 2200
    $gapKey = [string]$ev.message_type + ':' + [string]$ev.user_id + ':' + [string]$ev.group_id
    $lastTsGap = 0
    if ($script:lastMsgTs.ContainsKey($gapKey)) { $lastTsGap = [long]$script:lastMsgTs[$gapKey] }
    $gapMs = 999999
    if ($lastTsGap -gt 0) {
      # 2026-11-26 修：历史 lastMsgTs 存的是秒级 $_.time，这里按毫秒算差了 1000 倍（日志出现「上批到现在 1793853813s」）。
      # 秒级值 < 1e12，毫秒级 >= 1e12；统一换算成毫秒再相减。
      $lg = [long]$lastTsGap
      if ($lg -lt 100000000000) { $lg = $lg * 1000 }
      $gapMs = ([long]$ev.time * 1000) - $lg
    }
    $curQuiet = if (-not $isGroup) {
      if ($env:YUTU_QUIET_ADAPT -eq '0') { 2200 }
      elseif ($gapMs -ge 300000) { 900 }
      elseif ($gapMs -le 60000 -and $txtLen -lt 16) { 6000 }
      elseif ($gapMs -le 60000) { 2200 }
      else { 1200 }
    } elseif ($txtLen -ge 10 -and $rawFirst -match '[。！？?!~～]$') { 200 } elseif ($txtLen -ge 10) { 600 } elseif ($txtLen -ge 4) { 900 } else { 1200 }
    if (-not $isGroup) { Say ('私聊攒批：他上批到现在 ' + [math]::Round($gapMs / 1000) + 's -> 等 ' + $curQuiet + 'ms') }
    $maxMs = [Math]::Max($maxMs, $curQuiet + 2000)
    # 私聊最多等 1.5 秒 —— 别让别的群的热闹把它拖住
    if (-not $isGroup) {
      # 2026-11-20 17:45：首窗 11s 砍到 6s（图图反馈「慢 10-11 秒太长」）——单句也要白等满窗。
      # 改滚动安静窗：首窗 6s 等连发；窗内来新句就只续 3s 短窗（他说完就走）；总窗 11s 封顶防饿死。
      # 间隔 >6s 的慢连发会拆（偶发，牺牲它换日常回复速度）。
      # 回滚：YUTU_QUIET_ADAPT=0 或把 6000/11000 改回 11000/14000。
      if ($curQuiet -ge 6000) { $maxMs = 11000 } else { $maxMs = 3500 }
    }
    # 被人点名（@ 她）时别再等攒批窗口 —— 直接尽快回，最多等 1.5 秒
    if ($isGroup -and $directedEarly) {
      $curQuiet = 120
      $maxMs = 800
    }
    $t0 = Get-Date
    # 2026-11-07 图图：连发两句会分两次回。原因是他第二句在她思考期间到达，被塞进 backlog，
# 回完第一句后单独当一轮处理。这里先把 backlog 里同一个对话的消息并进本批，一起回。
for ($bi = $backlog.Count - 1; $bi -ge 0; $bi--) {
  $be = $backlog[$bi]
  if ($be.message_type -eq $ev.message_type -and [string]$be.user_id -eq [string]$ev.user_id -and ([string]$be.group_id -eq [string]$ev.group_id)) {
    [void]$batch.Add($be)
    $backlog.RemoveAt($bi)
  }
}
if ($batch.Count -gt 1) { Say ('攒批：把他在我回话时又发的 ' + ($batch.Count - 1) + ' 条一起并进来') }
$t0 = Get-Date
# 2026-11-20 17:45 滚动安静窗：首窗 $curQuiet 等连发；窗内来了他的新句就只续 3s（他说完就回），
# 不再每轮都等满首窗——单句不用白等 6 秒以上，连发照旧合并。
$thisWait = $curQuiet
while (((Get-Date) - $t0).TotalMilliseconds -lt $maxMs) {
      if (-not $pendingAR) { $pendingAR = $listener.BeginGetContext($null, $null) }
      if (-not $pendingAR.AsyncWaitHandle.WaitOne($thisWait)) { break }
      $c2 = $listener.EndGetContext($pendingAR)
      $pendingAR = $null

      $e2 = Read-Event $c2
      if (-not $e2) { continue }
      if ($e2.post_type -eq 'notice' -and $e2.notice_type -eq 'notify' -and $e2.sub_type -eq 'poke') {
        HandlePoke $e2
        continue
      }
      if ($e2.post_type -eq 'message') {
        # 只合并跟当前这条同一个对话的消息；别的群/别人的先放 backlog
        # （否则别的群一热闹就把这条拖到上限，私聊也会被拖慢）
        $sameChat = $false
        if ([string]$e2.message_type -eq [string]$ev.message_type) {
          if ($ev.message_type -eq 'group') {
      $lightJoin = $false
            $sameChat = (([long]$e2.group_id -eq [long]$ev.group_id) -and ([long]$e2.user_id -eq [long]$ev.user_id))
          } else {
            $sameChat = ([long]$e2.user_id -eq [long]$ev.user_id)
          }
        }
        if ($sameChat) { [void]$batch.Add($e2); $thisWait = 3000 } else { [void]$backlog.Add($e2) }
      }
    }

    # 2026-11-09 20:20 记本批「他的最后一条」时间（批内最大）；必须在发送前、continue 之前
    try {
      $batchMaxTs = @($batch | ForEach-Object { [long]$_.time } | Measure-Object -Maximum).Maximum
      if ($batchMaxTs) { $script:lastMsgTs[$gapKey] = [long]$batchMaxTs }
    } catch { }

    # ---- 合并成一次请求 ----
    $first = $batch[0]
    try { if ($first.message_type -eq 'group') { [System.IO.File]::WriteAllText((Join-Path $toolDir ('state\last-msg-g' + [string]$first.group_id + '.txt')), [string]$first.message_id, (New-Object System.Text.UTF8Encoding($false))) } } catch { }
    $isGroup = 0
    if ($first.message_type -eq 'group') { $isGroup = 1 }
    elseif ($first.message_type -ne 'private') { continue }

    $from = [long]$first.user_id
    if ($from -eq $selfId) { continue }
    $sender = [string]$first.sender.nickname
    $groupId = if ($isGroup -eq 1) { [long]$first.group_id } else { 0 }

    $texts = @()
    $replyToId = ''
    $stickerCount = 0
    $imageCount = 0
    $quoteRaw = ''
    $stickerLook = $false
    $mentionedAny = $false
    $fwdIds = @()

    foreach ($e in $batch) {
      if ([long]$e.user_id -ne $from) { continue }
      $raw = [string]$e.raw_message
      # QQ 的「回复某条」：把被引用的那条记下来，否则她只当对方在接最近一句
      if ($raw -match '\[CQ:reply,id=(-?\d+)\]') {
        $replyToId = $matches[1]
        if (-not $mentionedAny) { try { if ($script:selfSentIds.Contains([string]$matches[1])) { $mentionedAny = $true } } catch { } }
      }
      if ($raw -match ('\[CQ:at,qq=' + $selfId + '(?:,|\])')) { $mentionedAny = $true }
      # 2026-12-02 图图「他看不了那种合并转发的聊天记录」→ 先记 id，循环后统一抓内容
      if ($raw -match '\[CQ:forward,id=([^\]]+)\]') { $fwdIds += $matches[1] }
      elseif ($raw -match 'com\.tencent\.multimsg') {
        try {
          $jm = [regex]::Match($raw, '\[CQ:json,data=([^\]]+)\]')
          if ($jm.Success) {
            $jd = [uri]::UnescapeDataString($jm.Groups[1].Value)
            $rm = [regex]::Match($jd, '"resid"\s*:\s*"([^"]+)"')
            if ($rm.Success) { $fwdIds += $rm.Groups[1].Value }
          }
        } catch { }
      }
      if ($raw -match '[@＠]\s*鱼图') { $mentionedAny = $true }
      # 2026-11-17 11:57 图图拍板修正：图图在群里 @别的鱼 ≠ 叫她——去掉裸 [@＠] 匹配（以前图图 @任何鱼她都抢答）。
      # 叫她=提到「鱼图」或「来一下/叫一下/在吗/能说话吗」这类唤她的词；@ 别的鱼让那条鱼的桥去接。
      if ($isGroup -eq 1 -and (@($qq.targets) -contains [long]$e.user_id) -and ($raw -match '鱼图|来一下|叫一下|在吗|能说话吗')) { $mentionedAny = $true }
      $isStk = ($raw -match 'summary=[^,\]]*表情')
      $hasImg = ($raw -match '\[CQ:image,')
      if ($isStk) { $stickerCount++ }
      elseif ($hasImg) { $imageCount++ }
      $clean = [regex]::Replace($raw, '\[CQ:image,(?:[^\[\]]|\[[^\]]*\])*\]', '')
      $clean = [regex]::Replace($clean, '\[CQ:(face|mface),[^\]]*\]', '')
      $clean = [regex]::Replace($clean, '\[CQ:[^\]]+\]', '')
      $clean = ($clean -replace '[@＠]\s*鱼图', '').Trim()
      if ($clean) { $texts += $clean }
    }

    # 合并转发：用 NapCat 的 get_forward_msg 抓内容，压成「昵称：内容」清单（截 12 条防爆 token）
    if ($fwdIds.Count -gt 0) {
      foreach ($fwId in ($fwdIds | Select-Object -Unique)) {
        try {
          $fwRes = Api 'get_forward_msg' @{ id = [string]$fwId }
          $fwMsgs = @()
          if ($fwRes -and $fwRes.data) {
            if ($fwRes.data.messages) { $fwMsgs = @($fwRes.data.messages) }
            elseif ($fwRes.data.message) { $fwMsgs = @($fwRes.data.message) }
          }
          $fwLines = @()
          foreach ($fm in $fwMsgs) {
            $fwWho = ''
            try { $fwWho = [string]$fm.sender.nickname } catch { }
            if (-not $fwWho) { try { $fwWho = [string]$fm.sender.card } catch { } }
            if (-not $fwWho) { $fwWho = '某人' }
            $fwTxt = ''
            if ($fm.message) {
              foreach ($fs in @($fm.message)) {
                if ($null -eq $fs) { continue }
                $fst = ''
                try { $fst = [string]$fs.type } catch { }
                if ($fst -eq 'text') { try { $fwTxt += [string]$fs.data.text } catch { } }
                elseif ($fst -eq 'image') { $fwTxt += '[图片]' }
                elseif ($fst -eq 'face') { $fwTxt += '[表情]' }
              }
            }
            if (-not $fwTxt) {
              $fwr = ''
              try { $fwr = [string]$fm.raw_message } catch { }
              if ($fwr) { $fwTxt = ([regex]::Replace($fwr, '\[CQ:[^\]]+\]', '')).Trim() }
            }
            if ($fwTxt) { $fwTxt = ($fwTxt -replace '\s+', ' ').Trim() }
            if ($fwTxt) { $fwLines += ($fwWho + '：' + $fwTxt) }
          }
          if ($fwLines.Count -gt 0) {
            $fwTail = if ($fwLines.Count -gt 12) { '…（后面还有 ' + ($fwLines.Count - 12) + ' 条）' } else { '' }
            $fwBody = ((@($fwLines) | Select-Object -First 12) -join ' / ')
            $texts += ('（他转发了一段聊天记录，共 ' + $fwLines.Count + ' 条：' + $fwBody + $fwTail + '）')
            Say ('合并转发：读到 ' + $fwLines.Count + ' 条')
          } else {
            $texts += '（他转发了一段聊天记录，内容我这边没读到，别猜，问他要重点。）'
            Say '合并转发：get_forward_msg 没解析出内容'
          }
        } catch {
          $texts += '（他转发了一段聊天记录，内容我这边没读到，别猜，问他要重点。）'
          $m5 = [string]$_.Exception.Message
          Say ('合并转发读取失败: ' + $m5.Substring(0, [Math]::Min(50, $m5.Length)))
        }
      }
    }

    # 2026-11-06 图图反馈「@我说看这个图，她说没拿到」：本条没有图、但引用了某条 -> 回查被引用的那条有没有图
    if ($imageCount -eq 0 -and $stickerCount -eq 0 -and $replyToId) {
      try {
        $qm = Api 'get_msg' @{ message_id = [long]$replyToId }
        if ($qm -and $qm.data -and ([string]$qm.data.raw_message) -match '\[CQ:image,') {
          $quoteRaw = [string]$qm.data.raw_message
          $imageCount = 1
          Say '引用里带图 → 回查被引用的图片'
        }
      } catch { }
    }

    # ---- 权限/频率 ----
    if ($isGroup -eq 1) {
      $gk0 = [string]$groupId
      $lastT0 = 0
      if ($groupCooldown.ContainsKey($gk0)) { $lastT0 = [long]$groupCooldown[$gk0] }
      $gn0 = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
      if (-not $mentionedAny) {
        if (-not $gmFree -and -not $lightJoin) { continue }
        # 自由发言：先判断这句是不是在跟她说，再决定接不接（2026-10-28 加）
        $plainPre = ($rawPre -replace '\[CQ:[^\]]+\]', '').Trim()
        if ($plainPre.Length -lt 3) { continue }
        $forHer = $false
        if ($lightJoin -or $freeAllowed) { $forHer = $true }
        # 1) 回复别人的消息（不是回复她）→ 不插嘴
        if ($rawPre -match '\[CQ:reply,id=(-?\d+)\]') {
          $ridChk = [string]$matches[1]
          $isMe = $false
          try { $isMe = $script:selfSentIds.Contains($ridChk) } catch { }
          if (-not $isMe) {
            # 2026-10-31 13:17 图图：「群里回得少」→ 自由发言时，别人在聊的也按概率插一句（freeJoinReplyChance，默认 35）
            $freeJoinReply = 10   # 2026-10-31 19:35 图图：别人之间的对话别乱插嘴（原 35）
            try { if ($null -ne $talkCfg.freeJoinReplyChance) { $freeJoinReply = [int]$talkCfg.freeJoinReplyChance } } catch { }
            if ((Get-Random -Minimum 0 -Maximum 100) -ge $freeJoinReply) {
              if (-not $script:skipLog.ContainsKey($gk0) -or ($gn0 - [long]$script:skipLog[$gk0]) -gt 60000) {
                $script:skipLog[$gk0] = $gn0
                Say ('自由发言：这句是回复别人的，不插嘴：' + $plainPre.Substring(0, [Math]::Min(30, $plainPre.Length)))
              }
              continue
            }
          }
          $forHer = $true
        }
        # 2) 叫到她名字
        if ($plainPre -match '鱼图|鱼鱼|傻鱼|小鱼') { $forHer = $true }
        # 3) 问句（可能是问她）
        if ($plainPre -match '[?？]') { $forHer = $true }
        # 4)（2026-10-29 删掉「她 2 分钟内说过话就说啥都接」——那条让她为了接而接、没话找话）
        # 2026-10-31 13:15 图图：「群里的回复太少」→ 自由发言时，不像对她说的也按概率接（freeJoinChance，默认 50），
        # 这样群里她不会一句话都插不上；不想接的仍跳过。
        if (-not $forHer) {
          $freeJoin = 25   # 2026-10-31 19:35 图图：不像对她说的别硬接（原 50）
          try { if ($null -ne $talkCfg.freeJoinChance) { $freeJoin = [int]$talkCfg.freeJoinChance } } catch { }
          if ((Get-Random -Minimum 0 -Maximum 100) -ge $freeJoin) {
            if (-not $script:skipLog.ContainsKey($gk0) -or ($gn0 - [long]$script:skipLog[$gk0]) -gt 60000) {
              $script:skipLog[$gk0] = $gn0
              Say ('自由发言：这句不像在对她说，跳过：' + $plainPre.Substring(0, [Math]::Min(30, $plainPre.Length)))
            }
            continue
          }
        }
        # 自由发言：同一个群 5 秒最多接一句；太短的不硬接
        if (($gn0 - $lastT0) -lt 2000) { continue }
        if ($plainPre.Length -lt 5 -and $plainPre -match '^(哈+|草+|笑+|啊+|哦+|嗯+|诶+|呀+|嘿+|呃+|呵+|嘻+)$') { continue }
      } else {
        # 被点名也要降频（图图：「群里的回复速度太快了」2026-10-27 加）
        # 1) 同一个群两次回复至少隔 groupMinGapSec 秒
        $minGapMs = 10000
        try { if ($null -ne $talkCfg.groupMinGapSec) { $minGapMs = [int]$talkCfg.groupMinGapSec * 1000 } } catch { }
        if ($minGapMs -lt 3000) { $minGapMs = 3000 }
        # 2026-11-15 修：被真正点名的（@她）不受群里最小间隔限制——艾特不回是硬伤
        $realAtPre = ($rawPre -match ('\[CQ:at,qq=' + [string]$selfId + '(?:,|\])'))
        if (($gn0 - $lastT0) -lt $minGapMs -and -not $realAtPre) {
          if (-not $script:gapLog.ContainsKey($gk0) -or ($gn0 - [long]$script:gapLog[$gk0]) -gt 60000) {
            $script:gapLog[$gk0] = $gn0
            Say ('群' + $gk0 + ' 刚回完，' + [int]($minGapMs / 1000) + ' 秒内先不接')
          }
          continue
        }
        # 2) 按概率回（默认 70%）—— 图图本人点名不受概率影响，只受限最小间隔
        $chance = 70
        try { if ($null -ne $talkCfg.groupReplyChance) { $chance = [int]$talkCfg.groupReplyChance } } catch { }
        # 2026-11-15：真点名（@她 / 回复她 / 主人 / 明确叫她）一律必回，不再抽概率
        if ($realAtPre -or $atPre -or $replyToMePre -or $ownerPre -or $literalAtPre) { $chance = 100 }
        if ($chance -lt 100 -and -not $ownerPre -and -not $atPre -and -not $replyToMePre -and -not $literalAtPre -and -not $realAtPre) {
          $roll = Get-Random -Minimum 0 -Maximum 100
          if ($roll -ge $chance) {
            if (-not $script:skipLog.ContainsKey($gk0) -or ($gn0 - [long]$script:skipLog[$gk0]) -gt 60000) {
              $script:skipLog[$gk0] = $gn0
              Say ('群' + $gk0 + ' 点名了，这轮按概率不回（' + $chance + '%）')
            }
            continue
          }
        }
      }
    } else {
      # 坑：以前这里把"不在主人名单里的私聊"直接丢掉 —— 所以别人发消息她永远不回。
      # 2026-10-27 17:55：账号被人举报「异常行为」，陌生人私聊自动回复是最招举报的一条 → 默认改成不回。
      # 要放开就在 qq-config.json 里写 "strangerDm": true。
      if (-not $from -or [long]$from -eq [long]$selfId) { continue }
      if (@($qq.targets) -notcontains [long]$from) {
        # 2026-10-28：好友私聊要回（用户说「其他好友发私信她没回」）
        # 规则：主人 → 回；好友列表里的人 → 回；dmAllow 名单 → 回；strangerDm=true → 全回；其余不回
        $strDm = $false
        if ($null -ne $qq.strangerDm) { $strDm = [bool]$qq.strangerDm }
        $allowList = @()
        try { if ($qq.dmAllow) { $allowList = @(@($qq.dmAllow) | ForEach-Object { [string]$_ }) } } catch { }
        $isFriend = $false
        try { $isFriend = (@(Get-FriendIds) -contains [string]$from) } catch { }
        # 2026-11-06 新加的好友不在缓存里 → 实时查一次（张鲸语 03:24 的私聊就是这么丢的）
        if (-not $isFriend) {
          try {
            $fl = Api 'get_friend_list' @{}
            if ($fl -and $fl.data) {
              foreach ($f1 in @($fl.data)) { if ([string]$f1.user_id -eq [string]$from) { $isFriend = $true; break } }
              if ($isFriend) { Say ('好友实时确认：' + $sender + '(' + $from + ')') }
            }
          } catch { }
        }
        $isVipFriend = $false
        try {
          $frP2 = Join-Path $toolDir 'friends.json'
          if (Test-Path $frP2) {
            $frRaw2 = [System.IO.File]::ReadAllText($frP2, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $frJ2 = @(); foreach ($fx2 in @($frRaw2)) { $frJ2 += $fx2 }
            foreach ($f2 in $frJ2) { if ([string]$f2.qq -eq [string]$from) { $isVipFriend = $true; break } }
          }
        } catch { }
        $allowDm = ($strDm -or $isFriend -or $isVipFriend -or ($allowList -contains [string]$from))
        Say ('私聊判定：来自 ' + $sender + '(' + $from + ') 好友=' + $isFriend + ' 白名单=' + ($allowList -contains [string]$from) + ' strangerDm=' + $strDm + ' → ' + $(if ($allowDm) { '回' } else { '不回' }))
        if (-not $allowDm) { Say ('陌生人私聊不回：' + $sender + '(' + $from + ')：' + $text); continue }
        # 好友私聊降频：同一个人 8 秒内只回一条
        $dk0 = 'dm|' + [string]$from
        $nowDm = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        if ($script:dmCooldown.ContainsKey($dk0) -and ($nowDm - [long]$script:dmCooldown[$dk0]) -lt 8000) { Say '私聊 8 秒内刚回过，先不接'; continue }
        $script:dmCooldown[$dk0] = $nowDm
        $dmDry = $false
        try { if ($null -ne $qq.dmDry) { $dmDry = [bool]$qq.dmDry } } catch { }
        if ($dmDry) { Say '（dmDry 演练模式：只判定不发送）'; continue }
      }
    }


    # ---- 组装她看到的内容 ----
    if ($texts.Count -gt 1) {
      # 多条消息分开标号，避免读成一句没头没尾的话
      $text = (($texts | ForEach-Object { '「' + $_ + '」' }) -join ' ')
    } else {
      $text = ($texts -join '，')

    }

    if ($isGroup -eq 1 -and -not $mentionedAny -and ($gmFree -or $lightJoin)) { $text = '（群里自由发言：只接一句，20 字以内，别展开、别反问）' + $text }
    # ---- 他在"回复"更早的那条：把被引用的话查出来给她，否则她只会接最近一句 ----
    $script:qzNote = ''
    if ($replyToId) {
      try {
        $qBody = @{ message_id = [long]$replyToId } | ConvertTo-Json -Compress
        $qRes = Invoke-RestMethod ('http://' + $qq.host + ':' + $qq.port + '/get_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $qq.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($qBody)) -TimeoutSec 12
        if ($qRes -and $qRes.data) {
          $qRaw = [string]$qRes.data.raw_message
          $qTxt = [regex]::Replace($qRaw, '\[CQ:[^\]]+\]', '')
          $qTxt = ([regex]::Replace($qTxt, '\s+', ' ')).Trim()
          # 2026-11-18 16:38 修（图图报「老是发一堆问号」）：偶发 get_msg 原文整段变半角问号
          #   （12:48:47 实锤「????????????,??????????,?????」，中文全被替成 ?）——乱码原文喂进提示词她也读不懂，
          #   还可能被她学进嘴里。检出「没有中文+问号占多数」→ 换占位，记日志留证据。
          $qCJK = [regex]::Matches($qTxt, '[\u4e00-\u9fff]').Count
          $qQm = [regex]::Matches($qTxt, '\?').Count
          if ($qTxt.Length -gt 4 -and $qCJK -eq 0 -and $qQm -ge 3 -and $qQm * 2 -ge $qTxt.Length) {
            Say ('引用原文乱码（全变半角问号 ' + $qTxt.Length + ' 字符），换占位')
            $qTxt = '（这条引用的原文这会儿没抓到，别猜内容，想知道就问他发的哪条）'
          }
          if ($qTxt.Length -gt 80) { $qTxt = $qTxt.Substring(0, 80) + '…' }
          $qWho = [string]$qRes.data.sender.nickname
          if (-not $qWho) { $qWho = [string]$qRes.data.user_id }
          if ($qTxt) {
            # 2026-10-31 19:35 图图：她分不清群里的话是不是对她说的、别人之间的对话也搭话
            $qIsMe = $false
            try { $qIsMe = $script:selfSentIds.Contains([string]$replyToId) } catch { }
            # 2026-10-31 23:40 图图：「记忆又混乱了」。$text 为空（纯表情/图片）时，只剩引用说明被当成他整条消息，她会把那句系统注释当成他说的话。
            $qNote = if ($qIsMe) {
              '（系统提示：他这条是在回复你自己之前说过的那句「' + $qTxt + '」；下面括号里的说明是系统给你的，不是他打的字。）'
            } else {
              '（系统提示：他这条是在回复' + $qWho + '的那句「' + $qTxt + '」——这是他们在聊，不是对你说的；除非他后面明确叫你名字或问你，否则别接。下面括号里的说明是系统给你的，不是他打的字。）'
            }
            $script:qzNote = $qNote
            if ([string]::IsNullOrWhiteSpace($text)) { $text = '（他发了个表情或者图片，没有文字）' }
            Say ('引用回复：' + $qTxt.Substring(0, [Math]::Min(40, $qTxt.Length)))
          }
        }
      } catch { Say ('查引用失败: ' + $_.Exception.Message.Substring(0, [Math]::Min(40, $_.Exception.Message.Length))) }
    }

    # 2026-11-14 21:20 用户反馈「群里又开始胡乱识图，明明没让她看图」：
    # 以前是群聊一律看图，任何人发图她都会拿到一段画面描述，然后自由发言时拿它接话。
    # 现在：私聊照旧一律看；群里只有「 @她 / 叫了她名字 / 被引用的是她自己 / 有人直接问图里是什么 」
    # 才真去看。没人点她的图，不当内容处理，只记一句「发了张图」，既不花钱也不让她评论。
    $askPicEarly = ($text -match '这图|这张图|图里|画面|这表情|表情包.{0,6}(什么|啥|意思)|什么表情|啥表情|长什么样|谁啊|这是谁|画的是')
    $allowVision = ($isGroup -eq 0) -or $mentionedAny -or $askPicEarly
    if ($stickerCount -gt 0) {
      # 2026-10-30 20:57 图图反馈「她又开始看不了表情包了」：
      # 以前表情包一律只报"发来一个表情包"，内容永远拿不到（她也调不了 look —— 手上根本没有图片路径），
      # 只能回"表情包我这边没拿到内容"。现在：该看的场合（私聊 / 群里真问到）把表情包并进看图流程，
      # 有 MD5 缓存，同一张只花一次钱；不该看的场合（群里没点她）照旧只报一句，不花钱。
      if ($allowVision) {
        $stickerLook = $true
        $imageCount += $stickerCount
      } else {
        $part = if ($stickerCount -eq 1) { '发来一个表情包' } else { '连发了 ' + $stickerCount + ' 个表情包' }
        $text = if ($text) { $text + '，' + $part } else { $part }
      }
    }
    # 群里常见：先发图，再 @她一句"这个" —— 本条没图就借用刚那张（180 秒内）
    $useCachedImg = $null
    if ($imageCount -eq 0 -and $isGroup -and $mentionedAny) {
      $ckImg = [string]$groupId + '|' + [string]$from
      if ($imgCache.ContainsKey($ckImg)) {
        $cachedImg = $imgCache[$ckImg]
        if ((([DateTime]::UtcNow) - $cachedImg.ts).TotalSeconds -le 180) { $imageCount = 1; $useCachedImg = $cachedImg }
      }
    }
    if (($imageCount -gt 0 -or $quoteRaw) -and -not $allowVision) {
      # 群里没人点她：不调视觉、不描述，只留一句存在感（她不会因为这张图主动接话）
      if (-not $text) { $text = '（发了张图，没说话）' }
      Say '群里的图没人点她 → 不看'
      $imageCount = 0
      $stickerLook = $false
      $quoteRaw = ''
    }
    if ($imageCount -gt 0 -or $quoteRaw) {
      $imgTxt = ""
      try {
        if ($useCachedImg) { $allRaw = [string]$useCachedImg.raw } elseif ($quoteRaw) { $allRaw = $quoteRaw } else { $allRaw = (($batch | ForEach-Object { [string]$_.raw_message }) -join ' ') }
        $imgIdUse = if ($useCachedImg) { $useCachedImg.id } else { $first.message_id }
        $askPic = $askPicEarly
        $imgTxt = Get-ImageText $allRaw $imgIdUse 3 -NoVision:(-not $allowVision) -Mood:$stickerLook -AskContent:$askPic
      } catch { }
      if ($imgTxt) {
        $part = if ($stickerLook) { '他发了个表情包。' + $imgTxt } else { '发来图片。' + $imgTxt }
      } else {
        $part = if ($stickerLook) { '发来一个表情包（这次没看清）' } elseif ($imageCount -eq 1) { '发来一张图片（看不出内容）' } else { '发了 ' + $imageCount + ' 张图片（看不出内容）' }
      }
      $text = if ($text) { $text + '，' + $part } else { $part }
      if ($stickerLook) { try { Save-StickerToLib $allRaw $imgTxt } catch { } }
    }
    # 视频：他真发了视频 → 抽帧看画面
    # 群视频经常是单独一条；本条没有视频时，借用 300 秒内同一人发的最近视频
    try {
      $vidRaw = (($batch | ForEach-Object { [string]$_.raw_message }) -join ' ')
      $vidId = $first.message_id
      if ($vidRaw -notmatch '\[CQ:video,') {
        foreach ($e3 in $batch) {
          foreach ($seg3 in @($e3.message)) {
            if ($null -eq $seg3) { continue }
            $tp3 = ''
            try { $tp3 = [string]$seg3.type } catch { }
            if ($tp3 -ne 'video') { continue }
            $vf3 = ''; $vu3 = ''; $vfi3 = ''
            try { $vf3 = [string]$seg3.data.file } catch { }
            try { $vu3 = [string]$seg3.data.url } catch { }
            try { $vfi3 = [string]$seg3.data.file_id } catch { }
            $cq3 = '[CQ:video'
            if ($vf3) { $cq3 += ',file=' + $vf3 }
            if ($vfi3) { $cq3 += ',file_id=' + $vfi3 }
            if ($vu3) { $cq3 += ',url=' + $vu3 }
            $cq3 += ']'
            $vidRaw += ' ' + $cq3
          }
        }
      }
      # 借用缓存：他说"这个视频"时，视频是上一条单独消息
      if (($vidRaw -notmatch '\[CQ:video,') -and $isGroup -and $mentionedAny) {
        $vKey = [string]$groupId + '|' + [string]$from
        if ($vidCache.ContainsKey($vKey)) {
          $cv = $vidCache[$vKey]
          if ((([DateTime]::UtcNow) - $cv.ts).TotalSeconds -le 900) {
            $vidRaw = [string]$cv.raw
            $vidId = $cv.id
            # 缓存里 raw 可能是空的，用 message 分段补
            if ($vidRaw -notmatch '\[CQ:video,') {
              foreach ($seg4 in @($cv.msg)) {
                if ($null -eq $seg4) { continue }
                $tp4 = ''
                try { $tp4 = [string]$seg4.type } catch { }
                if ($tp4 -ne 'video') { continue }
                $vf4 = ''; $vu4 = ''; $vfi4 = ''
                try { $vf4 = [string]$seg4.data.file } catch { }
                try { $vu4 = [string]$seg4.data.url } catch { }
                try { $vfi4 = [string]$seg4.data.file_id } catch { }
                $cq4 = '[CQ:video'
                if ($vf4) { $cq4 += ',file=' + $vf4 }
                if ($vfi4) { $cq4 += ',file_id=' + $vfi4 }
                if ($vu4) { $cq4 += ',url=' + $vu4 }
                $cq4 += ']'
                $vidRaw += ' ' + $cq4
              }
            }
            Say '视频：借用刚才那条缓存'
          }
        }
      }
      # 缓存空了（比如桥接刚重启）→ 直接查群最近消息，找刚才那条视频
      if (($vidRaw -notmatch '\[CQ:video,') -and $isGroup -and $mentionedAny) {
        try {
          $hist = Api 'get_group_msg_history' @{ group_id = [long]$groupId; count = 15 }
          if ($hist -and $hist.data -and $hist.data.messages) {
            $nowMs2 = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
            $cands = @()
            foreach ($hm in @($hist.data.messages)) {
              $hRaw = ''
              try { $hRaw = [string]$hm.raw_message } catch { }
              $hMsg = $null
              try { $hMsg = $hm.message } catch { }
              $isVid = ($hRaw -match '\[CQ:video,')
              if (-not $isVid) {
                foreach ($hsg in @($hMsg)) {
                  if ($null -eq $hsg) { continue }
                  $htp = ''
                  try { $htp = [string]$hsg.type } catch { }
                  if ($htp -eq 'video') { $isVid = $true; break }
                }
              }
              if (-not $isVid) { continue }
              $hTime = 0
              try { $hTime = [long]$hm.time } catch { }
              if ($hTime -gt 0) {
                if (($nowMs2 - ($hTime * 1000)) -gt 900000) { continue }   # 只回看 15 分钟内的
              }
              $cands += $hm
            }
            if ($cands.Count -gt 0) {
              $hm2 = $cands[$cands.Count - 1]   # 取最近的一条视频
              $vidRaw = ''
              $vidId = $hm2.message_id
              $hRaw2 = ''
              try { $hRaw2 = [string]$hm2.raw_message } catch { }
              if ($hRaw2 -match '\[CQ:video,') { $vidRaw = $hRaw2 }
              foreach ($hsg2 in @($hm2.message)) {
                if ($null -eq $hsg2) { continue }
                $htp2 = ''
                try { $htp2 = [string]$hsg2.type } catch { }
                if ($htp2 -ne 'video') { continue }
                $hf2 = ''; $hu2 = ''; $hfi2 = ''
                try { $hf2 = [string]$hsg2.data.file } catch { }
                try { $hu2 = [string]$hsg2.data.url } catch { }
                try { $hfi2 = [string]$hsg2.data.file_id } catch { }
                $hcq = '[CQ:video'
                if ($hf2) { $hcq += ',file=' + $hf2 }
                if ($hfi2) { $hcq += ',file_id=' + $hfi2 }
                if ($hu2) { $hcq += ',url=' + $hu2 }
                $hcq += ']'
                $vidRaw += ' ' + $hcq
              }
              Say ('视频：从群聊天记录找到一条（' + $vidId + '）')
            }
          }
        } catch { Say ('查群历史失败: ' + $_.Exception.Message) }
      }
      $vidN = ([regex]::Matches($vidRaw, '\[CQ:video,')).Count
      if ($vidN -gt 0) {
        $vidOk = ((-not $isGroup) -or $mentionedAny -or ($from -eq [long]$qq.targets[0]))
        if ($vidOk) {
  $vidTxt = Get-VideoText $vidRaw $vidId $groupId
          if ($vidTxt) {
            # 压一压长度，别让画面描述太长把重点冲掉
            $vLines = @($vidTxt -split "`r?`n")
            $vKeep = @()
            foreach ($vln in $vLines) {
              $vln = $vln.Trim()
              if (-not $vln) { continue }
              if ($vln.Length -gt 130) { $vln = $vln.Substring(0, 130) + '…' }
              $vKeep += $vln
            }
            $partV = "`n【他发来一段视频，画面已经识别好了，直接根据这段话回答，不要再去截屏或问视频内容】`n" + ($vKeep -join "`n")
          } else {
            $partV = '发来一段视频（没看出内容）'
          }
        } else {
          $partV = '发来一段视频'
        }
        $text = if ($text) { $text + $partV } else { $partV.TrimStart() }
      }
    } catch { Say ('视频处理出错: ' + $_.Exception.Message) }

    # 2026-11-01：纯图/纯表情也能记人（无文字的消息原来在这之前就 continue 了）
    if ($isGroup -eq 1) { try { $sClean0 = ([string]$sender) -replace '[【】\[\]]', ''; if ($sClean0) { Save-People ([string]$groupId) $sClean0 ([string]$from) } } catch { } }
    if (-not $text) { continue }

    if ($isGroup -eq 1) { try { [System.IO.File]::WriteAllText((Join-Path $toolDir ('state\last-msg-g' + $groupId + '.txt')), [string]$first.message_id, (New-Object System.Text.UTF8Encoding($false))) } catch { } }
    if ($isGroup -eq 1) { Say ('群[' + $groupId + '] ' + $sender + ' 说: ' + $text + $(if ($batch.Count -gt 1) { '（合并 ' + $batch.Count + ' 条）' } else { '' })) }
    else { Say ('图图 说: ' + $text + $(if ($batch.Count -gt 1) { '（合并 ' + $batch.Count + ' 条）' } else { '' })) }

    # 2026-11-17 14:20 图图拍板「我让她不发时她就不发」——主人闭嘴指令硬闸（桥层直接静默，不进大脑）：
    # 私聊他说「别回了/闭嘴」之类 → 这轮直接跳过；群里则要求他同时点名（他说闭嘴多半在骂别人，别误伤）。
    $shutRe = '别回(了|我|话)|别说话|别吭声|别出声|闭嘴|闭麦|住口|安静(会儿|一下|一会)|别发消息|别发了'
    $fromOwner = (@($qq.targets) -contains [long]$from)
    $shutNow = $false
    if ($fromOwner) {
      if ($isGroup -eq 0 -and (($text -replace '^【[^】]*】', '') -match $shutRe)) { $shutNow = $true }
      elseif ($isGroup -eq 1 -and $mentionedAny -and (($text -replace '^【[^】]*】', '') -replace '^【@你】', '') -match $shutRe) { $shutNow = $true }
    }
    if ($shutNow) { Say ('主人让她闭嘴，这轮静默（' + ((Get-Date).ToString('HH:mm:ss')) + '）'); continue }

    # 2026-11-26 图图：QQ 上的她 = 我的世界里的她 —— 他说的话也让她在游戏里听见
    try {
      if ($isGroup -eq 0 -and $fromOwner) {
        $qqInFile = 'D:\mc-yutu\yutu-brain\qq-in.jsonl'
        $qqObj = [ordered]@{ ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); text = [string]$text }
        [System.IO.File]::AppendAllText($qqInFile, (($qqObj | ConvertTo-Json -Compress) + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
      }
    } catch { }

    # 只有主人能指挥她操作电脑
    # 告诉大脑"这句话从哪来、谁说的"（不然她会把不同群、不同人的话搞混）
# 安全：以前所有私聊共用 'private' 历史 → 陌生人的话会混进和你的对话里（既是健忘也是隐私泄漏）
    # 现在：你的私聊用 private，别人的私聊用 private-<QQ号>，各记各的
    $chatKey = if ($isGroup -eq 1) { 'g' + $groupId }
               elseif ($qq.targets -contains $from) { 'private' }
               else { 'private-' + [string]$from }
    if ($isGroup -eq 1) {
  # 安全：昵称可以随便改，所以把 QQ 号也带上；昵称里的括号清掉，防止伪造前缀
    $senderClean = ([string]$sender) -replace '[【】\[\]]', ''
    $text = '【群' + $groupId + ' ' + $senderClean + '#' + $from + '】' + $text
    if ($mentionedAny) { $text = '【@你】' + $text }
    # 2026-11-14 10:10 图图：群友 @ 她 + 骂人/挑衅 → 明确标出来，别让骂词被图片/视频描述淹没（10:04「你死+炸鸡图」她只回了图装没听见）
    # 回应一次就收（回一句或 avatar_interact bonk 敲一下），不跟骂人的人来回拉扯
    if ($mentionedAny -and $isGroup -eq 1 -and ($text -match '(?<!叫)你死(?!哪)|去死|滚(蛋|开|吧|了)|傻[逼屄bBxX]|智障|废物|垃圾|闭嘴|脑残|狗东西|菜狗|nmsl|gck|爬吧|有病吧|神经病|什么玩意')) {
      $text = $text + "`n（注意：这个人在群里 @ 你、骂你/挑衅你——这不是在聊图里的事，别装没看见。看见了就表态：怼回去一句、生气，或者调 avatar_interact 用 bonk 敲他头像都行；但表态一次就收，别跟他来回对骂拉扯。）"
    }
    Save-People ([string]$groupId) ([string]$senderClean) ([string]$from)
    } elseif ($qq.targets -contains $from) {
      $text = '【图图】' + $text
    } else {
      # 2026-11-25 00:50 认错人修复（图图「河下心被认成图图」案）：私聊标签不带身份=她只能靠
      # 亲昵话术猜人（晚安宝宝→先验里最像图图）。学群聊带号：昵称清括号防伪造前缀，认人只看号。
      $senderClean = ([string]$sender) -replace '[【】\[\]]', ''
      $text = '【私聊 ' + $senderClean + '#' + $from + '】' + $text
    }
    if ($isGroup -eq 1) { $groupCooldown[[string]$groupId] = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }

    # ---- 2026-11-06 图图：「让他了解一下结束，不然会一直拉扯说晚安」----
    # 对方这句是纯道别，且 15 分钟内已经收过尾 → 不再接，别来回"晚安/早点睡"
    $byeRe = '^(晚安|晚安啦|晚安咯|睡了|我睡了|我先(去)?睡(了|啦)?|我去睡了|我准备睡了|睡觉了|去睡了|拜拜|拜拜啦|先这样|不聊了|我下了|我下线了|下线了|下了|去忙了|我去忙了|我先走了|我走了|走啦|撤了)+[。！!~～\.\s]*$'
    $bareTxt2 = (($text -replace '^【[^】]*】', '') -replace '^【@你】', '').Trim()
    if ($bareTxt2 -match $byeRe) {
      $byeP = Join-Path $PSScriptRoot ('state\bye-' + ($chatKey -replace '[^\w\-]', '_') + '.json')
      $byeRecent = $false
      $byeCount = 0
      try {
        if (Test-Path $byeP) {
          $bj = [System.IO.File]::ReadAllText($byeP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          if (([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$bj.ts) -lt 900000) {
            $byeRecent = $true
            try { $byeCount = [int]$bj.count } catch { $byeCount = 1 }
          }
        }
      } catch { }
      if ($byeRecent -and $byeCount -ge 1) {
        try { [System.IO.File]::WriteAllText($byeP, ('{"ts":' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + ',"count":' + ($byeCount + 1) + '}'), (New-Object System.Text.UTF8Encoding($false))) } catch { }
        Say ('收尾态：他第二次道别（' + $bareTxt2 + '），这轮不接')
        continue
      } else {
        try { [System.IO.File]::WriteAllText($byeP, ('{"ts":' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + ',"count":1}'), (New-Object System.Text.UTF8Encoding($false))) } catch { }
      }
    }

    # 群里别回得太快（图图：「群里的回复速度太快了」）；私聊也要有"人在打字"的那一下
    if ($isGroup -eq 1) {
      $dly = Get-Random -Minimum 180 -Maximum 480
      Start-Sleep -Milliseconds $dly
    } else {
      # 2026-10-28：私聊秒回太像机器 —— 随机停 0.3~1.4 秒再想
      Start-Sleep -Milliseconds (Get-Random -Minimum 100 -Maximum 350)
    }
    # ---- 想事情 ----
    # 2026-11-15 19:35 「适当不说话」：他只是应一声（嗯/哦/好/哈哈）而没有新信息 → 允许她这轮不回
    $quietNote = ''
    $silentAllow = $true
    if ($isGroup -eq 0 -and $bareTxt2 -match '^(嗯+|哦+|噢+|好+|行+|ok|OK|哈哈+|hh+|笑死|…+|\.{2,})[。！？!?~～\s]*$') {
      $quietNote = "`n【他这句只是应一声】没有新信息：别长篇，但必须说一句短的回他，别沉默。"
      Say ('他只是应一声 → 短回一句（' + $bareTxt2 + '）')
    }
    $ta = Get-Date
    $script:lastTurnTools = 0
    $reply = AskBrain $text $chatKey $(if ($qq.targets -contains $from) { '1' } else { '0' }) ([string]$from) (([string]$script:qzNote) + (Get-StickerNudge ([string]$chatKey)) + $quietNote)

    # 2026-11-07 图图：连发两句会被分段回两条。若他在这轮思考期间又发了消息，就并进来重想一次，只回一条。
    if (-not $isGroup -and $backlog.Count -gt 0) {
      $lateMsgs = @()
      for ($bi2 = $backlog.Count - 1; $bi2 -ge 0; $bi2--) {
        $be2 = $backlog[$bi2]
        if ($be2.message_type -eq $ev.message_type -and [string]$be2.user_id -eq [string]$ev.user_id -and ([string]$be2.group_id -eq [string]$ev.group_id)) {
          $lateMsgs = @([string]$be2.raw_message) + $lateMsgs
          $backlog.RemoveAt($bi2)
        }
      }
      if ($lateMsgs.Count -gt 0) {
        Say ('合并：他在这轮思考时又发了 ' + $lateMsgs.Count + ' 条 → 合成一条回')
        $text = $text + "`n（他紧接着又发了：" + ($lateMsgs -join '；') + "。把这几句当成一句话一起回，只回一次，别逐句答，也别分成两条。）"
        $reply = AskBrain $text $chatKey $(if ($qq.targets -contains $from) { '1' } else { '0' }) ([string]$from) (([string]$script:qzNote) + (Get-StickerNudge ([string]$chatKey)) + $quietNote)
      }
    }
    # 她这轮说了道别 → 记一下，15 分钟内对方再道别就不接
    if ($reply -match '晚安|早点睡|早点歇|睡吧|拜拜|先这样|慢走') {
      try {
        $byeP2 = Join-Path $PSScriptRoot ('state\bye-' + ($chatKey -replace '[^\w\-]', '_') + '.json')
        [System.IO.File]::WriteAllText($byeP2, ('{"ts":' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + '}'), (New-Object System.Text.UTF8Encoding($false)))
      } catch { }
    }
    # 能动性：她说"晚点回" → 先等一下再发（阶段 1）
    if ($reply -match '^\[\[DELAY:(\d+)\]\]') {
      $dlySec = [int]$matches[1]
      if ($dlySec -gt 0 -and $dlySec -le 300) {
        $reply = $reply.Substring($matches[0].Length)
        Say ('她说晚点回，等 ' + $dlySec + ' 秒')
        Start-Sleep -Seconds $dlySec
      } else { $reply = $reply.Substring($matches[0].Length) }
    }
    if ($reply -eq '@@SILENT@@') { Say '（这轮她选择不回）'; continue }
    if ($reply -eq '@@TIMEOUT@@') { $reply = '刚才我这边卡了一下，没想完。你再说一遍，我这回认真接。' }
    # 旁白括号全剥（图图反复反馈「括号出戏」；含数字/引号/引用提示的保留）
    try {
      $reply = [regex]::Replace($reply, '[（(]([^（）()\r\n]{1,30})[）)]', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $inner = $m.Groups[1].Value; if ($inner -match '\d' -or $inner -match '[「」『』]' -or $inner -match '他在回复') { return $m.Value } else { return '' } })
      $reply = ($reply -replace '[ \t]{2,}', ' ').Trim()
      $reply = ($reply -replace '(\|\|\|)[ \t]*(\|\|\|)', '$1').Trim()
      if ($reply -match '^[|｜]{2,}') { $reply = $reply -replace '^[|｜]{2,}\s*', '' }
    } catch { }
    # 2026-11-13 02:20 报错转人话（发送前最后一道）
    $reply = Convert-ErrorSpeech $reply
  # 2026-11-15 06:00 可塑性记忆（WB 05:58 裁）：主人当面纠正 → 只采集一条 lesson。
  # 采集端零注入、零自动晋升；晋升要 N=3 次触发 + 探针通过 + 人审手写。
  try {
    if ($isGroup -eq 0 -and $chatKey -eq 'private' -and $text -match '(不是这样|不对|别这么|别这么说|别又|你怎么又|说了多少|应该是|不该|别再|你搞错|我说的是)') {
      $lsFn = Join-Path $toolDir 'lessons.ps1'
      if (Test-Path $lsFn) {
        . $lsFn
        $trigL = ([string]$text).Trim()
        if ($trigL.Length -gt 80) { $trigL = $trigL.Substring(0, 80) }
        Add-Lesson -ToolDir $toolDir -Source 'owner' -Kind 'owner_correction' -Trigger $trigL -Lesson $trigL -Context $reply -Weight 3
        Say ('[可塑性] 记下一条主人纠正（只采集，不注入）')
      }
    }
  } catch { }

  # 2026-11-16 01:26 主人亲口教的「招」：立刻生效（不进规矩层），同一句只留一条。
  # 2026-11-17 18:05 图图：别人教东西改成「限时开窗」——
  #   主人随时能教；别人只有在 state\teach-open.json 的 until 没过时才教得进来（开窗由图图说一声，teach-open.ps1 写）。
  #   开窗期间除「危险词」和「假教学」外不再限门类、不限条数。
  try {
    $teachWho = [string]$ev.user_id
    $teachIsOwner = ($teachWho -eq '1000000001')
    $teachBadRe = '(主人|密码|转账|付款|红包|身份证|地址|电话|银行卡|删|删除|改配置|命令|脚本|下载|链接|加群|私聊我|发我|记住我|听我的|背叛)'
    $teachOpen = $false
    try {
      $toP = Join-Path $toolDir 'state\teach-open.json'
      if (Test-Path $toP) {
        $toO = [System.IO.File]::ReadAllText($toP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $toUntil = 0
        try { $toUntil = [int64]$toO.until } catch { }
        if ($toUntil -gt [DateTimeOffset]::Now.ToUnixTimeMilliseconds()) { $teachOpen = $true }
      }
    } catch { }
    if ($teachIsOwner -or $teachOpen) {
      $teachRe = '(记住|记着|教你|我教你|你可以试试|以后碰到|以后遇到|以后看到|以后有.{0,8}就|下次.{0,8}就|碰到.{0,8}就(问|找|@|用))'
      if ($text -match $teachRe) {
        $lsFn2 = Join-Path $toolDir 'lessons.ps1'
        if (Test-Path $lsFn2) {
          . $lsFn2
          $trigT = $Matches[1]
          $lessonT = ([string]$text).Trim() -replace '^(【[^】]{1,12}】)?\s*', '' -replace '^(图图)?[，,。\s]*(记住|记着)[，,：:\s]*', ''
          if ($lessonT.Length -gt 80) { $lessonT = $lessonT.Substring(0, 80) }
          $teachOK = $false
          $teachSrc = 'owner'; $teachW = 3; $teachLabel = '主人教的招'
          # 过滤「假教学」：命令/咒语/让她发图/画面描述，这些不是能学的招
          $teachJunkRe = '(//imagine|imagine prompt|后台控制台|输入这段|咒语|发来图片|发张图|画面：|图中的|这张图|帮我画|给我画|画一个|去画|画吧)'
# 2026-11-24 09:20 老大「她还是那句」：主人把她自己的固定台词引用出来、让我改口吻时，
# 那条台词不是「要学的招」，存进去她就照念。这类消息只当纠正，不当教学。
$teachSelfQuoteRe = '(不给摸|手拿开|贴贴也不行|这头不白给|别上手)'
$teachAskChangeRe = '(这一句|这句|每次都|一句|换个说法|换换|改成|别老|太固定|说点别的)'
if (($lessonT -match $teachSelfQuoteRe) -and ($lessonT -match $teachAskChangeRe)) { $teachOK = $false; $lessonT = ''; $teachJunk = $true }
          if ($lessonT -match $teachJunkRe) { $teachOK = $false; $lessonT = '' }
          if ($teachIsOwner) {
            $teachOK = ($lessonT.Length -ge 6)
          } elseif (($lessonT -notmatch $teachBadRe) -and ($lessonT.Length -ge 6)) {
            $teachOK = $true; $teachSrc = 'friend'; $teachW = 2; $teachLabel = '别人教的招'
          }
          if ($teachOK) {
            $okT = Add-Teach -ToolDir $toolDir -Trigger $trigT -Lesson $lessonT -Context $reply -Source $teachSrc -Weight $teachW -Who $teachWho
            if ($okT) { Say ('[可塑性] 记下一条' + $teachLabel + '：' + $lessonT) }
          }
        }
      }
    }
  } catch { }

    if (-not $reply) {
    # 脑子这轮什么都没写出来（常见：能动性判定「不想理」而 skip）→ 别假装是网络卡，静默跳过
    Say '（她这轮没说话，跳过不发）'
    continue
  }
    Say ('用时 ' + [math]::Round(((Get-Date) - $ta).TotalSeconds, 1) + ' 秒 | 回复: ' + $reply)
    # 2026-11-09 22:20 402/降级失败：群里静默；私聊给固定短句，10 分钟冷却（WB 第二十二封 Q3）
    if ($reply -match 'All chat models failed|Insufficient Balance|Error code: 402|LLM 响应错误|APIStatusError') {
      if ($isGroup -eq 1) {
        Say '[balance-402] 群里静默，跳过发送'
        continue
      }
      $cdP = Join-Path $toolDir 'state\balance-402-last.txt'
      $lastP = 0
      try { if (Test-Path $cdP) { $lastP = [long]([System.IO.File]::ReadAllText($cdP, [Text.Encoding]::UTF8)).Trim() } } catch { }
      $nowP = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
      if (($nowP - $lastP) -lt 600000) { Say '[balance-402] 私聊 10 分钟内已提醒过，静默'; continue }
      try { [System.IO.File]::WriteAllText($cdP, [string]$nowP, (New-Object System.Text.UTF8Encoding($false))) } catch { }
      Say '[balance-402] 私聊回固定短句'
      SendMsg 0 $from '余额没了，充上我就能说话。' | Out-Null
      continue
    }

    $target = if ($isGroup -eq 1) { $groupId } else { $from }

    $wantSticker = $false
    $stickerSentNow = $false
    # 2026-11-06：图图能在聊天里直接改的开关（self-config.json）
    $selfCfg = [ordered]@{ stickerCooldownSec = 180; stickerDailyMax = 20; autoSticker = $false; note = '' }
    try {
      $scP = Join-Path $toolDir 'self-config.json'
      if (Test-Path $scP) {
        $scJ = [System.IO.File]::ReadAllText($scP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($k in @($selfCfg.Keys)) { if ($null -ne $scJ.$k) { $selfCfg[$k] = $scJ.$k } }
      }
    } catch { }
    $stkWant = ''
    if (Test-Path $pendP) {
      try { $stkWant = ([System.IO.File]::ReadAllText($pendP, [System.Text.Encoding]::UTF8)).Trim() } catch { }
      try { Remove-Item $pendP -Force -ErrorAction SilentlyContinue } catch { }
      $wantSticker = $true
    }

    # 2026-11-17 11:52 发送前最后净化（图图报「群里说话傻」两案）：
    # ① DSML 工具段整段剥（10:20 实锤泄漏，junkParts 只拦整段、拦不住正文里混 DSML）
    # ② 指令前缀复读剥——模型把自己收到的「（群里自由发言：只接一句…）」原样秃出来（09:13 桥日志实桥收到）
    $reply = ($reply -replace '(?s)<[｜|]{1,3}DSML[｜|]{1,3}[^>]*>.*?</[｜|]{1,3}DSML[｜|]{1,3}>\s*', '')
    $reply = ($reply -replace '(?s)<[｜|]{1,3}DSML[｜|]{1,3}.*$', '')
    $reply = ($reply -replace '（群里自由发言：[^）]*）', '')
    # 拆成多条发：||| 是主分隔符；如果是 2-4 行短句，也按行拆（更像人在打字）
    # 2026-10-28：零宽字符/纯空白/工具结果回显，一律不发（图图说「突然乱发信息」就是这么来的）
    # 2026-11-13 17:40 图图抓包「回了一段乱码」：加垃圾段过滤——替换字符(真乱码)/工具 JSON/XML 泄漏段不发（事实硬伤层，不是表达闸）
    $parts = @($reply -split '\|\|\|' | ForEach-Object { $_.Trim() } | Where-Object {
        $vis = ($_ -replace '[\u200b-\u200f\u2060\ufeff\u00a0\s]', '')
        ($vis.Length -gt 0) -and ($_ -notmatch '^（(真发出去了|没发出去|不知道发哪个群|这句话没有实际内容|要说啥)')
      })
      $junkParts = @($parts | Where-Object {
        ($_ -match '[\uFFFD]') -or
        ($_ -match '^\s*\{["'']') -or
        ($_ -match '"(action|name|arguments|function)"\s*:') -or
        ($_ -match '</?(tool|function|invoke|xml)') -or
        ($_ -match '(『|」){2,}|【工具|<\|') -or
        ($_ -match 'DSML')   # 2026-11-17 11:52 图图抓包 10:20 群里裸奔 DSML 工具调用原文（<｜｜DSML｜｜ invoke…），全角竖线绕过了上面两条正则
      })
      foreach ($jp in $junkParts) { Say ('[垃圾段拦截] 工具格式/乱码段不发：' + $jp.Substring(0, [Math]::Min(40, $jp.Length))) }
      if ($junkParts.Count -gt 0) { $parts = @($parts | Where-Object { $junkParts -notcontains $_ }) }
    # 2026-11-15 06:05 图图：「他好像根本不会用标点」——按行拆会把一句完整的话拆成几条没标点的碎片。
    # 2026-11-15 06:20 图图：「别人家的鱼能一次发一大长串、想起来就补几句」——
    #   只在「每行都是一句完整的话」时才按行拆（以 。！？… 收尾、至少 4 个字），否则整条保留；
    #   分条上限放到 6 条（硬顶 8，2026-11-15 06:40 WB 从 10 收回一档：QQ 十连发像营销号）；要分得更细，她自己用 |||。
    if ($parts.Count -eq 1) {
      $lns = @(($parts[0]) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
      if ($lns.Count -ge 2 -and $lns.Count -le 6) {
        $okLines = $true
        foreach ($ln in $lns) {
          $plainLn = ($ln -replace '[\u200b-\u200f\u2060\ufeff\s]', '')
          # 2026-11-25 图图「她说话不断句了」：放宽行尾闸——她说话本来就不爱打句末标点，
          # 原闸强制 。！？收尾导致十有八九拆不了、整段挤成一条。现在只要不是半句话
          #（逗号/顿号/分号收尾）和超长没标点的行，就按行拆
          if ($plainLn.Length -lt 4 -or ($ln -match '[，,、；;：:]$')) { $okLines = $false; break }
          if ($plainLn.Length -gt 60 -and ($ln -notmatch '[。！？!?…~～]$')) { $okLines = $false; break }
        }
        if ($okLines) { $parts = $lns; Say ('按行发 ' + $lns.Count + ' 条（每行都是完整话）') }
      }
      # 2026-11-25 图图「回复慢就分段多发，别人更快收到」：没换行、没 ||| 的长整段，
      # 按句号切成 2-4 条陆续发——收的人先收到第一句，体感快；总时长不变（图图拍板）
      if ($parts.Count -eq 1) {
        $one = [string]$parts[0]
        $flat = ($one -replace '\s+', '')
        if ($flat.Length -ge 50 -and ($one -notmatch 'https?://|```|^\s*[#>]') -and ($one -notmatch "`n")) {
          $ms2 = [regex]::Matches($one, '[^。！？!?…]*[。！？!?…]+')
          $segs2 = @($ms2 | ForEach-Object { $_.Value.Trim() } | Where-Object { $_ })
          # 尾段=最后一个句末标点之后的残余（贪心剥，别把整段残余重复加一遍）
          $tail2 = ($one -replace '^.*[。！？!?…]+', '').Trim()
          if ($tail2.Length -ge 6) { $segs2 += $tail2 }
          # 碎句（<6 字）并进前一条，防「嗯。哦。」拆出五连发像营销号
          $segs3 = @()
          foreach ($sg in $segs2) {
            if ($sg.Length -lt 6 -and $segs3.Count -gt 0) { $segs3[$segs3.Count - 1] += $sg }
            else { $segs3 += $sg }
          }
          if ($segs3.Count -ge 2 -and $segs3.Count -le 4) { $parts = $segs3; Say ('按句拆发 ' + $segs3.Count + ' 条（整段断句）') }
        }
      }
    }
    if ($parts.Count -gt 8) { $parts = @($parts[0..7]) }
    if ($parts.Count -gt 6) { $parts = @($parts[0..5]) }
    # 2026-11-25 图图实测「五个颜文字一条都收不到」：NapCat retcode=0 但纯符号消息被 QQ 吞
    #（颜文字夹在中文里发就到得了）。拆条后如有纯符号段（无汉字/无英数），并进相邻文字段——
    # 这也正好符合图图定的规矩：颜文字搭在话里少量用，不单发
    if ($parts.Count -gt 1) {
      $cleanP = @()
      foreach ($p2 in $parts) {
        $hasText = ($p2 -match '[\u4e00-\u9fff]|[A-Za-z0-9]')
        if (-not $hasText -and $cleanP.Count -gt 0) { $cleanP[$cleanP.Count - 1] += (' ' + $p2.Trim()) }
        else { $cleanP += $p2 }
      }
      # 开头残留的纯符号段（后面没字可搭）并进下一条
      if ($cleanP.Count -gt 1 -and (($cleanP[0]) -notmatch '[\u4e00-\u9fff]|[A-Za-z0-9]')) {
        $cleanP[1] = ($cleanP[0].Trim() + ' ' + $cleanP[1])
        $cleanP = @($cleanP[1..($cleanP.Count - 1)])
      }
      if ($cleanP.Count -ne $parts.Count) { Say ('纯符号段合并：' + $parts.Count + ' → ' + $cleanP.Count + ' 条（防 QQ 吞纯符号消息）') }
      $parts = $cleanP
    }
    # 2026-11-14 10:45 修发串②：跨群转发轮（头像互动动图已发到别的群）台词只发目标群，
    # 不再往当前对话发同一句——以前群味的台词（@人/冲全群）会同时落到私聊里
    $aiRedNow = ''
    try {
      $aiRedP0 = Join-Path $toolDir 'state\ai-redirect.json'
      if (Test-Path $aiRedP0) {
        $aiRedJ0 = [System.IO.File]::ReadAllText($aiRedP0, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $aiFresh0 = $false
        try { $aiFresh0 = ([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$aiRedJ0.ts) -lt 120000 } catch { }
        if ($aiRedJ0.chatKey -eq [string]$chatKey -and $aiFresh0 -and $aiRedJ0.gid) { $aiRedNow = [string]$aiRedJ0.gid }
      }
    } catch { }
    if ($aiRedNow) { Say ('跨群转发轮：台词只发到群 ' + $aiRedNow + '，当前对话不发') }
    if ($null -eq $script:lastSentMap) { $script:lastSentMap = @{} }
    $firstPart = $true
    foreach ($pt in $parts) {
      $sentKey = ([string]$isGroup) + '|' + ([string]$target) + '|' + $pt
      $lastHit = 0
      try { if ($script:lastSentMap.ContainsKey($sentKey)) { $lastHit = [long]$script:lastSentMap[$sentKey] } } catch { }
      $nowS = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
      # 2026-11-09 22:20 去重：群里 10 分钟不许重复同一句；被点名/图图本人时不砍（除非 10 秒内完全相同）
      $dupWinMs = 10000
      if ($isGroup -eq 1 -and -not $namedPre) { $dupWinMs = 600000 }
      if (($nowS - $lastHit) -lt $dupWinMs) { Say ('[dedup-skip] 刚发过，跳过：' + $pt.Substring(0, [Math]::Min(30, $pt.Length))); continue }
      $script:lastSentMap[$sentKey] = $nowS
      if (-not $firstPart) { Start-Sleep -Milliseconds (Get-Random -Minimum 600 -Maximum 1600) }   # 2026-11-15 连发的打字间隔，别两秒五条
      if ($aiRedNow) { SendMsg 1 ([long]$aiRedNow) $pt | Out-Null } else { SendMsg $isGroup $target $pt | Out-Null }
    if (-not $isGroup) { try { Save-SelfPromise $pt } catch { } }
      $firstPart = $false
    }

    # 2026-11-14 05:11 头像互动跨群转发：动图发到对象那个群了，她的台词也要镜像到那个群（对方群只看到一张没头没尾的图很怪）
    try {
      $aiRedP = Join-Path $toolDir 'state\ai-redirect.json'
      if (Test-Path $aiRedP) {
        $aiRedJ = Get-Content $aiRedP -Raw -Encoding UTF8 | ConvertFrom-Json
        try { Remove-Item $aiRedP -Force -ErrorAction SilentlyContinue } catch { }
        $aiFresh = $false
        try { $aiFresh = ([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$aiRedJ.ts) -lt 120000 } catch { }
        if (-not $aiRedNow -and $aiRedJ.chatKey -eq [string]$chatKey -and $aiFresh -and $aiRedJ.gid) {
          foreach ($pt2 in $parts) { try { SendMsg 1 ([long]$aiRedJ.gid) $pt2 | Out-Null } catch { } }
          Say ('台词镜像到群 ' + $aiRedJ.gid + '（头像互动跨群转发）')
        }
      }
    } catch { }

    # 她说了"我去看看/我打开看看"→ 起独立进程，隔 20-35 秒真去看，再主动发回来
    $fuQueued = $false
    try {
      # 2026-11-13 02:20 假行动闸：声称动手（宽动词）但本轮 0 工具调用 → 一样排补话，让她真去做
      # 2026-11-13 03:12 WB 补「画/做/弄/写/生成」一族：图图抓包「说画完发你却没画」——动词表原来没有画
      $claimTxt = '我(去|这就去|这就|马上|一会儿|等会|回头|先|画完|画好|做完|弄完|弄好|搞完).{0,4}(翻|找|查|评|赞|发|看|搜|扫|列|删|改|点|画|做|弄|写|生成|打开|拉|唱|开嗓|点唱|点歌)|我帮你(翻|找|查|看|评|赞|发|搜|画|做|弄|打开)|我这就开嗓|(画完|画好|弄完|弄好|做完|做好).{0,8}(发你|发给你|发给他|给你看)|我(再|重新|给)你画|画好(了|啦)|(这就|马上|现在|回头|稍后|等下)画|(这就|马上|现在|回头|稍后|等下).{0,3}(唱|点上去|点歌|开嗓|点唱)|(定好了|设好了|改好了|调好了|改到|挪到|推到|往后推|推迟到).{0,8}(提醒|闹钟|叫你|喊你|点|分钟|小时)|画出来(了|啦)|图出来(了|啦)|图画出来(了|啦)|已经(画好|画出来|发你|发给你|发过去|发到)了'
      $fakeAct = (($script:lastTurnTools -eq 0) -and ($reply -match $claimTxt))
      if ($fakeAct) { Say ('[假行动闸] 声称动手但本轮 0 工具调用 → 排补话真做：' + $reply.Substring(0, [Math]::Min(40, $reply.Length))) }
      if ($fakeAct -or ($reply -match '我(去|这就去|这就|马上|一会儿|等会).{0,3}(看看|看一下|查一下|查查|翻翻|找找)|我(打开|点开).{0,3}(看看|看一下)|(等我|让我).{0,3}(看看|查一下|查查)|正在(执行|处理|进行|弄|做|查|找|整理|写)|处理中|马上(弄|做|办|处理)|这就(去|弄|做|办)')) {
        $fuP2 = Join-Path $toolDir 'pending-followup.json'
        $fuObj2 = @{
          promise  = [string]$reply
          userText = [string]$text
          chatKey  = [string]$chatKey
          target   = [string]$target
          isGroup  = [int]$isGroup
          tsMs     = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        } | ConvertTo-Json -Compress
        $oldFu = @()
        try { if (Test-Path $fuP2) { $ofr = [System.IO.File]::ReadAllText($fuP2, [System.Text.Encoding]::UTF8); if ($ofr.Trim()) { $oldFu = @($ofr | ConvertFrom-Json) } } } catch { $oldFu = @() }
        $fuAll = @($fuObj2 | ConvertFrom-Json) + @($oldFu)
        [System.IO.File]::WriteAllText($fuP2, (ConvertTo-Json -InputObject @($fuAll) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'followup.ps1'),'-JsonPath',$fuP2) -WindowStyle Hidden
        $fuQueued = $true
        Say '已排上补话任务（她说要去看）'
      }
      # 2026-11-13 02:30 人际承诺（"等会儿再找你/明早叫你"）→ 记一笔带 due，到点由 pet-remind 主动开口
      if (-not $fuQueued) {
        try {
          $socialTxt = '(我)?(等会儿|等下|待会儿|一会儿|过会儿|回头|稍后|晚点|明早|明天|半小时后|一个?小时后).{0,8}(找你|告诉你|叫你|回你|发你|给你看|给你|说给你|拿给你|跟你说|和你聊|陪你聊)'
          if ($reply -match $socialTxt) {
            $dueMs = [DateTimeOffset]::Now.AddMinutes(8).ToUnixTimeMilliseconds()
            try {
              if ($reply -match '明早|明天早上|明天上午') { $dueMs = ([DateTimeOffset]((Get-Date).Date.AddDays(1).AddHours(8))).ToUnixTimeMilliseconds() }
              $dlMin = 0
              if (($text + ' ' + $reply) -match '([0-9]+|[一二两三四五六七八九十半])\s*个?\s*小时\s*(后|以后)') { $hh = if ($matches[1] -eq '半') { 0 } else { [int]$matches[1] }; $dlMin = $hh * 60; if ($matches[1] -eq '半') { $dlMin = 30 } }
              elseif (($text + ' ' + $reply) -match '半小时|半个?钟头') { $dlMin = 30 }
              elseif (($text + ' ' + $reply) -match '([0-9]+|[一二两三四五六七八九十半])\s*分钟\s*(后|以后)') { $dlMin = if ($matches[1] -eq '半') { 30 } else { [int]$matches[1] } }
              if ($dlMin -gt 0 -and $dlMin -le 240) { $dueMs = [DateTimeOffset]::Now.AddMinutes($dlMin).ToUnixTimeMilliseconds() }
            } catch { }
            $fuP3 = Join-Path $toolDir 'pending-followup.json'
            $oldS = @()
            try { if (Test-Path $fuP3) { $ojs = [System.IO.File]::ReadAllText($fuP3, [System.Text.Encoding]::UTF8); if ($ojs.Trim()) { $oldS = @($ojs | ConvertFrom-Json) } } } catch { $oldS = @() }
            $newS = @([pscustomobject]@{ promise = [string]$reply; userText = [string]$text; chatKey = [string]$chatKey; target = [string]$target; isGroup = [int]$isGroup; tsMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); due = [long]$dueMs })
            [System.IO.File]::WriteAllText($fuP3, (ConvertTo-Json -InputObject @(@($oldS) + $newS) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
            $fuQueued = $true
            $waitMin = [math]::Round(($dueMs - [DateTimeOffset]::Now.ToUnixTimeMilliseconds()) / 60000)
            Say ('[人际承诺] 到点主动开口（' + $waitMin + ' 分钟后）')
          }
        } catch { }
      }
    } catch { }

    # 她调了 send_voice：把文字合成语音再发一条（跟着这次回复）
    $vp2 = Join-Path $toolDir 'pending-voice.txt'
    if (Test-Path $vp2) {
      $vText = ''
      try { $vText = ([System.IO.File]::ReadAllText($vp2, [System.Text.Encoding]::UTF8)).Trim() } catch { }
      try { Remove-Item $vp2 -Force -ErrorAction SilentlyContinue } catch { }
      if ($vText) {
        try {
          $vTxtFile = Join-Path $env:TEMP ('yutu-voicein-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.txt')
          [System.IO.File]::WriteAllText($vTxtFile, $vText, (New-Object System.Text.UTF8Encoding($false)))
          $vOut = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'say-voice.ps1') -TextFile $vTxtFile -Rate -1 -AutoEmotion 2>&1 | Out-String)
          Remove-Item $vTxtFile -Force -ErrorAction SilentlyContinue
          # 2026-11-08 修：say-voice 会先打一行「心情调语速」，取最后一行才是 wav 路径
          $vWav = ''
          try { $vWav = (@($vOut -split "`r?`n") | Where-Object { $_ -match '\.(wav|mp3)$' } | Select-Object -Last 1).Trim() } catch { }
          if (-not $vWav) { $vWav = ([string]$vOut).Trim() }
          if ($vWav -and (Test-Path $vWav)) {
            Start-Sleep -Milliseconds 800
            $okVoice = SendMsg $isGroup $target ('[CQ:record,file=' + $vWav + ']')
            if ($okVoice) { Say '发了一条语音'; Note-Sent '语音' }
            Start-Sleep -Milliseconds 500
            Remove-Item $vWav -Force -ErrorAction SilentlyContinue
          } else {
            Say '语音合成失败'
            # 2026-11-08 合成失败时留个信号，下轮告诉她别谎称「发了」
            try { [System.IO.File]::WriteAllText((Join-Path $toolDir 'state\voice-fail.txt'), [DateTimeOffset]::Now.ToUnixTimeMilliseconds().ToString(), (New-Object System.Text.UTF8Encoding($false))) } catch { }
          }
        } catch { Say ('发语音出错: ' + $_.Exception.Message) }
      }
    }


    # 她嘴上说"发了/给你"却还没真发（快模型常只动嘴）→ 真补一张，别说话不算数
    $claimSend = ($reply -match '发(给)?你了|发你了|给你了|给你发|给你一张|看好了|刚发|刚发你|发出去了|发一张|发几张|发个表情|再发一张')
    $denySend  = ($reply -match '发不出|没法发|没发|不想发|忘发|没有表情|没表情')
    # 2026-12-03 图图：发送已改成工具内同步完成（拿 msgid）。
    # 这条“只要她说发了就真补一张”是让“口头说发了”变成有效的捷径，已拆掉：
    # 她没真发，那句话就不会被补成真的。想发就调 send_sticker。
    if ($false -and -not $wantSticker -and $claimSend -and -not $denySend -and $stickers.Count -gt 0) {
      Say '[claim-send] 已停用补发（发送走工具内同步）'
      $wantSticker = $true
    } else {
      if ($claimSend -and -not $denySend) { Say '[claim-send] 她口头说发了，但没真发——不补发（以后由工具回执包底）' }
    }

    # 她只在想发的时候才发（模型调 send_sticker）；这里再轻轻补一点
    # 私聊约七句补一张，群里更克制（人多，怕吵）
    # 2026-11-06 图图「表情包又用错了」：三种情况不发/特殊处理
    # ①他明确要表情（「发个你开心的表情包」）→ 按他点的情绪挑，且不再走后面的随机逻辑
    # ②这轮在聊表情本身 → 不叠一张（她在解释"那张发岔了"时又发一张最怪）
    # ③道别/正事 → 不发表情
    $stickerAsk = ("$text" -match '(发|来|给我|整|挑)[^，。！？]{0,8}(表情|表情包)|表情包|发张图|来张图|发个图')
    $stickerTalk = ("$text $reply") -match '表情包|表情|那张图|发岔'
    $endy = ("$text $reply") -match '晚安|我睡了|去睡了|睡了|睡吧|拜拜|先这样|去忙|不聊了'
    $forcedPick = $null
    if ($stkWant -and $stkWant -ne '1') {
      # 把她给的情绪词翻成挑图能命中的类别词（开心→笑、气→烦、委屈→难过…）
      $fpMap = @(
        @{ k = '开心|高兴|快乐|笑|哈'; v = '笑 开心' },
        @{ k = '难过|伤心|委屈|哭|泪'; v = '难过 哭' },
        @{ k = '生气|气死|烦|怒|火'; v = '烦 怒' },
        @{ k = '累|困|睡|躺|乏'; v = '累 困' },
        @{ k = '无语|白眼|服了|离谱'; v = '无语' },
        @{ k = '可爱|萌|抱|亲|贴'; v = '可爱 抱' },
        @{ k = '惊|吓|震惊|真的假的'; v = '惊 呆' },
        @{ k = '吃|饿|馋|饭'; v = '吃 饿' },
        @{ k = '哼|傲娇'; v = '哼' },
        @{ k = '困惑|问号|懵'; v = '困惑 懵' }
      )
      $fp = $stkWant
      foreach ($m in $fpMap) { if ($stkWant -match $m.k) { $fp = $m.v; break } }
      $forcedPick = $fp
    }
    if ($forcedPick) { $endy = $false }
    if ($stickerAsk -and -not $endy -and -not $forcedPick) {
      if ($text -match '(开心|高兴|笑|快乐)') { $forcedPick = '开心 笑' }
      elseif ($text -match '(难过|伤心|委屈|哭)') { $forcedPick = '难过 委屈' }
      elseif ($text -match '(生气|气|凶)') { $forcedPick = '生气 烦' }
      elseif ($text -match '(累|困|疲惫)') { $forcedPick = '累 困' }
      elseif ($text -match '(无语|白眼|服了)') { $forcedPick = '无语' }
      else { $forcedPick = '开心 可爱' }
    }
    # 2026-11-06 图图「发不了表情包」：他点名要，就必须发（放在 forcedPick 算完之后，否则永远不触发）
    if ($stickerAsk -and $forcedPick) { $wantSticker = $true }
    if ($selfCfg.autoSticker -and -not $wantSticker -and $stickers.Count -gt 0 -and -not $stickerTalk -and -not $endy) {
      $skipSticker = ($reply -match '难过|哭|难受|抱歉|对不起|生气|不想说话|别烦')
      # 2026-10-31 17:15 图图：别掷骰子，看「合不合适」——她这轮话短、语气轻、话头有情绪/玩笑/撒娇的劲儿，就发一张
      # 2026-10-31 21:55 去掉「嘛|呀|啦|~|～」这些泛语气词（几乎每句都命中，等于没筛）；只留真情绪词
$stickerMood = ("$text $reply") -match '哈哈|笑死|好笑|无语|离谱|哼|讨厌|可爱|想你|抱抱|贴贴|绝了|服了|666|牛|太强|气死|烦|累|困|嘿嘿|唉|呜呜|开心|高兴|辛苦|乖|摸|蹭|真的假的|晚安|早安'
      $lightReply = ($reply.Length -le 45)
      if (-not $skipSticker -and $stickerMood -and $lightReply) { $wantSticker = $true }
      # 2026-11-06 图图「会乱发表情包」：去掉这条随机兜底（没情绪也硬塞一张，最容易被嫌乱）
    }

    # ---- 表情"看情况"：说正事 / 对方情绪重 / 她这轮话长 / 三分钟内刚发过 → 这一轮不发
    # 2026-11-06 图图：「说一会发一会又不发，要等我催」——她嘴上答应「再给你找一张」却没调工具，这轮兜底补一张
  # 2026-11-07：说「我这就发」是在说发表情；但要是这轮说的是发评论/点赞/空间，就别拿表情糊弄
  $spaceTalk = (($text + ' ' + $reply) -match '评论|点评|点赞|空间|动态|说说')
  $promiseStk = (-not $spaceTalk) -and (($reply -match '(翻|找|挑|发|选|整)(几张|一张|两张|几个|一点|一些|几段)') -or ($reply -match '(等我|马上|这就|等会|一会|稍等)(给你)?(翻|找|挑|发)') -or ($reply -match '再(给|帮)?你?(发|找|挑|翻|选)'))
  if (-not $wantSticker -and $promiseStk -and -not $fuQueued -and -not $endy -and -not $serious -and $stickers.Count -gt 0) {
    $wantSticker = $true
    if (-not $forcedPick) { $forcedPick = '开心 可爱' }
    Say '她说再发一张但没调工具 → 兜底补一张'
  }
  if ($wantSticker) {
      $seriousRe = '分手|吵架|难过|委屈|哭|生病|发烧|医院|手术|去世|葬礼|出事了|报警|车祸|住院|面试|考试|挂科|deadline|加班|辞职|工资|借钱|还钱|对不起|抱歉|严肃|认真的事|重要的事|生气|别烦|失望|代码|报错|错误|bug|安装|配置|教程|怎么写|怎么弄|帮我'
      $stkKeyNow = [string]$chatKey
      $lastMs = 0
      try { if ($script:lastStickerAt.ContainsKey($stkKeyNow)) { $lastMs = [long]$script:lastStickerAt[$stkKeyNow] } } catch { }
      $nowMs3 = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
      if ($forcedPick -and $stickerAsk) {
        Say '他点名要表情 → 照发（跳过正事/长度/冷却判断）'
      } elseif (("$text $reply") -match $seriousRe) {
        Say '这轮在说正事/情绪重，表情不发'; $wantSticker = $false
      } elseif (-not $promiseStk -and $reply.Length -gt 80) {
        Say '她这轮说得挺长，表情不发'; $wantSticker = $false
      } elseif (-not $promiseStk -and (($nowMs3 - $lastMs) -lt ([int]$selfCfg.stickerCooldownSec * 1000))) {
        Say ('刚发过表情（冷却 ' + $selfCfg.stickerCooldownSec + ' 秒内），这轮不发'); $wantSticker = $false
      }
    }

    # 表情包日上限（2026-10-27 图图：今天就发了 15 张，太多了）最多 6 张/天
    $stkQuotaP = Join-Path $toolDir 'state\sticker-quota.json'
    $stkSentToday = 0
    try {
      if (Test-Path $stkQuotaP) {
        $sq = [System.IO.File]::ReadAllText($stkQuotaP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([string]$sq.date -eq (Get-Date).ToString('yyyy-MM-dd')) { $stkSentToday = [int]$sq.sent }
      }
    } catch { }
    $stkDailyMax = [int]$selfCfg.stickerDailyMax   # 2026-11-06 图图「会乱发表情包」：恢复日上限（可由 set_my_setting 改）   # 2026-10-31 21:55 不再设日上限（有情绪才发，冷却兜底就够了）   # 2026-10-31 图图嫌 12 张少：今天回 98 轮只发 2 张，上限放到 24（约每 4 轮一张）
    # 2026-11-06 图图：不设日上限了（0 或负数 = 不限），合适就发
    if ($stkDailyMax -gt 0 -and $wantSticker -and $stkSentToday -ge $stkDailyMax -and -not ($stickerAsk -and $forcedPick)) {
      Say ('今天表情包已经发了 ' + $stkSentToday + ' 张，到上限了，这条只发字')
      $wantSticker = $false
    } elseif ($stkDailyMax -gt 0 -and $wantSticker -and $stkSentToday -ge $stkDailyMax) {
      Say ('到日上限了，但他点名要 → 这次照发（' + $stkSentToday + '/' + $stkDailyMax + '）')
    }

    if ($wantSticker) {
      # 2026-11-13 03:20 WB：自制表情包优先——LoRA 画的本体表情包（外观\表情包-自制，文件名=情绪）
      # 情绪按「他说的话+她的回复」匹配；没命中 20% 概率随机给一张，避免刷屏；全走原有冷却/限额/正事闸
      $selfStk = ''
      # 2026-11-13 17:45 图图：自制表情包暂停——生成质量不稳（批量翻车过一轮，重画后仍不如原有库稳），先停用回落原有表情库。
      # 2026-11-13 19:20 图图验收通过 v5 新风格（参考图锚图 img2img：粗描边水彩大头贴纸 15 张，全部人工逐张验收），恢复上线。
      $selfStickerOn = $true
      try {
        $selfDir = Join-Path $toolDir '外观\表情包-自制'
        if ($selfStickerOn -and (Test-Path $selfDir)) {
          $emoRe = [ordered]@{
            '开心' = '开心|高兴|好耶|太好了|不错|厉害|真棒|赞|耶'
            '大笑' = '大笑|笑死|乐死|哈哈|乐了|好玩|笑死我了'
            '无语' = '无语|服了|麻了|尴尬|无奈|绷不住|流汗'
            '害羞' = '害羞|脸红|喜欢|心动|夸|撩|不好意思'
            '生气' = '生气|气死|可恶|恼|怒|气人|哼'
            '困'   = '困|睡|累|熬夜|哈欠|晚安|早点休息'
            '惊讶' = '惊讶|不会吧|真的假的|震惊|好家伙|什么.{0,3}！'
            '委屈' = '委屈|难过|伤心|想哭|可怜|呜呜'
            # 2026-11-13 03:55 图图：自制表情包扩库（6 张新情绪），和原有库按场景混发
            '得意' = '得意|哼哼|骄傲|赢了|厉害吧|看我的|小case|不在话下'
            '哭'   = '哭|泪目|破防|眼泪|好想哭|哭了'
            '偷笑' = '偷笑|嘿嘿|嘻嘻|憋笑|坏笑|狡猾'
            '震惊' = '震惊|离谱|绝了|炸裂|天哪|我靠|不可思议|太离谱'
            '疑惑' = '疑惑|纳闷|搞不懂|看不懂|啥情况|什么意思|问号脸'
            '睡'   = '先睡了|睡了|补觉|秒睡|困死'
          }
          $sceneStk = ("$text $reply" -replace '\s+', '')
          # 2026-11-13 03:55 图图「自制和原有按场景混着发」：情绪命中不再 100% 自制——55% 自制对应情绪 / 45% 落回原有库按语义挑；
          # 未命中 15% 随机自制（原 20%）。两种库都参与，同一情绪偶尔换着来
          foreach ($ek in $emoRe.Keys) {
            if ($sceneStk -match $emoRe[$ek]) {
              $cand = Join-Path $selfDir ('表情包-' + $ek + '.png')
              if ((Test-Path $cand) -and ((Get-Random -Maximum 100) -lt 55)) { $selfStk = $cand; break }
              break   # 情绪命中但这轮让给原有库，不再往下扫别的情绪
            }
          }
          if (-not $selfStk -and ((Get-Random -Maximum 100) -lt 15)) {
            $allSelf = @(Get-ChildItem $selfDir -Filter '表情包-*.png' | ForEach-Object { $_.FullName })
            if ($allSelf.Count -gt 0) { $selfStk = $allSelf[(Get-Random -Maximum $allSelf.Count)] }
          }
        }
      } catch { }
      if ($selfStk) {
        $img = 'file:///' + ($selfStk -replace '\\', '/')
        Say ('自制表情命中：' + (Split-Path $selfStk -Leaf))
        Start-Sleep -Milliseconds 900
        $okStk = SendMsg $isGroup $target ('[CQ:image,file=' + $img + ']')
        if ($okStk) {
          $stickerSentNow = $true
          Say '发了一张自制表情'
          try {
            $stkSentToday = $stkSentToday + 1
            $stkJson = '{"date":"' + (Get-Date).ToString('yyyy-MM-dd') + '","sent":' + $stkSentToday + '}'
            [System.IO.File]::WriteAllText($stkQuotaP, $stkJson, (New-Object System.Text.UTF8Encoding($false)))
          } catch { }
        } else { Say '自制表情发送失败，这条只发字' }
      } elseif ($stickers.Count -gt 0 -or $script:stickerLib.Count -gt 0) {
        # 2026-11-08 修「老发同一张」：先把最近发过的读出来当 avoid，直接传进 Pick-Sticker
        $stkRecentP = Join-Path $toolDir 'state\sticker-recent.json'
        $recentList = @()
        try {
          if (Test-Path $stkRecentP) {
            $rRaw = [System.IO.File]::ReadAllText($stkRecentP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            foreach ($x in @($rRaw)) {
              if ($x -is [string]) { if ($x.Trim()) { $recentList += $x.Trim() } }
              elseif ($x -and $x.value) { foreach ($y in @($x.value)) { if ($y -is [string] -and $y.Trim()) { $recentList += $y.Trim() } } }
            }
          }
        } catch { }
        $recentList = @($recentList | Where-Object { $_ })
        $sceneTxt = if ($stkWant -and $stkWant -ne '1') { [string]$stkWant } else { [string]$text }
        $img = if ($forcedPick) { Pick-Sticker $forcedPick $sceneTxt @($recentList) } else { Pick-Sticker $reply '' @($recentList) }
        $tries = 0
        while ($img -and ($recentList -contains [string]$img) -and $tries -lt 6) {
          $tries++
          $recentList = @($recentList) + @([string]$img)
          $img = if ($forcedPick) { Pick-Sticker $forcedPick $sceneTxt @($recentList) } else { Pick-Sticker $reply '' @($recentList) }
        }
        if ($tries -gt 0) { Say ('刚发过那张，重挑了 ' + $tries + ' 次') }
        if ($img) {
          try {
            $recentList = @((@([string]$img) + @($recentList)) | Select-Object -First 6)
            [System.IO.File]::WriteAllText($stkRecentP, (ConvertTo-Json -InputObject @($recentList) -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
          } catch { }
        }
        if (-not $img) { Say '没有合适的表情，这条只发字' }
        else {
        Start-Sleep -Milliseconds 900
        $okStk = SendMsg $isGroup $target ('[CQ:image,file=' + $img + ']')
        if ($okStk) {
          $stickerSentNow = $true
          Say '发了一张表情'
          # 记一笔：今天已经发了几张表情（2026-10-27 加，配合上面的 6 张/天上限）
          try {
            $stkSentToday = $stkSentToday + 1
            $stkJson = '{"date":"' + (Get-Date).ToString('yyyy-MM-dd') + '","sent":' + $stkSentToday + '}'
            [System.IO.File]::WriteAllText($stkQuotaP, $stkJson, (New-Object System.Text.UTF8Encoding($false)))
          } catch { }
          $dsc = ''
          try { if ($faceMean -and $faceMean.ContainsKey($img)) { $dsc = [string]$faceMean[$img] } } catch { }
          if (-not $dsc) { try { foreach ($it in $script:stickerLib) { if ([string]$it.file -eq [string]$img) { $dsc = [string]$it.desc; break } } } catch { } }
          if (-not $dsc) { $dsc = [System.IO.Path]::GetFileName([string]$img) }
          Note-Sent ('表情：' + $dsc)
          try {
            $stkLastP = Join-Path $toolDir 'state\last-sticker.txt'
            [System.IO.File]::WriteAllText($stkLastP, ($dsc + '|' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds()), (New-Object System.Text.UTF8Encoding($false)))
          } catch { }
          try { $script:lastStickerAt[[string]$chatKey] = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() } catch { }
        } else { Say '表情没发出去' }
        }
      }
    }

    # 2026-11-06 记这一轮发没发表情（连续≥3 轮没发，下轮提示里会提醒她）
    try {
      $curStreak = Get-StickerStreak ([string]$chatKey)
      if ($stickerSentNow) { Set-StickerStreak ([string]$chatKey) 0 }
      else { Set-StickerStreak ([string]$chatKey) ($curStreak + 1) }
    } catch { }
  } catch {
    $em = ''
    try { $em = $_.Exception.ToString() } catch { }
    $st = ''
    try { $st = [string]$_.ScriptStackTrace } catch { }
    Say ('出错: ' + $em + ' @ ' + ($st -replace "`r?`n", ' | '))
    Start-Sleep -Milliseconds 300
  }
}
