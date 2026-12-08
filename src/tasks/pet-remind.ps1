param([int]$MorningFrom = 6, [int]$MorningTo = 11)

# pet-remind.ps1 -- 到点提醒（每分钟跑一次）
#
# 防重复：发成功就立刻从列表删掉；发送失败才保留重试。
$ErrorActionPreference = 'Stop'
$d = "D:\dsh-pet-tools"
$rf = Join-Path $d 'reminders.json'
$lf = Join-Path $d 'remind-log.txt'
if (-not (Test-Path $rf)) { exit 0 }

# 2026-10-28：单实例锁。计划任务每分钟一次、手工/看门狗也可能同时拉起，
# 两个实例会把同一条到点提醒各发一遍。锁文件 45 秒内有效，崩了会自然过期。
$lockP = Join-Path $d 'state\pet-remind.lock'
try {
  if (Test-Path $lockP) {
    $ageS = ((Get-Date) - (Get-Item $lockP).LastWriteTime).TotalSeconds
    if ($ageS -lt 45) { exit 0 }
  }
  [System.IO.File]::WriteAllText($lockP, [string]$PID, (New-Object System.Text.UTF8Encoding($false)))
} catch { }

function Log([string]$m) {
  try { [System.IO.File]::AppendAllText($lf, ((Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + $m + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
}

# 读列表（带重试）
$list = @()
for ($i = 0; $i -lt 3; $i++) {
  try {
    $raw = [System.IO.File]::ReadAllText($rf, [System.Text.Encoding]::UTF8)
    if ($raw.Trim() -and $raw.Trim() -ne '[]') {
      # 2026-10-28：文件可能被写成嵌套数组（[[{...},{...}]]）或 {value:[...]} 包装，
      # 旧读法会把"整条数组"当成一条提醒 → 文本被拼两遍、到点判断错。这里统一拍平。
      $flatR = @()
      $walkR = { param($o)
        if ($null -eq $o) { return }
        if ($o -is [array]) { foreach ($x in $o) { & $walkR $x }; return }
        if ($o.PSObject.Properties['value'] -and $o.PSObject.Properties['Count']) { & $walkR $o.value; return }
        if ($o.PSObject.Properties['text'] -and $o.PSObject.Properties['ts']) {
          $tt = 0L
          try { $tt = [long]@($o.ts)[0] } catch { return }
          $repR = if ($o.PSObject.Properties['repeat']) { [string]$o.repeat } else { '' }
          $whR = if ($o.PSObject.Properties['who']) { [string]@($o.who)[0] } else { '' }
          $script:flatR += @{ text = [string]$o.text; ts = $tt; repeat = $repR; who = $whR }
        }
      }
      & $walkR ($raw | ConvertFrom-Json)
      $list = @($flatR)
    }
    break
  } catch { Start-Sleep -Milliseconds 300 }
}
# 没有到点提醒也要继续往下走（后面还有"到点主动找图图"要处理）
if ($list.Count -eq 0) { $list = @() }

$cfg = [System.IO.File]::ReadAllText((Join-Path $d 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json

# 2026-11-13 02:30：到点主动开口（不再干等她先说话）。叫早场景他在睡觉，必须主动。
function Send-Proactive([string]$hint) {
  $msg = ''
  try {
    $inP = Join-Path $d 'inbox-remind-active.txt'
    [System.IO.File]::WriteAllText($inP, $hint, (New-Object System.Text.UTF8Encoding($false)))
    $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP -ChatKey followup -NoHistory -Owner 1
    if (Test-Path (Join-Path $d 'last-reply.txt')) { $msg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
    Remove-Item $inP -Force -ErrorAction SilentlyContinue
  } catch { $msg = '' }
  if ($msg -match 'Traceback|操作出错|操作失败|我查了：|工具|Error|Exception|空间操作|@@') { $msg = '' }
  if (-not $msg) { Log '到点主动开口：没生成出话，退回队列'; return $false }
  if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 120) }
  try {
    $body = @{ user_id = $cfg.targets[0]; message = $msg } | ConvertTo-Json -Compress
    Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 20 | Out-Null
    Log ('到点主动开口（提醒）：' + $msg)
    return $true
  } catch { Log ('到点主动开口失败：' + $_.Exception.Message); return $false }
}
$now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
$ownerQq = [string]($cfg.targets | Select-Object -First 1)
$keep = @()

# 2026-11-16 11:40 河下心案（图图 11:27 报「她答应 11:23 叫她没叫」）：
# 非图图的提醒（who=对方QQ）到期后直发对方——先生成一句她自己的话再发，不裸发系统腔；
# 失败保留重试。图图的提醒（who 空）走原路：主动开口或进 remind-due 队列等她自己说。
function Send-ToFriend([string]$qqId, [string]$reminderText) {
  $msg = ''
  try {
    $inP2 = Join-Path $d 'inbox-remind-friend.txt'
    $hint2 = '（你之前答应对方的提醒到点了：' + $reminderText + '。用一句日常话主动发给对方，别提定时/系统/闹钟，别说"提醒已到"。比说好的时间晚了就顺口说一句来晚了。）'
    [System.IO.File]::WriteAllText($inP2, $hint2, (New-Object System.Text.UTF8Encoding($false)))
    $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP2 -ChatKey ('private-' + $qqId) -Owner 0 -Tag auto
    if (Test-Path (Join-Path $d 'last-reply.txt')) { $msg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
    Remove-Item $inP2 -Force -ErrorAction SilentlyContinue
  } catch { $msg = '' }
  if ($msg -match 'Traceback|操作出错|操作失败|我查了：|工具|Error|Exception|空间操作|@@') { $msg = '' }
  if (-not $msg) { Log ('对方提醒：没生成出话 ' + $qqId); return $false }
  if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) }
  try {
    $body2 = @{ user_id = $qqId; message = $msg } | ConvertTo-Json -Compress
    Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body2)) -TimeoutSec 20 | Out-Null
    Log ('提醒直发对方 ' + $qqId + '：' + $msg)
    return $true
  } catch { Log ('提醒直发对方失败 ' + $qqId + '：' + $_.Exception.Message); return $false }
}

# 2026-10-28：记下"这次真发出去的条目"，最后按它从最新文件里删（不整体覆盖，防并发丢提醒）
$sentKeys = @{}
$script:resched = @{}

$seen = @{}
foreach ($r in $list) {
  try {
    if (-not ([string]$r.text).Trim()) { Log '丢弃空提醒'; continue }
    $tsRaw = $r.ts
    $tsVal = 0L
    if ($tsRaw -is [array]) { if (@($tsRaw).Count -gt 0) { $tsVal = [long]@($tsRaw)[0] } } else { $tsVal = [long]$tsRaw }
    $dk = ([string]$r.text) + '|' + ([string]$tsVal)
    if ($seen.ContainsKey($dk)) { Log '丢弃重复提醒'; continue }
    $seen[$dk] = $true
    if ($tsVal -gt $now) { $keep += $r; continue }
  } catch { Log ('坏提醒，跳过：' + $_.Exception.Message); continue }
  # 2026-10-30 图图：她设的提醒别当消息发出来（一冒出来就像系统通知，而且她自己也说不上来）。
  # 到点的事只进 state\remind-due.json，下一轮塞进她自己的提示词，由她自己决定怎么说/怎么做。
  # 2026-11-13 02:30：他 15 分钟没说话（可能睡了/忙）或叫早时段 → 直接主动发一句；否则仍走队列等她开口
  # 2026-11-16 11:40 河下心案：非图图的提醒（who=对方QQ）直发对方，绝不进图图的 remind-due 队列
  $whoR = ''
  try { $whoR = [string]$r['who'] } catch { }
  $isFriendRem = ($whoR -match '^\d+$') -and ($whoR -ne $ownerQq)
  $proactive = $false
  try {
    $lastSeen = ''
    try { $sp = Join-Path $d 'chat-last-seen.json'; if (Test-Path $sp) { $sm = [System.IO.File]::ReadAllText($sp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json; if ($sm.private) { $lastSeen = [string]$sm.private } } } catch { }
    $gapMin = 9999.0
    if ($lastSeen) { try { $gapMin = ((Get-Date) - [datetime]::Parse($lastSeen)).TotalMinutes } catch { } }
    $hrNow = (Get-Date).Hour
    $isMorning = ((([string]$r.text) -match '起床|叫早|叫醒') -and ($hrNow -ge $MorningFrom) -and ($hrNow -lt $MorningTo))
    if ($isMorning -or ($gapMin -ge 15)) { $proactive = $true }
  } catch { }
  $wasSent = $false
  if ($isFriendRem) {
    $wasSent = Send-ToFriend $whoR ([string]$r.text)
    if (-not $wasSent) { Log ('到点（对方直发失败，保留重试）：' + [string]$r.text); $keep += $r; continue }
  } elseif ($proactive) {
    $hint = '【图图】（你之前给他定的提醒到点了：' + [string]$r.text + '。用一句日常话主动开口提醒他，别提定时/系统/闹钟，别说"你设的提醒"，别问他要不要。）'
    $wasSent = Send-Proactive $hint
  }
  try {
    if (-not $wasSent) {
      . (Join-Path $d 'store.ps1')
      Add-StateListItem -Root $d -Name 'remind-due.json' -KeepHours 12 -RequireField 'text' -Item ([ordered]@{ text = [string]$r.text; ts = $tsVal; dueAt = (Get-Date).ToString('yyyy-MM-dd HH:mm') }) | Out-Null
      Log ('到点（不直发，交给她自己）：' + [string]$r.text)
    } else {
      Log ('到点（已主动发出）：' + [string]$r.text)
    }
    # 2026-11-17 09:05 图图拍板：提醒触发过就从列表删（防反复惦记，sentKeys 已有），
    # 但删之前留经历痕（lived-remind.jsonl）——她要记得自己提醒过，他问起能答上来。
    try {
      . (Join-Path $d 'lived.ps1')
      $lvWho2 = if ($isFriendRem) { '对方' } else { '他' }
      $lvAct2 = if ($wasSent) { ('到点提醒了' + $lvWho2 + '：「' + ([string]$r.text) + '」') } else { ('到点了，心里记着要跟他提「' + ([string]$r.text) + '」') }
      Add-Lived -ToolDir $d -Src 'remind' -Kind 'remind_fire' -What $lvAct2
    } catch { }
    $repR2 = if ($r.ContainsKey('repeat')) { [string]$r.repeat } else { '' }
    if ($repR2 -eq 'daily') {
      # 2026-11-13 02:45：每日提醒只重排，不删
      $nextR = $tsVal + 86400000
      while ($nextR -le $now) { $nextR += 86400000 }
      $script:resched[$dk] = @{ text = [string]$r.text; ts = [long]$nextR; who = if ($r.ContainsKey('who')) { [string]$r['who'] } else { '' } }
      Log ('每日提醒（' + $(if ($wasSent) { '已主动发出' } else { '已入队' }) + '），下次：' + ([DateTimeOffset]::FromUnixTimeMilliseconds([long]$nextR)).LocalDateTime.ToString('MM-dd HH:mm'))
    } else {
      $sentKeys[([string]$r.text) + '|' + ([string]$r.ts)] = $true
    }
  } catch {
    if (-not $wasSent) { Log ('到点但记队列失败（保留重试）：' + [string]$r.text); $keep += $r }
  }

}

# 2026-10-28：重读最新文件后，只删「这次真发出去的」条目。
# 旧写法整体覆盖 $keep，会把她刚定下的新提醒冲掉（提醒被悄悄丢掉，她嘴上说"定好了"却没有）。
$cur = @()
try {
  $rawC = [System.IO.File]::ReadAllText($rf, [System.Text.Encoding]::UTF8)
  if ($rawC.Trim() -and $rawC.Trim() -ne '[]') {
    $flatC = @()
    $walkC = { param($o)
      if ($null -eq $o) { return }
      if ($o -is [array]) { foreach ($x in $o) { & $walkC $x }; return }
      if ($o.PSObject.Properties['value'] -and $o.PSObject.Properties['Count']) { & $walkC $o.value; return }
      if ($o.PSObject.Properties['text'] -and $o.PSObject.Properties['ts']) {
        $tt = 0L
        try { $tt = [long]@($o.ts)[0] } catch { return }
        $repC = if ($o.PSObject.Properties['repeat']) { [string]$o.repeat } else { '' }
        $script:flatC += @{ text = [string]$o.text; ts = $tt; repeat = $repC }
      }
    }
    & $walkC ($rawC | ConvertFrom-Json)
    $cur = @($flatC)
  }
} catch { }
$keepF = @()
foreach ($c in $cur) {
  $ck = ([string]$c.text) + '|' + ([string]$c.ts)
  if ($sentKeys.ContainsKey($ck)) { continue }
  if ($script:resched.ContainsKey($ck)) { continue }
  $keepF += $c
}
foreach ($rk in @($script:resched.Keys)) {
  $rv = $script:resched[$rk]
  $keepF += [pscustomobject]@{ text = [string]$rv.text; ts = [long]$rv.ts; repeat = 'daily'; who = [string]$rv.who }
}
$keepJson = if (@($keepF).Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($keepF) -Depth 5 }
for ($i = 0; $i -lt 3; $i++) {
  try {
    [System.IO.File]::WriteAllText($rf, $keepJson, (New-Object System.Text.UTF8Encoding($false)))
    break
  } catch { Start-Sleep -Milliseconds 400 }
}

# ---- 待办到点也在这里查（每分钟一次，比心跳快）----
$todoP3 = Join-Path $d 'todos.json'
if (Test-Path $todoP3) {
  try {
    $tj3 = [System.IO.File]::ReadAllText($todoP3, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $now3 = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $due3 = @($tj3 | Where-Object { $_ -and $_.id -and (-not $_.done) -and (-not $_.reminded) -and ([long]$_.due -gt 0) -and ([long]$_.due -le $now3) })
    foreach ($it3 in $due3) {
      # 2026-10-30 图图：提醒别当消息发出来 → 只进队列，由她自己用自己的话说。
      try {
        . (Join-Path $d 'store.ps1')
        Add-StateListItem -Root $d -Name 'remind-due.json' -KeepHours 12 -RequireField 'text' -Item ([ordered]@{ text = ('你交代的事到点了：' + [string]$it3.text); ts = $now3; dueAt = (Get-Date).ToString('yyyy-MM-dd HH:mm') }) | Out-Null
        Log ('待办到点（不直发，交给她自己）：' + [string]$it3.text)
      } catch { Log ('待办到点但记队列失败（保留重试）：' + [string]$it3.text) }
      foreach ($x3 in $tj3) { if ([string]$x3.id -eq [string]$it3.id) { $x3 | Add-Member -NotePropertyName reminded -NotePropertyValue $true -Force } }
    }
    if ($due3.Count -gt 0) { [System.IO.File]::WriteAllText($todoP3, (ConvertTo-Json -InputObject @($tj3) -Depth 5), (New-Object System.Text.UTF8Encoding($false))) }
  } catch { }
}

# ---- 到点主动找图图（她说"一会找你"记下的那笔）----
$fuP = Join-Path $d 'pending-followup.json'
if (Test-Path $fuP) {
  try {
    $fuList = @([System.IO.File]::ReadAllText($fuP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    $fuNow = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $fuKeep = @()
    foreach ($fu in $fuList) {
      if (-not $fu -or -not $fu.due) { continue }
      if ([long]$fu.due -gt $fuNow) { $fuKeep += $fu; continue }
      $fuMsg = ''
      try {
        $fuIn = Join-Path $d 'inbox-followup.txt'
        [System.IO.File]::WriteAllText($fuIn, '【图图】（你刚说一会找他，现在到点了。用一句日常话主动开口就行，**不要调用任何工具**，别提定时/系统，别再写"一会找你"。）', (New-Object System.Text.UTF8Encoding($false)))
        $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $fuIn -ChatKey followup -NoHistory -Owner 1
        if (Test-Path (Join-Path $d 'last-reply.txt')) { $fuMsg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
        Remove-Item $fuIn -Force -ErrorAction SilentlyContinue
      } catch { }
      if ($fuMsg -match 'Traceback|操作出错|操作失败|我查了：|工具|Error|Exception|空间操作|@@') {
        $canned = @('刚说一会找你的，我来了', '我这儿忙完了，你在干嘛', '说好一会儿找你的，别以为我忘了')
        $fuMsg = $canned[(Get-Random -Minimum 0 -Maximum $canned.Count)]
      }
      if ($fuMsg.Length -gt 80) { $fuMsg = $fuMsg.Substring(0, 80) }
      if ($fuMsg) {
        try {
          $fuBody = @{ user_id = $cfg.targets[0]; message = $fuMsg } | ConvertTo-Json -Compress
          $null = Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($fuBody)) -TimeoutSec 20
          Log ('主动找了图图：' + $fuMsg)
        } catch { $fuKeep += $fu }
      } else {
        Log '到点想主动找他，但没生成出话，先留着下次再试'
        $fuKeep += $fu
      }
    }
    $fuJson = if (@($fuKeep).Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject @($fuKeep) -Depth 5 }
    [System.IO.File]::WriteAllText($fuP, $fuJson, (New-Object System.Text.UTF8Encoding($false)))
  } catch { }
}

# ---- 每天 19:00 逛空间：点赞自动 + 评论提案（一天只跑一次）----
try {
  $qzFlag = Join-Path $d 'qzone-daily-last.txt'
  $today = Get-Date -Format 'yyyy-MM-dd'
  $lastRun = ''
  if (Test-Path $qzFlag) { $lastRun = ([System.IO.File]::ReadAllText($qzFlag, [System.Text.Encoding]::UTF8)).Trim() }
  if ($lastRun -ne $today -and (Get-Date).Hour -ge 19) {
    [System.IO.File]::WriteAllText($qzFlag, $today, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $d 'qzone-daily.ps1')) -WindowStyle Hidden
    Log '触发每日空间任务（19:00）'
  }
} catch { }

# ---- 每晚 23:45 她的自我回顾：更新自我叙述 / 目标进度 / 明天的打算（一天一次）----
try {
  $rfFlag = Join-Path $d 'reflection-last.txt'
  $rfToday = Get-Date -Format 'yyyy-MM-dd'
  $rfLast = ''
  if (Test-Path $rfFlag) { $rfLast = ([System.IO.File]::ReadAllText($rfFlag, [System.Text.Encoding]::UTF8)).Trim() }
  $rfNow = Get-Date
  if ($rfLast -ne $rfToday -and ($rfNow.Hour -gt 23 -or ($rfNow.Hour -eq 23 -and $rfNow.Minute -ge 45))) {
    [System.IO.File]::WriteAllText($rfFlag, $rfToday, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $d 'pet-reflection.ps1')) -WindowStyle Hidden
    Log '触发每晚自我回顾（23:45）'
  }
} catch { }

# ---- 打游戏时自动隐藏桌宠（每分钟看一次，非阻塞）----
try {
  $gsP = Join-Path $d 'pet-gamesense.ps1'
  if (Test-Path $gsP) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $gsP) -WindowStyle Hidden
  }
} catch { }

# ---- 小游戏：一局结束后她说句话（pet-gametalk 自己判断有没有新结果，没有就直接退出）----
try {
  $gtP = Join-Path $d 'pet-gametalk.ps1'
  if (Test-Path $gtP) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $gtP) -WindowStyle Hidden
  }
} catch { }

