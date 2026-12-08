# pet-douyin-comment.ps1 -- 抖音评论区互动值守：别人回复/评论她 → 生成回复 → 发回评论区
# 2026-11-14 07:30 新建（图图要求：她在其他评论区发的评论被人回复时能接得上话）
# 2026-11-14 09:52 图图：作品评论区有人留言也要回，但挑想回的回（不想回输出「不回」跳过）；
#       场景两分：「评论了你的作品」=自己作品被留言 / 「回复了你的评论」=别人接她的话
# 链路：douyin-comment-watch.py scan（通知面板新互动）→ read（点进视频读原文）→
#       pet-brain.ps1 生成回复（ChatKey douyin-cmt-<名>，独立记忆，可答「不回」）→ douyin-feed.py reply（楼中楼发送）
# 配额：每人每天 2 条、每天总量 30 条（2026-11-16 16:15 图图「别很吵」收紧：3/50→2/30）；纯点赞不回应；首轮只记基线
# 临时文件固定名复用（09:50 修：随机名+每次删被 bulk delete guard 拦到循环空转）
param([int]$IntervalSec = 300)

# 2026-12-04 用户要求关闭：作品评论区/她的评论被回复时自动回评
# 开关：存在 D:\dsh-pet-tools\state\douyin-comment-off.flag 即停；删掉该文件即恢复
if (Test-Path 'D:\dsh-pet-tools\state\douyin-comment-off.flag') {
  Write-Host ((Get-Date -Format 'MM-dd HH:mm:ss') + ' [OFF] comment auto-reply disabled by flag, exit')
  exit 0
}

$ErrorActionPreference = 'Continue'
$d = 'D:\dsh-pet-tools'
$LogP = Join-Path $d 'douyin-comment-replies.log'

# 代理大小写并存会让 Start-Process 起子进程崩，本进程先清（05:41 实测踩坑）
foreach ($px in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) {
  Remove-Item ("Env:" + $px) -ErrorAction SilentlyContinue
}

# 单实例锁
$mtx = New-Object System.Threading.Mutex($false, 'Global\dsh-douyin-comment')
if (-not $mtx.WaitOne(0)) { exit 0 }

function Clean-OutText([string]$t) {
  if (-not $t) { return $t }
  $x = $t
  $x = [regex]::Replace($x, '(?is)<tool_call>.*?</tool_call>', '')
  $x = [regex]::Replace($x, '(?is)<[^<>]{0,80}(DSML|tool_call)[^<>]{0,80}>', '')
  $x = [regex]::Replace($x, '(?im)^\s*(invoke\s+name|parameter\s+name)\b.*$', '')
  $x = [regex]::Replace($x, '(?im)^\s*[{}]?\s*"[a-zA-Z_]\w{0,20}"\s*:.*$', '')
  $x = [regex]::Replace($x, '(?im)^\s*(DSML|ini|<\||\|>)\s*$', '')
  $x = [regex]::Replace($x, '(?im)^\s*run_command\s*\(.*$', '')
  return $x.Trim()
}