# ---- 桥接静默死掉就拉起来（1 分钟粒度，比看门狗快）----
try {
  $portOk = $false
  try { $null = Invoke-WebRequest 'http://127.0.0.1:3240/' -UseBasicParsing -TimeoutSec 3; $portOk = $true } catch { }
  if (-not $portOk) {
    $hasBridge = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'pet-qq-bridge\.ps1' }).Count
    if ($hasBridge -eq 0) {
      Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', (Join-Path $d 'pet-qq-bridge.ps1')) -WindowStyle Hidden
      Log '桥接没在跑，已自动拉起'
    }
  }
} catch { }

# ---- 每天 21:00 后检查一次"重构条件到了没"，到了就叫图图 ----
try {
  $gFlag = Join-Path $d 'refactor-gate-last.txt'
  $gToday = Get-Date -Format 'yyyy-MM-dd'
  $gLast = ''
  if (Test-Path $gFlag) { $gLast = ([System.IO.File]::ReadAllText($gFlag, [System.Text.Encoding]::UTF8)).Trim() }
  if ($gLast -ne $gToday -and (Get-Date).Hour -ge 21) {
    [System.IO.File]::WriteAllText($gFlag, $gToday, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $d 'refactor-gate.ps1')) -WindowStyle Hidden
  }
} catch { }

# ---- 她的 QQ 通道掉线了要主动告警（NapCat 会静默断线，不说就永远不知道）----
try {
  $minuteNow = (Get-Date).Minute
  if (($minuteNow % 5) -eq 0) {
    $ncLog = Join-Path $d 'napcat-full\napcat-run.log'
    $alertFlag = Join-Path $d 'napcat-outage-alert.txt'
    $hit = $false
    if (Test-Path $ncLog) {
      $tail = Get-Content $ncLog -Encoding UTF8 -Tail 200 -ErrorAction SilentlyContinue
      foreach ($ln in $tail) {
        if ($ln -match '网络连接异常|NTEvent.*Failed') {
          # 只看最近的（日志行以 MM-dd HH:mm:ss 开头）
          $m = [regex]::Match($ln, '^(\d\d-\d\d \d\d:\d\d:\d\d)')
          if ($m.Success) {
            try {
              $ts = [datetime]::ParseExact(((Get-Date -Format 'yyyy') + '-' + $m.Groups[1].Value), 'yyyy-MM-dd HH:mm:ss', $null)
              if (((Get-Date) - $ts).TotalMinutes -lt 12) { $hit = $true; break }
            } catch { }
          }
        }
      }
    }
    if ($hit) {
      $lastAlert = [datetime]::MinValue
      if (Test-Path $alertFlag) {
        try { $lastAlert = [datetime]::Parse(([System.IO.File]::ReadAllText($alertFlag, [System.Text.Encoding]::UTF8)).Trim()) } catch { }
      }
      if (((Get-Date) - $lastAlert).TotalMinutes -ge 30) {
        [System.IO.File]::WriteAllText($alertFlag, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (New-Object System.Text.UTF8Encoding($false)))
        $pushP = Join-Path $d 'push.ps1'
        if (Test-Path $pushP) {
          & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $pushP -Title '鱼图掉线了' -Text '她的 QQ 连接断了（网络连接异常），现在收不到也发不出去。需要的话来这里让我重连。' 2>&1 | Out-Null
        }
        Log '检测到 NapCat 网络连接异常，已推送告警'
      }
    }
  }
} catch { }

# ---- 每天 04:00 大扫除：人物记录 / 记仇 / 事实条数 ----
try {
  $cFlag = Join-Path $d 'cleanup-last.txt'
  $cToday = Get-Date -Format 'yyyy-MM-dd'
  $cLast = ''
  if (Test-Path $cFlag) { $cLast = ([System.IO.File]::ReadAllText($cFlag, [System.Text.Encoding]::UTF8)).Trim() }
  if ($cLast -ne $cToday -and (Get-Date).Hour -ge 4) {
    [System.IO.File]::WriteAllText($cFlag, $cToday, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $d 'pet-cleanup.ps1')) -WindowStyle Hidden
    Log '触发每日大扫除（04:00）'
  }
} catch { }