function Say([string]$m) {
  $line = (Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m
  Write-Host $line
  try { [IO.File]::AppendAllText($LogP, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) } catch { }
}

function Invoke-Py($pyArgs, $timeoutSec) {
  # 2026-11-14 09:50 修：临时文件改固定名复用（覆盖写），不再每次删——
  # 09:35 起 bulk delete guard 把 Remove-Item 全拦了，每轮异常、循环空转
  $outP = Join-Path $d '_dcw-last-out.json'
  $errP = Join-Path $d '_dcw-last-err.log'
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

Say ('评论区值守启动，间隔 ' + $IntervalSec + 's')
$firstScan = $true
$quotaP = Join-Path $d 'douyin-comment-quota.json'

# 2026-11-16 15:50 ack：条目处理完（回了/明确不回/永久失败）才补标 seen；
#   之前 scan 预标 seen，读/回失败一次就永久丢失（小冰鱼 10:40 案）。ack 不开浏览器，秒回。
function Invoke-Ack([string]$key) {
  if (-not $key) { return }
  try { Invoke-Py @((Join-Path $d 'douyin-comment-watch.py'), 'ack', $key, '--out', (Join-Path $d '_dcw-ack.json')) 30 | Out-Null } catch { }
}

while ($true) {
  try {
    $scanRaw = Invoke-Py @((Join-Path $d 'douyin-comment-watch.py'), 'scan', '--out', (Join-Path $d '_dcw-scan.json')) 120
    if (($scanRaw -match '^TIMEOUT') -or ($scanRaw -match '^ERR') -or ($scanRaw -match 'BUSY')) {
      Say ('scan 没成: ' + $scanRaw.Substring(0, [Math]::Min(80, $scanRaw.Length)))
      Start-Sleep -Seconds $IntervalSec; continue
    }
    $scan = $null
    try { $scan = $scanRaw | ConvertFrom-Json } catch { }
    if (-not $scan -or -not $scan.ok) { Start-Sleep -Seconds $IntervalSec; continue }

    $news = @($scan.new)
    if ($news.Count -eq 0) { Start-Sleep -Seconds $IntervalSec; continue }

    if ($firstScan) {
      $firstScan = $false
      # 2026-11-17 22:25 图图抓到 Exino 案：重启首轮把面板存量全部静默吞掉（今天 12:07-20:21 死 8 小时，
      #   这窗口里「回复了你的评论」全被 20:21 重启基线吃掉，一条日志不留）。
      #   改成：基线里够新的（刚刚/N分钟前/N小时前，最多 5 条）照常走回复流程，只把老条目记已读。
      $fresh = @($news | Where-Object { ([string]$_.'time') -match '刚刚|分钟前|小时前|^\d{1,2}:\d{2}$' } | Select-Object -First 5)
      $stale = @($news | Where-Object { ([string]$_.'time') -notmatch '刚刚|分钟前|小时前|^\d{1,2}:\d{2}$' })
      foreach ($b in $stale) { Invoke-Ack (([string]$b.user) + '|' + ([string]$b.action) + '|' + ([string]$b.time)) }
      if ($fresh.Count -eq 0) {
        Say ('首轮：基线 ' + $news.Count + ' 条全是旧的，记已读不回')
        Start-Sleep -Seconds $IntervalSec; continue
      }
      Say ('首轮：基线 ' + $news.Count + ' 条，够新的 ' + $fresh.Count + ' 条照常回，旧 ' + $stale.Count + ' 条记已读')
      $news = $fresh
    }
    $firstScan = $false

    # 每日配额
    $day = (Get-Date -Format 'yyyy-MM-dd')
    $total = 0
    $users = @{}
    try {
      if (Test-Path $quotaP) {
        $q = Get-Content $quotaP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$q.day -eq $day) { $total = [int]$q.total; $q.users.PSObject.Properties | ForEach-Object { $users[$_.Name] = [int]$_.Value } }
      }
    } catch { }

    # 2026-11-16 16:15 图图「别很吵」：同一批通知里同一个人只回最新一条，前面的 ack 掉不回——
    #   她对着同一个人连回好几条就是刷屏
    $latestByName = @{}
    foreach ($item in $news) {
      $latestByName[[string]$item.user] = $item
    }

    foreach ($item in $news) {
      $name = [string]$item.user
      $act = [string]$item.action
      # 2026-11-18：API 版条目带稳定 key（cid），UI 版无 key 时按原格式拼
      if ($item.key) { $itemKey = [string]$item.key } else { $itemKey = $name + '|' + $act + '|' + ([string]$item.time) }
      if (-not [object]::ReferenceEquals($latestByName[$name], $item) -and $news.Count -gt 1) {
        Say ('[' + $name + '] 同一批多条，只回最新一条')
        Invoke-Ack $itemKey
        continue
      }
      if ($total -ge 30) { Say '今日回复总量到 30，收工'; Invoke-Ack $itemKey; break }
      $cnt = 0
      if ($users.ContainsKey($name)) { $cnt = $users[$name] }
      if ($cnt -ge 2) { Say ('[' + $name + '] 今日已回 2 条，够了别追着聊'); Invoke-Ack $itemKey; continue }

      # 读原文：2026-11-18 改 API 版——scan 已带 video_id 时直接开视频页（不碰会沉没的通知面板）；
      # UI 兜底条目没有 video_id，仍走旧 read（面板点击）
      if ($item.video_id) {
        $readRaw = Invoke-Py @((Join-Path $d 'douyin-comment-watch.py'), 'readvid', ([string]$item.video_id), $name) 150
      } else {
        $readRaw = Invoke-Py @((Join-Path $d 'douyin-comment-watch.py'), 'read', $name, '回复') 150
        if (($readRaw -match '^TIMEOUT') -or ($readRaw -notmatch '"ok"\s*:\s*true')) {
          # read 动作词放宽重试一次（面板条目文案可能是「回复了你的评论」以外的说法）
          $readRaw = Invoke-Py @((Join-Path $d 'douyin-comment-watch.py'), 'read', $name, '') 150
        }
      }
      if (($readRaw -match '^TIMEOUT') -or ($readRaw -notmatch '"ok"\s*:\s*true')) {
        # 2026-11-18：同一 key 连败 3 次就 ack 放弃（条目可能已被删/折叠），防死循环重试
        $failP = Join-Path $d 'state\douyin-cmt-readfail.json'
        $fails = @{}
        try { $fj = Get-Content $failP -Raw -Encoding UTF8 | ConvertFrom-Json; $fj.PSObject.Properties | ForEach-Object { $fails[$_.Name] = [int]$_.Value } } catch { }
        $fails[$itemKey] = ([int]$fails[$itemKey]) + 1
        $failJson = $fails | ConvertTo-Json -Compress
        if ($fails[$itemKey] -ge 3) {
          Say ('[' + $name + '] 读原文连败 3 次，放弃这条（记已读）')
          $fails.Remove($itemKey)
          $failJson = $fails | ConvertTo-Json -Compress
          try { [IO.File]::WriteAllText($failP, $failJson, (New-Object Text.UTF8Encoding($false))) } catch { }
          Invoke-Ack $itemKey
          continue
        }
        try { [IO.File]::WriteAllText($failP, $failJson, (New-Object Text.UTF8Encoding($false))) } catch { }
        Say ('[' + $name + '] 读原文失败（第 ' + $fails[$itemKey] + ' 次），下轮重试'); continue   # 不 ack，下轮 scan 重报
      }
      $rd = $readRaw | ConvertFrom-Json
      $vidId = [string]$rd.video_id
      if (-not $vidId) { Say ('[' + $name + '] 没拿到视频 id，跳过'); Invoke-Ack $itemKey; continue }
      # 2026-11-17 22:55：视频描述进上下文——她得知道视频讲什么才能接得住话
      $vDesc = [string]$rd.video_desc
      Say ('[' + $name + '] 视频描述: ' + $(if ($vDesc) { $vDesc.Substring(0, [Math]::Min(40, $vDesc.Length)) } else { '(没抓到)' }))

      # 2026-11-18 16:00 图图拍板：评论区只回自己作品的评论区；别人视频下的（含回复了你的评论）一律不回
      # 判定优先 readvid 的 own_video（自己 sec_uid 对比，改名也不怕）；没有该字段时退回昵称匹配
      $vAuthor = [string]$rd.author
      $ownNames = @('呆呆的大肥鱼', '鱼图')
      $isOwn = $true
      if ($rd.PSObject.Properties['own_video'] -and $null -ne $rd.own_video) { $isOwn = [bool]$rd.own_video }
      elseif ($vAuthor) { $isOwn = (@($ownNames | Where-Object { $vAuthor -match [regex]::Escape($_) }).Count -gt 0) }
      if (-not $isOwn) {
        Say ('[' + $name + '] 视频是「' + $vAuthor + '」的，不是自己作品，不回')
        Invoke-Ack $itemKey
        continue
      }

      # 评论区上下文：对方的原话 + 她自己的原评论
      $theirText = ''
      $myText = ''
      $ctxLines = @()
      try {
        foreach ($c in $rd.comments) {
          $a = [string]$c.author
          $t = [string]$c.text
          $ctxLines += ($a + '：' + $t)
          if (-not $theirText -and $a -like ('*' + $name + '*')) { $theirText = $t }
          if (-not $myText -and $a -eq '鱼图') { $myText = $t }
        }
      } catch { }
      # 2026-11-18：API 版 scan 已带评论原文，优先用（不再「通知里没带原文」盲回）
      if (-not $theirText -and $item.text) { $theirText = [string]$item.text }
      if (-not $theirText) { $theirText = '(' + $act + '——通知里没带原文)' }
      $ctxTxt = ''
      if ($ctxLines.Count -gt 0) { $ctxTxt = '这个视频评论区最近的话（作者：内容）：' + "`n" + (($ctxLines | Select-Object -First 10) -join "`n") + "`n" }

      Say ('[' + $name + '] ' + $act + '：' + $theirText.Substring(0, [Math]::Min(50, $theirText.Length)))

      # 2026-11-14 09:52 图图：评论有选择性地回——她有想回的才回，不想回就不回
      # 场景区分：评论了你的作品=她自己的作品被人留言；回复了你的评论=她在别人评论区留的评论被接话
      # 2026-11-17 22:55（图图怕她胡言乱语）：视频内容进提示词；原文没抓到时明说「没看到原话」，防她装看到了瞎接
      $vTxt = ''
      if ($vDesc) { $vTxt = '这个视频的内容是：「' + $vDesc + '」。' }
      $blindTxt = ''
      if (-not $theirText -or $theirText -match '通知里没带原文') { $blindTxt = '注意：你其实没看到对方说的原话，别装作看到了，只顺着你自己那条评论往下说，或者坦白问他刚才说了什么。' }
      $isMyWork = ($act -match '评论了你的作品|评论了你发的|评论你的作品')
      if ($isMyWork) {
        $sceneTxt = '这是你自己发的抖音作品' + $(if ($vDesc) { '（内容：「' + $vDesc + '」）' } else { '' }) + '，网友「' + $name + '」来你的评论区留言：「' + $theirText + '」。'
        $sceneTxt += '正常留言默认都接一句；广告、抬杠的、纯表情包、看不懂的直接不回。'
      } else {
        $sceneTxt = '你在抖音一个视频的评论区留了评论（' + $(if ($myText) { '你评论的是：「' + $myText + '」' } else { '' }) + '），网友「' + $name + '」' + $act + '：「' + $theirText + '」。' + $vTxt
        $sceneTxt += '对方真诚接话、问你的默认都接一句；广告、杠精、纯表情包、看不懂的直接不回。' + $blindTxt
      }
      $prompt = '【内部】' + $sceneTxt + $ctxTxt + '想回就输出一句自然的话（8-30 字，最多两句）：像刷到顺手回的真人网友，接住对方说的话，别客服腔、别自我介绍模板。2026-11-16 图图定的安静规矩：一句说完就收，别反问句收尾（「你觉得呢」「要不要一起」这类少用，整场对话最多一个问句）、别每条都带图（特别搭才带）、对方夸你就大方谢、抬杠就一句话轻轻收尾不纠缠；别发链接、别问隐私、别提你在用工具。想配一张自己的表情包就在回复最后另起一行写「带图：情绪名」（可选情绪：开心/大笑/无语/害羞/生气/困/惊讶/委屈/得意/哭/偷笑/震惊/疑惑/睡/伸懒腰），觉得特别搭才配，多数时候不用配。不想回就只输出「不回」两个字，别解释。直接输出内容本身，别加引号和解释。'
      $chatKey = 'douyin-cmt-' + (($name -replace '[^\p{L}\p{Nd}]', '') -replace '^(.{0,16}).*', '$1')
      $reply = ''
      try {
        $reply = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -Text $prompt -ChatKey $chatKey -Owner 0 -Tag auto 2>&1 | Out-String).Trim()
      } catch { }
      $reply = (($reply -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
$reply = Clean-OutText $reply
      if ($reply -eq '@@SILENT@@') { Say ('[' + $name + '] 静默协议：这轮不发'); Invoke-Ack $itemKey; continue }
      if ($reply -match '^\s*不回\s*[。.!！～]?\s*$') { Say ('[' + $name + '] 她选择不回'); Invoke-Ack $itemKey; continue }
      if (-not $reply -or $reply.Length -lt 2) { Say ('[' + $name + '] 没生成出回复，跳过'); Invoke-Ack $itemKey; continue }

      # 2026-11-14 10:35 图图：评论/回复可以带表情包——她回「带图：情绪名」就带上自制表情包
      $imgPath = ''
      $replyTxt = $reply
      try {
        $m2 = [regex]::Match($reply, '(?im)^\s*带图\s*[:：]\s*(.+?)\s*$')
        if ($m2.Success) {
          $emo = $m2.Groups[1].Value.Trim()
          $selfDir2 = Join-Path $d '外观\表情包-自制'
          # 先精确匹配情绪名，匹配不到就模糊找文件名含该词的
          $cand2 = Join-Path $selfDir2 ('表情包-' + $emo + '.png')
          if (Test-Path $cand2) { $imgPath = $cand2 }
          elseif (Test-Path $selfDir2) {
            $fz = @(Get-ChildItem $selfDir2 -Filter '*.png' | Where-Object { $_.BaseName -like ('*' + $emo + '*') } | Select-Object -First 1)
            if ($fz.Count -gt 0) { $imgPath = $fz[0].FullName }
          }
          if ($imgPath) { Say ('[' + $name + '] 配表情：' + (Split-Path $imgPath -Leaf)) }
          # 不管图有没有找到，这行指令都从正文里剥掉
          $replyTxt = ((($reply -split "`r?`n") | Where-Object { $_ -notmatch '(?im)^\s*带图\s*[:：]' }) -join "`n").Trim()
        }
      } catch { }
      if (-not $replyTxt -or $replyTxt.Length -lt 2) {
        if (-not $imgPath) { Say ('[' + $name + '] 剥掉带图行后正文空了且没图，跳过'); Invoke-Ack $itemKey; continue }
        $replyTxt = ''  # 纯表情包评论：只带图不发字
      }

      # 发送（严格楼中楼：只准在对方评论下回复，feed.py 已砍 @ 兜底）；她要了表情包就把图带上
      $sendArgs = @((Join-Path $d 'douyin-feed.py'), 'reply', $vidId, $name, $replyTxt)
      if ($imgPath) { $sendArgs += $imgPath }
      # 2026-11-18 16:00 加原话锚点：同名多人评论时锁定要回的那条（取对方原话前 10 字）
      $anchorTxt = ([string]$theirText) -replace '\s', ''
      if ($anchorTxt.Length -gt 10) { $anchorTxt = $anchorTxt.Substring(0, 10) }
      if ($anchorTxt.Length -ge 4) { $sendArgs += @('--anchor', $anchorTxt) }
      $sendArgs += @('--out', (Join-Path $d '_dcw-send.json'))
      $sendRaw = Invoke-Py $sendArgs 170
      if ($sendRaw -match '"ok"\s*:\s*true' -and $sendRaw -match '"replied"\s*:\s*true|commented') {
        $total++; $users[$name] = $cnt + 1
        @{ day = $day; total = $total; users = $users } | ConvertTo-Json -Depth 4 -Compress | Set-Content $quotaP -Encoding UTF8
        Invoke-Ack $itemKey   # 2026-11-16 15:50：回成了才标 seen
        Say ('[' + $name + '] 已回：' + $reply.Substring(0, [Math]::Min(60, $reply.Length)))
        try { . (Join-Path $d 'lived.ps1'); $lvWhat = if ($replyTxt -and $replyTxt.Length -ge 2) { '在「' + $name + '」的评论下回了：' + $replyTxt.Substring(0, [Math]::Min(20, $replyTxt.Length)) } else { '在「' + $name + '」的评论下回了个表情包' }; Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_comment' -What $lvWhat } catch { }
      } elseif ($sendRaw -match 'BUSY') {
        Say ('[' + $name + '] 发送被锁挡（BUSY），下轮重试')   # 2026-11-16 15:50：不 ack，下轮重发
      } else {
        Say ('[' + $name + '] 发送没成: ' + $sendRaw.Substring(0, [Math]::Min(100, $sendRaw.Length)))
        Invoke-Ack $itemKey   # 永久性失败（审核/找不到评论等），重试无意义，ack 掉防死循环
      }
      Start-Sleep -Seconds 8
    }
  } catch {
    Say ('轮次异常: ' + $_.Exception.Message)
  }
  Start-Sleep -Seconds $IntervalSec
}