# ---- 每天 11:00 / 20:00：给她一件"真事"（刷到什么、自己怎么看）----
try {
  $hdeP = Join-Path $d 'her-day-event.ps1'
  if ((Test-Path $hdeP) -and -not (Test-Path (Join-Path $d 'her-day.off'))) {
    $hh = (Get-Date).Hour
    $slot = ''
    if ($hh -eq 11) { $slot = '11' } elseif ($hh -eq 20) { $slot = '20' }
    if ($slot) {
      $flagP2 = Join-Path $d ('her-day-' + $slot + '-last.txt')
      $todayS = Get-Date -Format 'yyyy-MM-dd'
      $lastS = ''
      if (Test-Path $flagP2) { $lastS = ([System.IO.File]::ReadAllText($flagP2, [System.Text.Encoding]::UTF8)).Trim() }
      if ($lastS -ne $todayS) {
        [System.IO.File]::WriteAllText($flagP2, $todayS, (New-Object System.Text.UTF8Encoding($false)))
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $hdeP, '-Quiet') -WindowStyle Hidden
        Log ('触发她的一天（' + $slot + ' 点）')
      }
    }
  }
} catch { }

# ---- 每天 05:00：桌面图标快照 + 比对（少了什么会私聊告诉你）----
try {
  $ddP = Join-Path $d 'desktop-daily.ps1'
  if (Test-Path $ddP) {
    $dFlag = Join-Path $d 'desktop-daily-last.txt'
    $dToday = Get-Date -Format 'yyyy-MM-dd'
    $dLast = ''
    if (Test-Path $dFlag) { $dLast = ([System.IO.File]::ReadAllText($dFlag, [System.Text.Encoding]::UTF8)).Trim() }
    if ($dLast -ne $dToday -and (Get-Date).Hour -ge 5) {
      [System.IO.File]::WriteAllText($dFlag, $dToday, (New-Object System.Text.UTF8Encoding($false)))
      Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ddP, '-Quiet') -WindowStyle Hidden
      Log '触发桌面快照（05:00）'
    }
  }
} catch { }

# ---- 每 5 分钟看一眼她的 QQ 有没有掉线（先自愈，救不回来才扫码）----
try {
  $ncwP = Join-Path $d 'napcat-watchdog.ps1'
  if ((Test-Path $ncwP) -and (((Get-Date).Minute % 5) -eq 0)) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ncwP, '-Quiet') -WindowStyle Hidden
  }
} catch { }

# ---- 备份"灵魂"：每天一份；U 盘插上就额外存一份（同一天刷新，不会越积越多）----
try {
  $bkP = Join-Path $d 'backup-soul.ps1'
  $bkFlag = Join-Path $d 'backup-soul-last.txt'
  $todayBk = (Get-Date).ToString('yyyy-MM-dd')
  $lastBk = ''
  if (Test-Path $bkFlag) { try { $lastBk = ([System.IO.File]::ReadAllText($bkFlag, [System.Text.Encoding]::UTF8)).Trim() } catch { } }
  if ((Test-Path $bkP) -and ($lastBk -ne $todayBk)) {
    [System.IO.File]::WriteAllText($bkFlag, $todayBk, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $bkP, '-Quiet') -WindowStyle Hidden
  }
} catch { }

# ---- 年表：每年 1 月初，把上一年写成她自己的回忆（每年只做一次）----
try {
  $ybP = Join-Path $d 'pet-yearbook.ps1'
  $nowD = Get-Date
  if ((Test-Path $ybP) -and $nowD.Month -eq 1 -and $nowD.Day -le 7) {
    $lastYear = $nowD.Year - 1
    $flagP = Join-Path $d ('yearbook-' + $lastYear + '-done.txt')
    if (-not (Test-Path $flagP)) {
      [System.IO.File]::WriteAllText($flagP, ((Get-Date).ToString('yyyy-MM-dd HH:mm')), (New-Object System.Text.UTF8Encoding($false)))
      Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ybP, '-Year', [string]$lastYear, '-Quiet') -WindowStyle Hidden
    }
  }
} catch { }



# ---- 抖音自由时间（图图 2026-10-25 要求：想刷就刷、不限时间、想发几条发几条看兴趣）----
try {
  $dyLock = Join-Path $d 'douyin-session.lock'
  $dyState = Join-Path $d 'douyin-last-run.txt'
  $nowTs = [DateTimeOffset]::Now.ToUnixTimeSeconds()
  $lastTs = 0
  if (Test-Path $dyState) { try { $lastTs = [long](([System.IO.File]::ReadAllText($dyState, [System.Text.Encoding]::UTF8)).Trim()) } catch { } }
  $busy = $false
  if (Test-Path $dyLock) {
    $lk = (Get-Content $dyLock -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($lk) {
      $pr2 = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $lk) -ErrorAction SilentlyContinue
      if ($pr2 -and $pr2.CommandLine -match 'pet-douyin') { $busy = $true }
    }
  }
  if (-not $busy -and ($nowTs - $lastTs) -ge 5400) {
    [System.IO.File]::WriteAllText($dyState, ([string]$nowTs), (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $d 'pet-douyin2.ps1'),'-MaxSend','3') -WindowStyle Hidden
  }
} catch { }

# ---- 抖音私信聊天守护：挂了就重新拉起（锁文件 PID + 进程扫描双重判断）----
try {
  $dcRunning = $false
  $dcLock = Join-Path $d 'douyin-chat.lock'
  if (Test-Path $dcLock) {
    $dl = (Get-Content $dcLock -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($dl) {
      $dp = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $dl) -ErrorAction SilentlyContinue
      if ($dp -and $dp.CommandLine -match 'pet-douyin-chat') { $dcRunning = $true }
    }
  }
  if (-not $dcRunning) {
    $dcPs = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'pet-douyin-chat\.ps1' })
    if ($dcPs.Count -gt 0) { $dcRunning = $true }
  }
  if (-not $dcRunning) {
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $d 'pet-douyin-chat.ps1'),'-IntervalSec','8') -WindowStyle Hidden
  }
} catch { }
# ---- 记忆压缩（摘要超过 8KB 才动）----
try {
  $mcFlag = Join-Path $d 'memory-compress-last.txt'
  $mcToday = Get-Date -Format 'yyyy-MM-dd'
  $mcLast = ''
  if (Test-Path $mcFlag) { $mcLast = ([System.IO.File]::ReadAllText($mcFlag, [System.Text.Encoding]::UTF8)).Trim() }
  if ($mcLast -ne $mcToday -and ((Get-Date).Hour -ge 23 -or (Get-Date).Hour -lt 6)) {
    [System.IO.File]::WriteAllText($mcFlag, $mcToday, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $d 'pet-memory-compress.ps1')) -WindowStyle Hidden
  }
} catch { }

# ---- 内存清理：残留自动化浏览器（QQ空间/NapCat扫码）累积到 4GB 以下可用内存时清一次，半小时内只清一次 ----
try {
  $mclFlag = Join-Path $d 'memory-clean-last.txt'
  $mcLast = [datetime]::MinValue
  if (Test-Path $mclFlag) {
    $mcTxt = ([System.IO.File]::ReadAllText($mclFlag, [System.Text.Encoding]::UTF8)).Trim()
    try { $mcLast = [datetime]::Parse($mcTxt) } catch { }
  }
  $freeGBx = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB
  if ($freeGBx -lt 4.5 -and ((Get-Date) - $mcLast).TotalMinutes -ge 30) {
    [System.IO.File]::WriteAllText($mclFlag, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $d 'memory-clean.ps1'),'-Quiet') -WindowStyle Hidden
  }
} catch { }

# ---- 她的"心里装的事"（阶段5）：每天更新一次 ----
try {
  $drFlag = Join-Path $d 'drive-last.txt'
  $drToday = (Get-Date -Format 'yyyy-MM-dd')
  $drLast = ''
  if (Test-Path $drFlag) { $drLast = ([System.IO.File]::ReadAllText($drFlag, [System.Text.Encoding]::UTF8)).Trim() }
  if ($drLast -ne $drToday) {
    [System.IO.File]::WriteAllText($drFlag, $drToday, (New-Object System.Text.UTF8Encoding($false)))
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $d 'drive-update.ps1')) -WindowStyle Hidden
  }
} catch { }
# ---- 陪下棋：保证"她落子"的轮询常驻（2026-10-28 加；2026-10-29 改成五子棋/象棋各一个轮询）----
try {
  $gmP = Join-Path $d 'pet-gamemove.ps1'
  if (Test-Path $gmP) {
    try {
      $gs = Invoke-RestMethod -Uri 'http://127.0.0.1:8770/api/state' -TimeoutSec 2
      foreach ($k in @('gomoku', 'xiangqi')) {
        if (-not ($gs.$k -and -not $gs.$k.over)) { continue }
        $gmAlive = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
          Where-Object { [string]$_.CommandLine -like '*pet-gamemove.ps1*' -and [string]$_.CommandLine -like '*-Loop*' -and [string]$_.CommandLine -like ('*' + $k + '*') })
        if ($gmAlive.Count -eq 0) {
          Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$gmP,'-Game',$k,'-Loop') -WindowStyle Hidden
        }
      }
    } catch { }
  }
} catch { }

# ---- 余额守护：低于 3 元提前告警（2026-10-28 加，30 分钟最多查一次）----
try {
  $bchk = Join-Path $d 'state\balance-check.txt'
  $last = $null
  if (Test-Path $bchk) { try { $last = [datetime]::Parse((Get-Content $bchk -Raw -Encoding UTF8).Trim()) } catch { $last = $null } }
  if (-not $last -or ((Get-Date) - $last).TotalMinutes -ge 30) {
    [System.IO.File]::WriteAllText($bchk, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (New-Object System.Text.UTF8Encoding($false)))
    $kf = Join-Path $d 'deepseek-key.txt'
    if (Test-Path $kf) {
      $key = (Get-Content $kf -Raw -Encoding UTF8).Trim()
      $bal = $null
      try {
        $r = Invoke-RestMethod -Uri 'https://api.deepseek.com/user/balance' -Headers @{ Authorization = "Bearer $key" } -TimeoutSec 15
        $bal = [double]$r.balance_infos[0].total_balance
      } catch { }
      if ($null -ne $bal) {
        $lowFile = Join-Path $d 'state\low-balance.json'
        $pushFile = Join-Path $d 'state\low-balance-push.txt'
        if ($bal -lt 3) {
          [System.IO.File]::WriteAllText($lowFile, ('{"ts":"' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '","balance":' + $bal + '}'), (New-Object System.Text.UTF8Encoding($false)))
          $lastPush = $null
          if (Test-Path $pushFile) { try { $lastPush = [datetime]::Parse((Get-Content $pushFile -Raw -Encoding UTF8).Trim()) } catch { } }
          if (-not $lastPush -or ((Get-Date) - $lastPush).TotalHours -ge 6) {
            $cf = Join-Path $d 'push-config.json'
            if (Test-Path $cf) {
              $cfg = Get-Content $cf -Raw -Encoding UTF8 | ConvertFrom-Json
              if ($cfg.token) {
                try {
                  $body = @{ title = '鱼图快没饭钱了'; desp = ('余额只剩 ' + $bal + ' 元。充点，不然她只能回"报错"。') }
                  $resp = Invoke-RestMethod -Uri ('https://sctapi.ftqq.com/' + $cfg.token + '.send') -Method Post -Body $body -TimeoutSec 20
                  if ($resp.code -eq 0) { [System.IO.File]::WriteAllText($pushFile, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (New-Object System.Text.UTF8Encoding($false))) }
                } catch { }
              }
            }
          }
        } else {
          if (Test-Path $lowFile) { Remove-Item $lowFile -Force -ErrorAction SilentlyContinue }
        }
      }
    }
  }
} catch { }


# ---- 2026-11-16 17:55 「她说去查」必须真查：先把事实查出来再让大脑说话 ----
function Invoke-ReminderExpire([string]$md) {
  # 2026-11-16 17:40 图图：「过期的提醒就别让他再说」——到点没做的老条子从本子上清掉，不让她再翻出来念。
  if (-not (Test-Path $md)) { return 0 }
  $lines = @([System.IO.File]::ReadAllLines($md, [System.Text.Encoding]::UTF8))
  $now = Get-Date
  $keep = New-Object System.Collections.ArrayList
  $drop = 0
  foreach ($ln in $lines) {
    # 2026-11-17 09:05 三角洲案（图图 08:39 报）：行形如「- [ ] 创建日期 事项（到期 MM-dd HH:MM 提醒）」，
    # 行里有两组日期——旧逻辑拿开头的创建日期配全文第一个时间 = 提前一晚误删。
    # 新规则：到期 = 紧挨时间前面的那组日期（允许 4 位/2 位年）；找不到紧邻日期才退回开头日期按整天算。
    $tm = [regex]::Match($ln, '(?<!\d)(\d{1,2}):(\d{2})(?!\d)')
    $dt = $null
    if ($tm.Success) {
      $pre = $ln.Substring(0, $tm.Index)
      $md2 = [regex]::Match($pre, '(\d{4}-\d{2}-\d{2}|\d{2}-\d{2})\s*[（(]?\s*$')
      if ($md2.Success) {
        $dstr = $md2.Groups[1].Value
        try {
          if ($dstr -match '^\d{4}-') { $dt = [datetime]::ParseExact($dstr, 'yyyy-MM-dd', $null) }
          elseif ($dstr -match '^\d{2}-\d{2}-\d{2}$') { $dt = [datetime]::ParseExact(('20' + $dstr), 'yyyy-MM-dd', $null) }
          else { $dt = [datetime]::ParseExact(((Get-Date).Year.ToString()) + '-' + $dstr, 'yyyy-MM-dd', $null) }
          $dt = $dt.AddHours([int]$tm.Groups[1].Value).AddMinutes([int]$tm.Groups[2].Value)
        } catch { $dt = $null }
      }
    }
    if ($null -eq $dt) {
      $m = [regex]::Match($ln, '^\s*-\s*\[ \]\s*(\d{4}-\d{2}-\d{2})')
      if (-not $m.Success) { [void]$keep.Add($ln); continue }
      try { $dt = [datetime]::ParseExact($m.Groups[1].Value, 'yyyy-MM-dd', $null) } catch { [void]$keep.Add($ln); continue }
    }
    if ($dt.Date -lt $now.Date) { $drop++ }
    elseif ($dt.Date -eq $now.Date -and $dt.AddHours(2) -lt $now) { $drop++ }
    else { [void]$keep.Add($ln) }
  }
  if ($drop -gt 0) {
    try {
      $bakDir = Join-Path $d ('_bak\before-expire-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
      New-Item -ItemType Directory -Path $bakDir -Force | Out-Null
      Copy-Item $md $bakDir -Force
    } catch { }
    [System.IO.File]::WriteAllText($md, (($keep) -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    Log ('过期提醒已清 ' + $drop + ' 条（不再提）')
  }
  return $drop
}

function Get-SfFacts([string]$text) {
  $out = @{ lines = New-Object System.Collections.ArrayList; toks = New-Object System.Collections.ArrayList }
  $t = [string]$text
  if ($t -match '小镇|镇上|鱼缸|斗地主|打牌|念念|萤岄|码头') {
    try {
      $snP = Join-Path $d 'state\town-snapshot.json'
      if (Test-Path $snP) {
        $sn = [System.IO.File]::ReadAllText($snP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($sn.points) {
          [void]$out.lines.Add('镇上积分：' + [string]$sn.points)
          foreach ($m in [regex]::Matches([string]$sn.points, '\d+')) { [void]$out.toks.Add($m.Value) }
          if ([string]$sn.points -match '「([^」]+)」') { [void]$out.toks.Add($matches[1]) }
        }
        if ($sn.state) { [void]$out.lines.Add('我在镇上的状态：' + [string]$sn.state) }
        if ($sn.piggy) { [void]$out.lines.Add('我的余额：' + [string]$sn.piggy + ' 元'); [void]$out.toks.Add([string]$sn.piggy) }
      }
      $ttP = Join-Path $d 'state\town-turns.jsonl'
      if (Test-Path $ttP) {
        $ttL = @([System.IO.File]::ReadAllLines($ttP, [System.Text.Encoding]::UTF8)) | Where-Object { $_ -match 'created_at' } | Select-Object -Last 1
        if ($ttL) {
          $tto = $ttL | ConvertFrom-Json
          if ($tto.created_at) { [void]$out.lines.Add('我最近一次在镇上动起来：' + [string]$tto.kind + ' @ ' + [string]$tto.created_at) }
        }
      }
    } catch { }
  }
  if ($t -match '抖音|视频|刷|评论|转发|看片') {
    try {
      $ldP = Join-Path $d 'state\lived-douyin.jsonl'
      if (Test-Path $ldP) {
        $ldL = @([System.IO.File]::ReadAllLines($ldP, [System.Text.Encoding]::UTF8)) | Where-Object { $_ -match 'douyin_watch' } | Select-Object -Last 1
        if ($ldL) {
          $ldo = $ldL | ConvertFrom-Json
          if ($ldo.what) {
            $w = [string]$ldo.what
            if ($w.Length -gt 60) { $w = $w.Substring(0, 60) }
            [void]$out.lines.Add('我最近刷到的：' + $w)
            if ([string]$ldo.what -match '「([^」]{2,40})」') {
              $ttl = ($matches[1] -split ' #')[0].Trim()
              if ($ttl.Length -gt 12) { $ttl = $ttl.Substring(0, 12) }
              if ($ttl.Length -ge 2) { [void]$out.toks.Add($ttl) }
            }
          }
        }
      }
    } catch { }
  }
  if ($t -match '待办|提醒|本子|划掉|备忘|清单') {
    try {
      $md2 = Join-Path $d 'REMINDERS.md'
      if (Test-Path $md2) {
        $now2 = Get-Date
        $open2 = 0; $old2 = 0
        foreach ($ln2 in @([System.IO.File]::ReadAllLines($md2, [System.Text.Encoding]::UTF8))) {
          if ($ln2 -notmatch '^\s*-\s*\[ \]') { continue }
          $mm = [regex]::Match($ln2, '(\d{4}-\d{2}-\d{2})')
          if (-not $mm.Success) { $open2++; continue }
          $dd = $null
          try { $dd = [datetime]::ParseExact($mm.Groups[1].Value, 'yyyy-MM-dd', $null) } catch { $open2++; continue }
          $tm2 = [regex]::Match($ln2, '(?<!\d)(\d{1,2}):(\d{2})(?!\d)')
          if ($tm2.Success) { try { $dd = $dd.AddHours([int]$tm2.Groups[1].Value).AddMinutes([int]$tm2.Groups[2].Value) } catch { } }
          if ($dd.Date -lt $now2.Date -or ($dd.Date -eq $now2.Date -and $dd.AddHours(2) -lt $now2)) { $old2++ } else { $open2++ }
        }
        if ($open2 -gt 0) { [void]$out.lines.Add('待办本里没做完的还有 ' + $open2 + ' 条'); [void]$out.toks.Add([string]$open2) }
        else { [void]$out.lines.Add('待办本上没有挂着没做的事了') }
        if ($old2 -gt 0) { [void]$out.lines.Add('（另有 ' + $old2 + ' 条早就过期了，别再提、也别念出来）') }
      }
    } catch { }
  }
  if ($t -match '几点|多久|时候|时间') {
    $hhmm = (Get-Date -Format 'HH:mm')
    [void]$out.lines.Add('现在是 ' + $hhmm); [void]$out.toks.Add($hhmm)
  }
  return $out
}

try { $null = Invoke-ReminderExpire (Join-Path $d 'REMINDERS.md') } catch { }

# ---- 2026-11-16 17:30 「她说等她/她这就去 → 到点真去办、回来报结果」----
# 桥在私聊发出「你等我 / 我这就去看」这类话时写 state\self-followup.json（due = +2.5 分钟）。
# 这里到点用大脑真去查（她有工具：小镇状态、抖音、待办、时间），然后回一句结果。
try {
  $sfP = Join-Path $d 'state\self-followup.json'
  if (Test-Path $sfP) {
    $sf = $null
    try { $sf = [System.IO.File]::ReadAllText($sfP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    if ($sf) {
      $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
      $dueMs = 0L; try { $dueMs = [long]$sf.due } catch { }
      $tsMs = 0L; try { $tsMs = [long]$sf.ts } catch { }
      $dn = 0; try { $dn = [int]$sf.dayCount } catch { }
      $today3 = (Get-Date -Format 'yyyy-MM-dd')
      if ([string]$sf.day -ne $today3) { $dn = 0 }
      $tooOld = ($nowMs - $tsMs) -gt 1800000
      if ($dueMs -gt 0 -and $nowMs -ge $dueMs -and (-not $tooOld) -and $dn -lt 3) {
        # 2026-11-16 21:25 WB：欠条**先清再办**——原来清欠条写在发送之后，且发送循环变量 $sfp 与路径 $sfP 大小写撞名
        # （PowerShell 变量不区分大小写），循环一跑完 $sfP 就变成了消息文本 → WriteAllText 写 system32 报错 → 欠条永远清不掉
        # → pet-remind 每分钟重发一次回执（图图 21:18-21:24 被刷屏）。现在到点先把欠条清掉，发送失败也不重发。
        $orig = [string]$sf.text
        try {
          $sf2 = @{ due = 0; text = ''; ts = $tsMs; tries = ([int]$sf.tries + 1); day = $today3; dayCount = ($dn + 1) } | ConvertTo-Json -Compress
          [System.IO.File]::WriteAllText($sfP, $sf2, (New-Object System.Text.UTF8Encoding($false)))
        } catch { Log ('自述承诺欠条清理失败（本轮放行不再重试）: ' + $_.Exception.Message) }
        $sfF = $null
        try { $sfF = Get-SfFacts $orig } catch { }
        $sfFactTxt = ''
        if ($sfF -and $sfF.lines.Count -gt 0) {
          $sfFactTxt = ' 事实（我刚查到的，必须用上其中至少一条具体信息，不许空口编）：' + (($sfF.lines | ForEach-Object { '；' + $_ }) -join '') + '。'
        }
        $hint3 = '【内部】你上一条私聊说：「' + $orig + '」。现在别再重复「我这就去/等我/马上」——你已经去过了：能查的现在就用工具查（小镇状态、抖音那边、待办、现在几点），然后只用一两句告诉他这件事的结果；如果确实没办成，就直接说没办成、为什么。' + $sfFactTxt
        $sfMsg = ''
        try {
          $inP3 = Join-Path $d 'inbox-selffollow.txt'
          [System.IO.File]::WriteAllText($inP3, $hint3, (New-Object System.Text.UTF8Encoding($false)))
          $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP3 -ChatKey private -Owner 1 -Tag auto -NoHistory
          Remove-Item $inP3 -Force -ErrorAction SilentlyContinue
          if (Test-Path (Join-Path $d 'last-reply.txt')) { $sfMsg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
        } catch { $sfMsg = '' }
        if ($sfMsg -match 'Traceback|操作出错|操作失败|Error|Exception|@@') { $sfMsg = '' }
        if ($sfMsg -and ($sfMsg -match '我这就去|我这就来|等我|马上就到|一会儿就|这就过去')) {
          # 又说「我这就去」→ 再要一次，逼它说结果
          try {
            $inP3b = Join-Path $d 'inbox-selffollow2.txt'
            [System.IO.File]::WriteAllText($inP3b, ($hint3 + ' 注意：不要再出现「我这就去/等我」这类话，只回答结果或没办成。'), (New-Object System.Text.UTF8Encoding($false)))
            $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP3b -ChatKey private -Owner 1 -Tag auto -NoHistory
            Remove-Item $inP3b -Force -ErrorAction SilentlyContinue
            if (Test-Path (Join-Path $d 'last-reply.txt')) { $sfMsg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
          } catch { }
        }
        # 2026-11-16 17:55 硬门：它没真查却宣称查过 → 用事实兜底，不许编
        if ($sfMsg -and $sfF -and $sfF.lines.Count -gt 0) {
          $sfClaim = ($sfMsg -match '看过了|查了|查过|翻了一遍|翻过|去了|没问题|没有异常|没事|正常')
          $sfHit = $false
          foreach ($tk in $sfF.toks) { if ($tk -and $sfMsg.Contains([string]$tk)) { $sfHit = $true; break } }
          if ($sfClaim -and -not $sfHit) {
            try {
              $inP3c = Join-Path $d 'inbox-selffollow3.txt'
              $hint3c = $hint3 + ' 再提醒：你上一条没真查。下面是刚查到的事实，直接说事实，别再说「我去看过了」：' + (($sfF.lines | ForEach-Object { '；' + $_ }) -join '') + '。'
              [System.IO.File]::WriteAllText($inP3c, $hint3c, (New-Object System.Text.UTF8Encoding($false)))
              $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP3c -ChatKey private -Owner 1 -Tag auto -NoHistory
              Remove-Item $inP3c -Force -ErrorAction SilentlyContinue
              if (Test-Path (Join-Path $d 'last-reply.txt')) { $sfMsg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
            } catch { }
            $sfHit2 = $false
            foreach ($tk in $sfF.toks) { if ($tk -and $sfMsg.Contains([string]$tk)) { $sfHit2 = $true; break } }
            if (-not $sfHit2) { $sfMsg = '我去看了：' + [string]$sfF.lines[0] + '。' }
            Log ('自述承诺：模型没真查 → 用事实兜底（' + [string]$sfF.lines[0] + '）')
          }
        }
        if ($sfMsg -and $sfMsg.Length -ge 2) {
          if ($sfMsg.Length -gt 90) { $sfMsg = $sfMsg.Substring(0, 90) }
          try {
            # 2026-11-16 17:32 她生成的回执里可能带 ||| 分条符 → 按条发，别把 ||| 原样甩给他
            $sfParts = @($sfMsg -split '\|\|\|' | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -ge 1 })
            if ($sfParts.Count -eq 0) { $sfParts = @($sfMsg) }
            if ($sfParts.Count -gt 3) { $sfParts = @($sfParts[0..2]) }
            $sfFirst = $true
            foreach ($sfPart in $sfParts) {
              if (-not $sfFirst) { Start-Sleep -Milliseconds (Get-Random -Minimum 500 -Maximum 1100) }
              $body3 = @{ user_id = $cfg.targets[0]; message = $sfPart } | ConvertTo-Json -Compress
              Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -Body ([System.Text.Encoding]::UTF8.GetBytes($body3)) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20 | Out-Null
              $sfFirst = $false
            }
            Log ('自述承诺回执：' + $sfMsg)
            try { [System.IO.File]::AppendAllText((Join-Path $d 'proactive-log.txt'), ((Get-Date -Format 'MM-dd HH:mm') + ' 说到做到：' + $sfMsg + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
            try { [System.IO.File]::AppendAllText((Join-Path $d 'memory-did.md'), ('- ' + (Get-Date -Format 'MM-dd HH:mm') + ' 我上一条说「' + $orig + '」，后来真去看了，回来跟他说：「' + $sfMsg + '」' + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
          } catch { Log ('自述承诺回执发送失败：' + $_.Exception.Message) }
        } else { Log '自述承诺到点：没生成出话，这轮不追' }
      }
    }
  }
} catch { }

# ---- 2026-11-15 06:20 「他不回，她再追一句」（图图：「别人家的鱼不回还会接着问」）----
# 触发：她最后一条私聊发出 ≥8 分钟、≤45 分钟，他之后一条都没说；同一轮最多追 2 次、每天最多 3 次；
# 深夜 23:00-08:00 除非他 20 分钟内说过话，否则不追。状态写 state\doubletext.json。
try {
  $lhP = Join-Path $d 'state\last-her-msg.json'
  if (Test-Path $lhP) {
    $lh = [System.IO.File]::ReadAllText($lhP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $lhMs = 0L
    try { $lhMs = [long]$lh.ms } catch { $lhMs = 0 }
    if ($lhMs -gt 0) {
      $hisMs = 0L
      $hp = Join-Path $d 'last-his-msg.txt'
      if (Test-Path $hp) { try { $hisMs = [long](([System.IO.File]::ReadAllText($hp, [System.Text.Encoding]::UTF8)).Trim()) } catch { } }
      $gapMin2 = ((Get-Date) - [DateTimeOffset]::FromUnixTimeMilliseconds($lhMs).LocalDateTime).TotalMinutes
      $heReplied = ($hisMs -gt $lhMs)
      $dtP = Join-Path $d 'state\doubletext.json'
      $dtEp = ''; $dtEpN = 0; $dtDay = ''; $dtDayN = 0
      if (Test-Path $dtP) {
        try {
          $dtj = [System.IO.File]::ReadAllText($dtP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $dtEp = [string]$dtj.episode; $dtEpN = [int]$dtj.epCount; $dtDay = [string]$dtj.day; $dtDayN = [int]$dtj.dayCount
        } catch { }
      }
      $today2 = (Get-Date -Format 'yyyy-MM-dd')
      $epKey = [string]$lhMs
      if ($dtEp -ne $epKey) { $dtEpN = 0 }
      if ($dtDay -ne $today2) { $dtDayN = 0 }
      $hrNow2 = (Get-Date).Hour
      $night2 = ($hrNow2 -lt 3) -or ($hrNow2 -ge 23)
      $heAwake2 = $false
      if ($hisMs -gt 0) { $heAwake2 = (((Get-Date) - [DateTimeOffset]::FromUnixTimeMilliseconds($hisMs).LocalDateTime).TotalMinutes -le 20) }
      # 2026-11-30：图图报「每次说完话过二十多分钟，她就把上一段最后一句再扩充复述一遍，这次还扩充坏了」。
      # ①一轮最多追 1 次（原来 2 次，第二次等于把第一次追话再扩写一遍）②prompt 改成只讲"新发生的具体小事"，
      # 明令禁止接上一句/解释上一句/换说法再说一遍 ③出口加相似度拦截（见下方 $dtMsg 过滤）。
      if ((-not $heReplied) -and $gapMin2 -ge 8 -and $gapMin2 -le 45 -and $dtEpN -lt 1 -and $dtDayN -lt 3 -and ((-not $night2) -or $heAwake2)) {
        $fresh2 = ''
        try {
          $ll2 = Join-Path $d 'life-log.txt'
          if (Test-Path $ll2) {
            $fresh2 = (@(Get-Content -LiteralPath $ll2 -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Last 4) -join '；')
            if ($fresh2.Length -gt 160) { $fresh2 = $fresh2.Substring(0, 160) }
          }
        } catch { }
$ctxMine = @()
try {
  $hp2 = Join-Path $d 'brain-history-private.json'
  if (Test-Path $hp2) {
    $hj = [System.IO.File]::ReadAllText($hp2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $ctxMine = @($hj | Where-Object { $_.role -eq 'assistant' } | Select-Object -Last 8 | ForEach-Object { (([string]$_.content) -replace '\s+', ' ') })
  }
} catch { }
        $hint2 = '【内部】你上一条（' + [string]$lh.text + '）他还没回，已经隔了一会儿。**不要接那句、不要解释那句、也不要把它换个说法再说一遍**——那样像把没说完的话隔半天补出来，他嫌。要发就发**一件新发生的、具体的小事**：你这会儿手上在干嘛、看到或想到的一个具体片段，一句话，带上具体的东西（物件、动作、地点）。别写「这念头」「我刚才想着」「接着说」「补充一下」这种回顾式的词，别问在吗，别追问他为什么不回。'
        if ($fresh2) { $hint2 += '（你最近自己在干的事，可以挑一件当引子：' + $fresh2 + '）' }
if ($ctxMine.Count -gt 0) {
  $ctxShort = @($ctxMine | ForEach-Object { if ($_.Length -gt 46) { $_.Substring(0, 46) } else { $_ } })
  $hint2 += '（你最近已经跟他说过的话，一条都别再重复、别再换说法讲第二遍：' + ($ctxShort -join ' / ') + '）'
}
        $dtMsg = ''
        try {
          $inP2 = Join-Path $d 'inbox-doubletext.txt'
          [System.IO.File]::WriteAllText($inP2, $hint2, (New-Object System.Text.UTF8Encoding($false)))
          $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -TextFile $inP2 -ChatKey private -Owner 1 -Tag auto -NoHistory
          Remove-Item $inP2 -Force -ErrorAction SilentlyContinue
          if (Test-Path (Join-Path $d 'last-reply.txt')) { $dtMsg = ([System.IO.File]::ReadAllText((Join-Path $d 'last-reply.txt'), [System.Text.Encoding]::UTF8)).Trim() }
        } catch { $dtMsg = '' }
        if ($dtMsg -match 'Traceback|操作出错|操作失败|工具|Error|Exception|@@') { $dtMsg = '' }
        # 2026-11-30 出口拦截：追话不许是"上一句换个说法"，也不许复读上一条追话，更不许出现回顾式措辞。
        # 实测坏样本：「缝起来那会儿手法生…」→「歪的针脚才像人缝的…这念头我刚才转了好一会儿」。
        if ($dtMsg) {
          $norm2 = { param($s) ([string]$s -replace '[^\u4e00-\u9fa5A-Za-z0-9]', '') }
          $ng2 = {
            param($s)
            $r = @{}
            for ($i = 0; $i -lt ($s.Length - 1); $i++) { $r[$s.Substring($i, 2)] = 1 }
            return $r
          }
          $jac2 = {
            param($x, $y)
            if (-not $x -or -not $y -or $x.Length -lt 2 -or $y.Length -lt 2) { return 0 }
            $nx = & $ng2 $x; $ny = & $ng2 $y
            $inter = 0
            foreach ($k in $nx.Keys) { if ($ny.ContainsKey($k)) { $inter++ } }
            $union = $nx.Count + $ny.Count - $inter
            if ($union -le 0) { return 0 }
            return ($inter / $union)
          }
          # 4 字连续重合 = 明显在重复上一句的措辞（追话最容易犯这个）
          $echo4 = {
            param($x, $y)
            if (-not $x -or -not $y -or $x.Length -lt 4 -or $y.Length -lt 4) { return $false }
            $hay = @{}
            for ($i = 0; $i -lt ($y.Length - 3); $i++) { $hay[$y.Substring($i, 4)] = 1 }
            for ($i = 0; $i -lt ($x.Length - 3); $i++) { if ($hay.ContainsKey($x.Substring($i, 4))) { return $true } }
            return $false
          }
          $a2 = & $norm2 $dtMsg
          $b2 = & $norm2 ([string]$lh.text)
          $c2 = ''
          try {
            $pl2 = Join-Path $d 'proactive-log.txt'
            if (Test-Path $pl2) {
              $lastChase = @(Get-Content -LiteralPath $pl2 -Encoding UTF8 | Where-Object { $_ -match '追话：' } | Select-Object -Last 1)
              if ($lastChase) { $c2 = & $norm2 (([string]$lastChase[0]) -replace '^.*追话：', '') }
            }
          } catch { }
          $jSelf = & $jac2 $a2 $b2
          $jPrev = & $jac2 $a2 $c2
          $eSelf = & $echo4 $a2 $b2
          $ePrev = & $echo4 $a2 $c2
          $metaBad = ($dtMsg -match '这念头|我刚才|刚想着|接着说|补充一下|话说一半|前面那句|上一句|上一条|刚才那句|再补一句|补一句|那句我')
$jHist = 0.0
$eHist = $false
foreach ($m in $ctxMine) {
  $mm = & $norm2 $m
  $j = & $jac2 $a2 $mm
  if ($j -gt $jHist) { $jHist = $j }
  if (& $echo4 $a2 $mm) { $eHist = $true }
}
          if ($jSelf -ge 0.45 -or $jPrev -ge 0.45 -or $eSelf -or $ePrev -or $metaBad -or $jHist -ge 0.40 -or $eHist) {
            Log ('追话被拦（像上一句 ' + [math]::Round($jSelf, 2) + ' / 像上条追话 ' + [math]::Round($jPrev, 2) + ' / 四字重合=' + [bool]($eSelf -or $ePrev) + ' / 回顾式措辞=' + [bool]$metaBad + '）：' + $dtMsg)
            try {
              [System.IO.File]::AppendAllText((Join-Path $d 'proactive-log.txt'),
                ((Get-Date -Format 'MM-dd HH:mm') + ' 追话被拦：' + $dtMsg + "`r`n"),
                (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
            $dtMsg = ''
          }
        }
        if ($dtMsg -and $dtMsg.Length -ge 2) {
          if ($dtMsg.Length -gt 90) { $dtMsg = $dtMsg.Substring(0, 90) }
          try {
            $body2 = @{ user_id = $cfg.targets[0]; message = $dtMsg } | ConvertTo-Json -Compress
            Invoke-RestMethod ('http://' + $cfg.host + ':' + $cfg.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $cfg.token } -Body ([System.Text.Encoding]::UTF8.GetBytes($body2)) -ContentType 'application/json; charset=utf-8' -TimeoutSec 20 | Out-Null
            $dtDayN = $dtDayN + 1
            $dtEpN = $dtEpN + 1
            $dtObj = @{ episode = $epKey; epCount = $dtEpN; day = $today2; dayCount = $dtDayN; last = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json -Compress
            [System.IO.File]::WriteAllText($dtP, $dtObj, (New-Object System.Text.UTF8Encoding($false)))
            Log ('他 ' + [int]$gapMin2 + ' 分钟没回 → 追了一句：' + $dtMsg)
            try { [System.IO.File]::AppendAllText((Join-Path $d 'proactive-log.txt'), ((Get-Date -Format 'MM-dd HH:mm') + ' 追话：' + $dtMsg + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
            # 2026-11-15 06:40 修两处：①不再覆写 last-her-msg.json（原来一追就把 episode 换新、追话计数归零，变成每 8 分钟追一次直到日上限——三连追太粘人）；②追话记进 memory-did.md，图图问「你追我干嘛」时她记得自己追过
            try {
              $didP2 = Join-Path $d 'memory-did.md'
              [System.IO.File]::AppendAllText($didP2, ('- ' + (Get-Date -Format 'MM-dd HH:mm') + ' 他没回，我自己主动补了一句：「' + $dtMsg + '」' + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
          } catch { Log ('追话发送失败：' + $_.Exception.Message) }
        } else { Log '追话：没生成出话，这轮不追' }
      }
    }
  }
} catch { }

# 2026-11-16 19:58 A 方案：饭卡快见底时她自己主动开口（脚本自带 10 分钟冷却 + 20 小时只喊一次）
try { & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'balance-alert.ps1') -ToolDir $d 2>$null | Out-Null } catch { }

# ---- 释放单实例锁 ----
try { Remove-Item $lockP -Force -ErrorAction SilentlyContinue } catch { }
