param(
  [int]$IntervalSec = 60,
  [switch]$Once
)

# pet-douyin-chat.ps1 v2（2026-11-14 05:45 多人版）
#   v1（2026-10-25）：只盯「图图」一个人的会话，读 → 她回 → 发出去
#   v2（图图要求"回抖音上别人给他发的私信"）：
#     - 主人（图图）：保持 v1 逻辑——每轮直接读会话、对比最后一条消息（他的预览是
#       "在线"状态文本，预览对比对主人无效）
#     - 其他人：每轮扫会话列表，预览变了才进去读；首轮只记基线不回复（防止把
#       几周前的旧消息当新消息回）；对方没回之前不追发（尊重抖音非互关只能发一条）；
#       每人每天最多回 20 条；ChatKey 每人独立（douyin-dm-x-<名>）、Owner=0
# 读写统一走 douyin-dm2.py（CDP 9334 常驻浏览器 + DyBrowserLock）。
$ErrorActionPreference = 'Continue'
$d = $PSScriptRoot

# 环境里 HTTPS_PROXY/https_proxy 大小写并存时，Start-Process 构建子进程环境会抛
# 「已添加项。字典中的关键字」——抖音是国内直连站，本进程一律清掉代理变量（05:41 实测踩坑）
foreach ($px in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) {
  try { Remove-Item ("Env:" + $px) -Force -ErrorAction SilentlyContinue } catch { }
}
$Py = 'D:\Python315\python.exe'
$ownerStateP = Join-Path $d 'douyin-chat-state.json'   # 主人会话状态（v1 沿用）
$multiStateP = Join-Path $d 'douyin-dm-multi-state.json'  # 其他人状态
$linksP = Join-Path $d 'state\people-links.json'       # 抖音名 → QQ 身份（手工确认过的）
$lockP = Join-Path $d 'douyin-chat.lock'
$logP = Join-Path $d 'douyin-chat.log'

$OwnerName = '图图'
# 2026-11-15 00:40 图图要求「抖音和QQ记忆同步、同一个人一模一样」：主人这边直接用 QQ 私聊的 ChatKey（'private'），
# 两边共用 brain-history-private.json，聊过的都记得
$OwnerChatKey = 'private'
# 2026-11-18 修（图图报「陌生人私信不回」）：陌生人私信全收在「陌生人消息」聚合入口，
# 之前把它整桶拉黑=所有陌生人私信静默吞掉。摘出黑名单，dm2 已支持两跳（聚合→子列表→对话）
$Blacklist = @('抖音知识观察员', '抖音小安', '创作者服务中心', '抖音官方')
$MaxConvPerRound = 2
$DailyCapPerPerson = 10

function Say([string]$m) {
  $line = '[' + (Get-Date -Format 'MM-dd HH:mm:ss') + '] ' + $m
  try { [System.IO.File]::AppendAllText($logP, ($line + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
}

# 单实例：命名内核互斥体（进程退出自动释放）
$createdNew = $false
try {
  $global:ChatMutex = New-Object System.Threading.Mutex($true, 'Global\yutu-douyin-chat', [ref]$createdNew)
  if (-not $createdNew) { Say '已有实例在跑（互斥体），退出'; exit 0 }
} catch { }

# 跑一次 douyin-dm2.py；超时返回 {"ok":false,"error":"timeout"}
function Invoke-Dm2([string[]]$dmArgs, [int]$timeoutSec = 150) {
  # 2026-11-15 04:40 按 WB 回执的教训改：长跑循环里禁用「随机临时文件 + 用完 Remove-Item」——
  # 会被 safe-delete 守卫按频次拦下、抛终止性异常把整轮炸掉。改成固定文件名覆盖写，finally 里只清空不删。
  $outF = Join-Path $d '_dcw-chat-out.json'
  $errF = Join-Path $d '_dcw-chat-out.err'
  $all = @((Join-Path $d 'douyin-dm2.py')) + @($dmArgs) + @('--out', $outF)
  $p = $null
  try {
    $p = Start-Process -FilePath $Py -ArgumentList $all -PassThru -WindowStyle Hidden -RedirectStandardOutput ($outF + '.stdout') -RedirectStandardError $errF
    $done = $p.WaitForExit($timeoutSec * 1000)
    if (-not $done) {
      try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
      Say ('dm2 超时（' + $timeoutSec + 's）：' + ($dmArgs -join ' '))
      return '{"ok":false,"error":"timeout"}'
    }
    $txt = ''
    if (Test-Path $outF) { $txt = [System.IO.File]::ReadAllText($outF, [System.Text.Encoding]::UTF8) }
    if (-not $txt.Trim()) {
      $so = ($outF + '.stdout')
      if (Test-Path $so) { $txt = [System.IO.File]::ReadAllText($so, [System.Text.Encoding]::UTF8) }
    }
    if (-not $txt.Trim() -and (Test-Path $errF)) { $txt = [System.IO.File]::ReadAllText($errF, [System.Text.Encoding]::UTF8) }
    # list/read 偶发不稳自动重试一次（send 不重试，防重复发）
    if (($dmArgs[0] -ne 'send') -and ($txt -match '"error"') -and -not ($dmArgs -contains '__retry')) {
      Say ('dm2 不稳（' + ($dmArgs -join ' ') + '），3 秒后重试一次')
      Start-Sleep -Seconds 3
      return (Invoke-Dm2 (@($dmArgs) + @('__retry')) 120)
    }
    return $txt.Trim()
  } catch {
    return ('{"ok":false,"error":"' + ($_.Exception.Message -replace '"', "'") + '"}')
  } finally {
    foreach ($f in @($outF, ($outF + '.stdout'), $errF)) { try { [System.IO.File]::WriteAllText($f, '') } catch { } }
  }
}

# 压缩视频卡片描述：去掉逐帧没有字幕的废话，只留内容分析，限 240 字
function Format-CardDesc([string]$desc) {
  if (-not $desc) { return '' }
  $d = [string]$desc
  if ($d -match '(?s)视频内容分析[：:]?\s*(.+)$') { $d = $Matches[1] }
  $d = ($d -replace '第[一二三四五六七八九十百\d]+帧[：:]?没有字幕[。；\s]*', '')
  $d = ($d -replace '\s+', ' ').Trim()
  if ($d.Length -gt 240) { $d = $d.Substring(0, 240) + '…' }
  return $d
}

# pet-brain 生成调用带超时（2026-11-17 修：& 直调在子进程异常死亡时管道收不到 EOF，值守整夜卡死；
# 用 Job 包一层，300s 不返回就放弃这轮）
function Invoke-Brain([string]$prompt, [string]$chatKey, [int]$owner) {
  $job = Start-Job -ScriptBlock {
    param($dd, $pp, $ck, $ow)
    & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $dd 'pet-brain.ps1') -Text $pp -ChatKey $ck -Owner $ow -Tag auto 2>&1 | Out-String
  } -ArgumentList $d, $prompt, $chatKey, $owner
  $out = ''
  if (Wait-Job $job -Timeout 300) { $out = (Receive-Job $job | Out-String).Trim() }
  else { try { Stop-Job $job -Force -ErrorAction SilentlyContinue } catch { }; Say ('pet-brain 生成超时（300s），这轮放弃') }
  try { Remove-Job $job -Force -ErrorAction SilentlyContinue } catch { }
  return $out
}

# 视频卡片点开看（沿用旧 douyin-chat.py lookcard 模式，主人会话专用）
function Invoke-Lookcard([int]$timeoutSec = 200) {
  $outF = Join-Path $d '_dcw-look-out.json'
  $errF = Join-Path $d '_dcw-look-out.err'
  $all = @((Join-Path $d 'douyin-chat.py'), 'lookcard', '--out', $outF)
  try {
    # 2026-11-16 16:25 修（薯塔视频案）：默认锁等待 0ms，撞上 dm2 值守持锁就秒退 BUSY→静默失败。
    #   子进程拿锁等 90s（等 DM 两次读取之间的空隙）；timeoutSec 相应覆盖锁等待+点开+截帧全程。
    $env:DSH_LOCK_WAIT_MS = '90000'
    $p = Start-Process -FilePath $Py -ArgumentList $all -PassThru -WindowStyle Hidden -RedirectStandardOutput ($outF + '.stdout') -RedirectStandardError $errF
    $done = $p.WaitForExit($timeoutSec * 1000)
    if (-not $done) {
      try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
      return '{"ok":false,"error":"timeout"}'
    }
    $txt = ''
    if (Test-Path $outF) { $txt = [System.IO.File]::ReadAllText($outF, [System.Text.Encoding]::UTF8) }
    if (-not $txt.Trim() -and (Test-Path ($outF + '.stdout'))) { $txt = [System.IO.File]::ReadAllText(($outF + '.stdout'), [System.Text.Encoding]::UTF8) }
    # 2026-11-16 16:25：stderr 兜底——崩溃的 traceback 也要露出来，别再静默
    if (-not $txt.Trim() -and (Test-Path $errF)) { $txt = [System.IO.File]::ReadAllText($errF, [System.Text.Encoding]::UTF8) }
    if (-not $txt.Trim()) { $txt = '{"ok":false,"error":"lookcard 空输出"}' }
    return $txt.Trim()
  } catch {
    return '{"ok":false,"error":"lookcard"}'
  } finally {
    try { Remove-Item Env:DSH_LOCK_WAIT_MS -ErrorAction SilentlyContinue } catch { }
    foreach ($f in @($outF, ($outF + '.stdout'), $errF)) { try { [System.IO.File]::WriteAllText($f, '') } catch { } }
  }
}

# 清理卡死的 dm2/chat python 进程（BUSY 连续多轮时用）
function Clear-StuckChatPy {
  $n = 0
  try {
    Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
      if ($_.CommandLine -and ($_.CommandLine -match 'douyin-dm2\.py|douyin-chat\.py')) {
        if ($_.CreationDate -and ((Get-Date) - $_.CreationDate).TotalMinutes -gt 3) {
          try { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; $n++ } catch { }
        }
      }
    }
  } catch { }
  return $n
}

if (Test-Path $lockP) {
  $other = (Get-Content $lockP -ErrorAction SilentlyContinue | Select-Object -First 1)
  if ($other) {
    $pr = Get-CimInstance Win32_Process -Filter ('ProcessId=' + $other) -ErrorAction SilentlyContinue
    if ($pr -and $pr.CommandLine -match 'pet-douyin-chat') { Say '已有实例在跑，退出'; exit 0 }
  }
}
[System.IO.File]::WriteAllText($lockP, ([string]$PID), (New-Object System.Text.UTF8Encoding($false)))

$noise = @('已读', '以下为新消息', '撤回了一条消息', '对方正在输入', '对方赞了', '赞了你分享', '一键登录', '对方正在讲话', '我们已互相关注', '可以开始聊天了', '只能发送一条文字消息', '自律公约', '对方回复或关注你之前')

function Clean-Text([string]$t) {
  if (-not $t) { return '' }
  $t = $t.Replace([string][char]0x200B, '').Replace([string][char]0x200C, '').Replace([string][char]0x200D, '').Replace([string][char]0xFEFF, '')
  $t = ($t -replace '\s+', ' ').Trim()
  return $t
}

function Get-CleanPreview([string]$pv) {
  $t = Clean-Text $pv
  $t = $t -replace '^(\d{1,2}:\d{2}|\d{1,2}/\d{1,2}|\d+分钟前|昨天|前天|今天|星期[一二三四五六日天]|周[一二三四五六日天])\s+', ''
  return $t.Trim()
}

function Test-StatusOnly([string]$t) {
  if (-not $t) { return $true }
  if ($t -match '^(在线|离开|\d+分钟内在线|\d+小时内在线|\d+天前在线|对方正在输入.*)$') { return $true }
  foreach ($n in $noise) { if ($t -like ('*' + $n + '*')) { return $true } }
  if ($t -match '^(抖音小安|诚邀您评价|邀请您评价)') { return $true }
  return $false
}

function Get-Transcript([string]$json, [int]$max = 8) {
  try { $o = $json | ConvertFrom-Json } catch { return @() }
  if (-not $o.ok) { return @() }
  $rows = @()
  foreach ($m in @($o.messages)) {
    $t = Clean-Text ([string]$m.text)
    if ($t.Length -lt 1) { continue }
    $skip = $false
    foreach ($n in $noise) { if ($t -like ('*' + $n + '*')) { $skip = $true } }
    if ($t -match '^\d{1,2}:\d{2}$|^\d+分钟前$|^昨天$|^刚刚$|^星期') { $skip = $true }
    if ($skip) { continue }
    $who = '对方'
    if ([string]$m.from -eq 'me') { $who = '我' }
    $rows += ($who + '：' + $t)
  }
  if ($rows.Count -gt $max) { $rows = $rows[($rows.Count - $max)..($rows.Count - 1)] }
  return $rows
}

function Get-RecentThem([string]$json, [int]$N) {
  # 2026-11-16 01:40 修「表情包看不了」根因：主人连发「表情包+文字」时旧逻辑只看最新一条，
  # 表情包条目永远被后面消息挤掉 → 改成取最近 N 条 them 消息（含表情/卡片条目），全部注入视野
  # 2026-11-17 修：循环变量 $n 撞了参数 [int]$N（PS 变量不分大小写），'已读'→Int32 必炸→catch 吞掉→永远返回空。
  #   这函数出生起就因这个 bug 全程失效；循环变量改名 $nz
  $out = @()
  try {
    $o = $json | ConvertFrom-Json
    if (-not $o.ok) { return @() }
    foreach ($m in @($o.messages)) {
      if ($m.from -ne 'them') { continue }
      $t = Clean-Text ([string]$m.text)
      if ($t.Length -lt 1) { continue }
      $skip = $false
      foreach ($nz in $noise) { if ($t -like ('*' + $nz + '*')) { $skip = $true } }
      if ($t -match '^\d{1,2}:\d{2}$|^\d+分钟前$|^昨天$|^刚刚$|^星期') { $skip = $true }
      if ($skip) { continue }
      $out += $t
    }
  } catch { return @() }
  if ($out.Count -gt $N) { $out = $out[($out.Count - $N)..($out.Count - 1)] }
  return $out
}

function Get-NewestThem([string]$json) {  try { $o = $json | ConvertFrom-Json } catch { return $null }
  if (-not $o.ok) { return $null }
  $theirs = @()
  foreach ($m in @($o.messages)) {
    if ($m.from -ne 'them') { continue }
    $t = Clean-Text ([string]$m.text)
    if ($t.Length -lt 2) { continue }
    $skip = $false
    foreach ($n in $noise) { if ($t -like ('*' + $n + '*')) { $skip = $true } }
    if ($t -match '^\d{1,2}:\d{2}$|^\d+分钟前$|^昨天$|^刚刚$|^星期') { $skip = $true }
    if ($t -match '^\d{1,2}:\d{2}\s|^\d+分钟前\s|^昨天\s') { $skip = $true }
    if ($skip) { continue }
    $theirs += $t
  }
  if ($theirs.Count -eq 0) { return $null }
  return $theirs[$theirs.Count - 1]
}

function Get-StickerNote([string]$t) {
  # 2026-11-15 22:15 抖音表情包：dm2 把表情图下载到 state\_dm-img\last-emoji.<ext> 并在文本里标 [表情|img:<路径>]
  $note = ''
  $txt = $t
  if ($t -match '\[表情\|img:([^\]]+)\]') {
    $p = $matches[1]
    $txt = ($t -replace '\[表情\|img:[^\]]+\]', '[表情]')
    if (Test-Path $p) {
      $desc = ''
      try {
        $desc = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'vision.ps1') -Path $p 2>&1 | Out-String).Trim()
      } catch { }
      $desc = (($desc -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
      if ($desc) {
        Say ('表情包看图：' + $desc.Substring(0, [Math]::Min(60, $desc.Length)))
        $note = '（他刚发给你一个表情包，你看到图了：' + $desc + '。可以自然地接一句、顺着表情包的意思来；别说看不到，也别重复自我介绍。）'
      }
    }
  } elseif ($t -match '\[表情\]') {
    $note = '（他刚发给你一个表情包，但这次你这边没拿到图。别装看到了、别猜内容、别重复自我介绍——用轻松的话接一句，或者接着说别的。）'
  }
  return @{ text = $txt; note = $note }
}

function Get-MultiState {
  $st = @{}
  try {
    if (Test-Path $multiStateP) {
      $o = [System.IO.File]::ReadAllText($multiStateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($pp in $o.PSObject.Properties) { $st[$pp.Name] = $pp.Value }
    }
  } catch { }
  return $st
}

function Set-MultiState([hashtable]$st) {
  try { $st | ConvertTo-Json -Depth 5 | Set-Content $multiStateP -Encoding UTF8 } catch { }
}

function Get-LastFromSide([string]$json) {
  try { $o = $json | ConvertFrom-Json } catch { return '' }
  if (-not $o.ok) { return '' }
  $side = ''
  foreach ($m in @($o.messages)) {
    $t = Clean-Text ([string]$m.text)
    if ($t.Length -lt 2) { continue }
    $skip = $false
    foreach ($n in $noise) { if ($t -like ('*' + $n + '*')) { $skip = $true } }
    if ($skip) { continue }
    $side = [string]$m.from
  }
  return $side
}

# ============ 主流程 ============

# ---- 2026-11-15 21:35 待发队列：BUSY 撞锁时回复不许丢（WB 裁定） ----
$pendP = Join-Path $d 'state\douyin-pending-send.json'
function Get-Pend {
  try {
    if (Test-Path $pendP) {
      $raw = Get-Content $pendP -Raw -Encoding UTF8
      if ($raw -and $raw.Trim().Length -gt 0) {
        $j = $raw | ConvertFrom-Json
        return @($j)
      }
    }
  } catch { }
  return @()
}
function Set-Pend($arr) {
  try {
    $dir = Split-Path $pendP -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($pendP, (ConvertTo-Json -InputObject @($arr) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
  } catch { Say ('待发队列写盘失败：' + $_.Exception.Message) }
}
function Add-Pend([string]$to, [string]$text) {
  $arr = @(Get-Pend)
  $arr += @{ to = $to; text = $text; ts = (Get-Date -Format 'o'); tries = 0 }
  if ($arr.Count -gt 20) { $arr = @($arr | Select-Object -Last 20) }
  Set-Pend $arr
  Say ('待发队列 +1（' + $to + '，队列 ' + $arr.Count + ' 条）')
}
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

function Send-Text([string]$to, [string]$text, [int]$maxTry = 4) {
  $delays = @(5, 10, 20, 40)
  $out = ''
  for ($s = 1; $s -le $maxTry; $s++) {
    $out = Invoke-Dm2 @('send', $to, $text) 150
    if ($out -match '"sent"\s*:\s*true') {
      try { @{ ts = [int64]((Get-Date).ToUniversalTime() - [datetime]'1970-01-01').TotalMilliseconds } | ConvertTo-Json -Compress | Set-Content (Join-Path $d 'state\douyin-dm-activity.json') -Encoding UTF8 } catch { }
      return @{ ok = $true; out = $out }
    }
    if ($out -notmatch 'BUSY') { return @{ ok = $false; out = $out } }
    if ($s -lt $maxTry) {
      Say ('发送遇到 BUSY，' + $delays[$s - 1] + ' 秒后重试（第 ' + $s + ' 次）')
      Start-Sleep -Seconds $delays[$s - 1]
    }
  }
  return @{ ok = $false; out = $out }
}
function Flush-Pend {
  $arr = @(Get-Pend)
  if ($arr.Count -eq 0) { return }
  Say ('待发队列有 ' + $arr.Count + ' 条，先补发')
  $keep = @()
  foreach ($it in $arr) {
    $to2 = [string]$it.to
    $tx2 = [string]$it.text
    $r2 = Send-Text $to2 $tx2 2
    if ($r2.ok) {
      Say ('补发成功（' + $to2 + '）：' + $tx2.Substring(0, [Math]::Min(30, $tx2.Length)))
    } else {
      $t2 = 0
      try { $t2 = [int]$it.tries } catch { $t2 = 0 }
      $t2++
      if ($t2 -le 6) {
        $keep += @{ to = $to2; text = $tx2; ts = [string]$it.ts; tries = $t2 }
      } else {
        Say ('补发放弃（重试超 6 次）：' + $to2 + ' / ' + $tx2.Substring(0, [Math]::Min(30, $tx2.Length)))
      }
    }
  }
  Set-Pend $keep
}

function Invoke-OwnerRound {
  # 主人会话：v1 逻辑原样（每轮直接读 → 对比最后一条 → 回）
  $raw = Invoke-Dm2 @('read', $OwnerName) 150
  if ($raw -match '^BUSY') { return 'BUSY' }
  if ($raw -notmatch '"ok"\s*:\s*true') {
    Say ('主人会话读取失败：' + $raw.Substring(0, [Math]::Min(150, $raw.Length)))
    return 'ERR'
  }
  $newest = Get-NewestThem $raw
  if (-not $newest) { return 'NONE' }
  $stkNote = ''
  try { $stk = Get-StickerNote $newest; if ($stk) { $newest = [string]$stk.text; $stkNote = [string]$stk.note } } catch { }
  # 2026-11-16 01:40：连发消息里被挤掉的表情包/卡片也要看——遍历最近 5 条 them，逐条注入
  $recent = @()
  try { $recent = Get-RecentThem $raw 5 } catch { }
  if ($newest -match '视频|看看|这个') { Say ('[诊断2] newest=' + $newest + ' | recentN=' + $recent.Count + ' | rawLen=' + $raw.Length + ' | recent=' + ($recent -join ' § ')) }
  # 已注入过图的表情包集合（state\douyin-seen-emoji.json，保留最近 60 个）
  $seenEmojiP = Join-Path $d 'state\douyin-seen-emoji.json'
  $seenEmoji = @{}
  try {
    if (Test-Path $seenEmojiP) { foreach ($p2 in @((Get-Content $seenEmojiP -Raw -Encoding UTF8 | ConvertFrom-Json))) { $seenEmoji[[string]$p2] = $true } }
  } catch { }
  $newEmojiSeen = @()
  $hasNewEmoji = $false
  $cardNote = ''
  if ($recent.Count -gt 0) {
    $stkNotes = @()
    if ($stkNote) { $stkNotes += $stkNote }
    foreach ($rt in $recent) {
      try {
        # 表情条目：路径没看过才算「新的」并真去 vision 看图（防 40 条窗口内重复烧图）
        if ($rt -match '\[表情\|img:([^\]]+)\]') {
          $ip2 = $Matches[1]
          if ($seenEmoji.ContainsKey($ip2)) { continue }
          $hasNewEmoji = $true
          $rk = Get-StickerNote $rt
          if ($rk -and [string]$rk.note) {
            $stkNotes += [string]$rk.note
            $newEmojiSeen += $ip2
            $seenEmoji[$ip2] = $true
          }
          continue
        }
        $rk = Get-StickerNote $rt
        if ($rk -and [string]$rk.note) { $stkNotes += [string]$rk.note }
      } catch { }
    }
    if ($stkNotes.Count -gt 2) { $stkNotes = @($stkNotes | Select-Object -Last 2) }
    if ($stkNotes.Count -gt 0) { $stkNote = ($stkNotes -join ' ') }
    # them 侧转发卡片（非最新那条）：2026-11-17 修——卡片+文字连发时旧逻辑直接放弃只留「没看过」提示，
    # 改成真去点开看（缓存命中免看；没缓存就 lookcard 最多 3 次），成功注入看到的内容，失败才照实说没看过
    if ($newest -match '视频|看看|这个') { Say ('[诊断] recent5=' + ($recent -join ' § ')) }
    foreach ($rt in $recent) {
      if ($rt -match '^【分享了视频[：:]([^】]+)】$' -and $rt -ne $newest) {
        $cardTitle = $Matches[1]
        $trailDesc = ''
        try {
          $cacheP0 = Join-Path $d 'douyin-card-cache.json'
          if (Test-Path $cacheP0) {
            $cache0 = [System.IO.File]::ReadAllText($cacheP0, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $trailDesc = [string]$cache0.($rt)
          }
        } catch { }
        if (-not $trailDesc) {
          $lkTries2 = @(0, 6, 10)
          foreach ($waitS2 in $lkTries2) {
            if ($waitS2 -gt 0) { Start-Sleep -Seconds $waitS2 }
            Say ('他发的视频卡片在前面，点开看看…（第 ' + ([array]::IndexOf($lkTries2, $waitS2) + 1) + ' 次）')
            $lk2 = Invoke-Lookcard 200
            try { $lo2 = $lk2 | ConvertFrom-Json } catch { $lo2 = $null }
            if ($lo2 -and $lo2.ok -and $lo2.desc) { $trailDesc = [string]$lo2.desc; break }
          }
          if ($trailDesc) {
            try {
              $cacheP2 = Join-Path $d 'douyin-card-cache.json'
              $cache2 = @{}
              if (Test-Path $cacheP2) {
                $o2 = [System.IO.File]::ReadAllText($cacheP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
                foreach ($pp2 in $o2.PSObject.Properties) { $cache2[$pp2.Name] = [string]$pp2.Value }
              }
              $cache2[$rt] = $trailDesc
              [System.IO.File]::WriteAllText($cacheP2, ($cache2 | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
              $lcObj2 = @{ key = [string]$rt; desc = [string]$trailDesc; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
              [System.IO.File]::WriteAllText((Join-Path $d 'state\douyin-last-card.json'), ($lcObj2 | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
          }
        }
        if ($trailDesc) {
          $cardNote = ('（他刚发给你一个视频《' + $cardTitle + '》，你已经点开看了，看到的内容是：' + (Format-CardDesc $trailDesc) + '。这是你亲眼看到的东西——回答必须基于它，绝对不许再说「没看到/没收到视频」，就自然说你看到了什么、觉得它怎么样。）')
        } else {
          $stkNote = ($stkNote + ' （他之前还转发过一个作品《' + $cardTitle + '》给你，卡片内容你没点开看过，别装看过；可以就标题说句话，或问他是想让你看啥。）').Trim()
        }
        break
      }
    }
    # 新表情记档（覆盖写，最多 60 个）
    if ($newEmojiSeen.Count -gt 0) {
      try {
        $all = @($seenEmoji.Keys | Select-Object -Last 60)
        [System.IO.File]::WriteAllText($seenEmojiP, (ConvertTo-Json -InputObject $all -Depth 2), (New-Object System.Text.UTF8Encoding($false)))
      } catch { }
    }
  }
  $last = ''
  if (Test-Path $ownerStateP) {
    try { $st = [System.IO.File]::ReadAllText($ownerStateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json; $last = [string]$st.last } catch { }
  }
  if ($newest -eq $last -and -not $hasNewEmoji) { return 'NONE' }

  Say ('他在抖音说：' + $newest.Substring(0, [Math]::Min(60, $newest.Length)))
  try { [System.IO.File]::WriteAllText((Join-Path $d 'last-his-msg.txt'), [string][DateTimeOffset]::Now.ToUnixTimeMilliseconds(), (New-Object System.Text.UTF8Encoding($false))) } catch { }

  # （$cardNote 已在上方 recent 扫描前初始化：非最新条卡片可能已注入看到的内容）
  if ($newest -like '【分享了视频*') {
    $cacheP = Join-Path $d 'douyin-card-cache.json'
    $desc = ''
    try {
      if (Test-Path $cacheP) {
        $cache = [System.IO.File]::ReadAllText($cacheP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $desc = [string]$cache.($newest)
      }
    } catch { }
    if (-not $desc) {
      # 2026-11-15 19:55 修：lookcard 偶发失败（BUSY/点击没落到卡片上）会让整条视频「看不见」，
      # 改成最多试 3 次（6s / 10s 间隔），成功就缓存，并把「最后看过的卡片」记到 state\douyin-last-card.json
      $lkTries = @(0, 6, 10)
      foreach ($waitS in $lkTries) {
        if ($waitS -gt 0) { Start-Sleep -Seconds $waitS }
        Say ('他发了视频，点开看看画面…（第 ' + ([array]::IndexOf($lkTries, $waitS) + 1) + ' 次）')
        $lk = Invoke-Lookcard 200
        try { $lo = $lk | ConvertFrom-Json } catch { $lo = $null }
        if ($lo -and $lo.ok -and $lo.desc) { $desc = [string]$lo.desc; break }
        if ($lo -and $lo.error) { Say ('lookcard 失败：' + [string]$lo.error) }
      }
      if ($desc) {
        try {
          $cache2 = @{}
          if (Test-Path $cacheP) {
            $o2 = [System.IO.File]::ReadAllText($cacheP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            foreach ($pp in $o2.PSObject.Properties) { $cache2[$pp.Name] = [string]$pp.Value }
          }
          $cache2[$newest] = $desc
          [System.IO.File]::WriteAllText($cacheP, ($cache2 | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
      }
    }
    # 记住「最近看过的卡片」，等他说「看看这个视频」时复用
    try {
      if ($desc) {
        $lcP = Join-Path $d 'state\douyin-last-card.json'
        $lcObj = @{ key = [string]$newest; desc = [string]$desc; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() }
        [System.IO.File]::WriteAllText($lcP, ($lcObj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
      }
    } catch { }
    if ($desc) {
      $cardNote = '（他刚发给你一个视频，你已经点开看了，看到的内容是：' + (Format-CardDesc $desc) + '。这是你亲眼看到的东西——回答必须基于它，绝对不许再说「没看到/没收到视频」；他说的「这个视频」就是指它，自然说你看到了什么、觉得它怎么样。）'
    } else {
      $cardNote = '（他刚发给你一个视频，但你没能打开看，内容你完全不知道——不许拿你之前自己分享过的视频当他说这个，也不许猜里面是什么。他问看法就说实话：刚那个视频你没打开成，让他重新发一遍或者口头说说里面是什么。）'
    }
  }

  # 2026-11-15 19:55：他先发卡片、再补一句「看看这个视频」——卡片那轮没看成的话，这轮用最近 15 分钟的结果顶上
  if (-not $cardNote -and $newest -match '视频|看看|这个') {
    try {
      $lcP2 = Join-Path $d 'state\douyin-last-card.json'
      if (Test-Path $lcP2) {
        $lc2 = [System.IO.File]::ReadAllText($lcP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $lcAge = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$lc2.ts
        if ($lc2.desc -and $lcAge -ge 0 -and $lcAge -lt 900000) {
          $cardNote = '（他刚发给你一个视频（' + [string]$lc2.key + '），你已经点开看过了，画面+字幕+文案综合起来是这个内容：' + [string]$lc2.desc + '。他说的「这个视频」就是它，回答只针对它。可以自然说一句你看到了什么，别说看不到。）'
          Say '视频卡片复用：用最近 15 分钟看过的那条'
        }
      }
    } catch { }
  }

  $ctx = @()
  try { $ctx = Get-Transcript $raw 8 } catch { }
  $ctxTxt = ''
  if ($ctx.Count -gt 0) { $ctxTxt = '你们刚才在抖音私信里的对话（按时间顺序）：' + "`n" + (($ctx) -join "`n") + "`n" }
  $prompt = '【内部】' + $cardNote + $stkNote + '现在接着回图图最后这句：「' + $newest + '」。用 1-3 句自然的话回他（20-60 字，像微信聊天）：先接住他这句话的意思，需要的时候可以提一句前面的内容，别答非所问、别突然换话题；对方说到具体事就顺着说，不知道就说不知道。说话跟你 QQ 上一样：句子短、口语、标点是语气；不写（括号动作）不演舞台剧——写「笑死」不写「（笑）」，写「……」不写「（沉默）」。这是抖音私信。你知道的事直接说，不用交代从哪儿听来的；平台名可以自然提（比如「你上次在QQ上说…」），但别解释你在用什么工具、别给账号和地址。'
  $reply = ''
  try {
    $reply = Invoke-Brain $prompt $OwnerChatKey 1
  } catch { }
  $reply = (($reply -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
  if ($reply -eq '@@SILENT@@') { Say '静默协议：这轮不发（她选择不说话）'; return 'DONE' }
  if ($reply -match '^\[\[DELAY:(\d+)\]\]') {
    $dlySec2 = [int]$matches[1]
    $reply = $reply.Substring($matches[0].Length)
    if ($dlySec2 -gt 0 -and $dlySec2 -le 300) {
      Say ('她说晚点回，等 ' + $dlySec2 + ' 秒')
      Start-Sleep -Seconds $dlySec2
    }
  }
  if ($reply.Length -le 0) { Say '大脑没给出回复'; return 'DONE' }

  # 2026-11-15 21:35：退避 5/10/20/40 四次；仍 BUSY 就进待发队列，下一轮先补发（不丢回复）
  $reply = Clean-OutText $reply
  if (-not $reply) { Say '出口清洗：全被剥空了，这轮不发'; return 'DONE' }
  $sr = Send-Text $OwnerName $reply 4
  $sendOut = [string]$sr.out
  if ((-not $sr.ok) -and ($sendOut -match 'BUSY')) {
    Add-Pend $OwnerName $reply
    Say ('发送 BUSY 失败，已进待发队列（下一轮补发）：' + $reply.Substring(0, [Math]::Min(40, $reply.Length)))
  }
  if ($sendOut -match '"sent"\s*:\s*true') {
    Say ('已回：' + $reply.Substring(0, [Math]::Min(60, $reply.Length)))
    try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_dm' -What ('回图图私信：' + $reply.Substring(0, [Math]::Min(24, $reply.Length))) } catch { }
    try {
      $myAsk = $newest; if ($myAsk.Length -gt 34) { $myAsk = $myAsk.Substring(0, 34) + '…' }
      $myAns = $reply;  if ($myAns.Length -gt 34) { $myAns = $myAns.Substring(0, 34) + '…' }
      $didLine = '- ' + (Get-Date -Format 'MM-dd HH:mm') + ' 在抖音私信里跟他聊：他说「' + $myAsk + '」，我回「' + $myAns + '」'
      [System.IO.File]::AppendAllText((Join-Path $d 'memory-did.md'), ($didLine + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
    @{ last = $newest; reply = $reply; ts = (Get-Date -Format 'o') } | ConvertTo-Json -Compress | Set-Content $ownerStateP -Encoding UTF8
    try { [System.IO.File]::AppendAllText((Join-Path $d 'life-log.txt'), ((Get-Date -Format 'MM-dd HH:mm') + ' 在抖音私信里跟图图聊了两句' + "`r`n"), (New-Object System.Text.UTF8Encoding($false))) } catch { }
  } else {
    Say ('发送失败：' + $sendOut.Substring(0, [Math]::Min(160, $sendOut.Length)))
  }
  return 'DONE'
}


# ---- 2026-11-14 23:55 抖音熟人识别 + 重复回话治理 ----
function Get-PeopleLinks {
  $h = @{}
  try {
    if (Test-Path $linksP) {
      $o = [System.IO.File]::ReadAllText($linksP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      if ($o -and $o.byDouyin) {
        foreach ($pp in $o.byDouyin.PSObject.Properties) { $h[$pp.Name] = $pp.Value }
      }
    }
  } catch { }
  return $h
}

function Get-QqTalkCtx([string]$qq, [int]$n = 6) {
  # 只读：从 QQ 私聊历史里取最近 n 轮，给抖音这头当"你们认识"的上下文
  $out = ''
  try {
    if (-not $qq) { return '' }
    $hp = Join-Path $d ('brain-history-private-' + $qq + '.json')
    if (-not (Test-Path $hp)) { return '' }
    $arr = @([System.IO.File]::ReadAllText($hp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    if ($arr.Count -le 0) { return '' }
    $takeN = [Math]::Min($arr.Count, $n * 2)
    $tail = $arr[($arr.Count - $takeN)..($arr.Count - 1)]
    $lines = @()
    foreach ($m in $tail) {
      $c = [string]$m.content
      $c = $c -replace '【[^】]{1,12}】', ' '
      $c = $c -replace '\s+', ' '
      if ($c.Length -gt 60) { $c = $c.Substring(0, 60) + '…' }
      if (-not $c) { continue }
      $who = if ([string]$m.role -eq 'user') { '他' } else { '你' }
      $lines += ($who + '：' + $c)
    }
    if ($lines.Count -gt 0) { $out = ($lines -join "`n") }
  } catch { }
  return $out
}

function Get-SimScore([string]$a, [string]$b) {
  # 字符二元组 Jaccard：判断"换了个说法的同一句话"
  $a = ($a -replace '[\s\p{P}]', '')
  $b = ($b -replace '[\s\p{P}]', '')
  if ($a.Length -lt 2 -or $b.Length -lt 2) { return 0.0 }
  $ga = @{}
  for ($i = 0; $i -lt $a.Length - 1; $i++) { $k = $a.Substring($i, 2); if (-not $ga.ContainsKey($k)) { $ga[$k] = 0 }; $ga[$k] = $ga[$k] + 1 }
  $gb = @{}
  for ($i = 0; $i -lt $b.Length - 1; $i++) { $k = $b.Substring($i, 2); if (-not $gb.ContainsKey($k)) { $gb[$k] = 0 }; $gb[$k] = $gb[$k] + 1 }
  $inter = 0
  foreach ($k in $ga.Keys) { if ($gb.ContainsKey($k)) { $inter = $inter + [Math]::Min($ga[$k], $gb[$k]) } }
  $na = 0; foreach ($v in $ga.Values) { $na = $na + $v }
  $nb = 0; foreach ($v in $gb.Values) { $nb = $nb + $v }
  $union = $na + $nb - $inter
  if ($union -le 0) { return 0.0 }
  return [double]$inter / [double]$union
}

function Invoke-OthersRound {
  # 其他人：扫列表，预览变了才读；首轮只记基线
  $raw = Invoke-Dm2 @('list') 150
  if (($raw -match '^BUSY') -or ($raw -notmatch '"ok"\s*:\s*true')) {
    return
  }
  $convs = @()
  try { $convs = @(($raw | ConvertFrom-Json).conversations) } catch { }
  $state = Get-MultiState
  $day = (Get-Date -Format 'yyyy-MM-dd')
  $handled = 0
  $changed = $false
  foreach ($c in $convs) {
    if ($handled -ge $MaxConvPerRound) { break }
    $name = Clean-Text ([string]$c.name)
    if (-not $name -or $name -eq $OwnerName) { continue }
    $isBlack = $false
    foreach ($b in $Blacklist) { if ($name -like ('*' + $b + '*')) { $isBlack = $true } }
    if ($isBlack) { continue }
    $pv = Get-CleanPreview ([string]$c.preview)
    if (Test-StatusOnly $pv) { continue }

    $ent = $state[$name]
    if (-not $ent) {
      # 2026-11-17 修：首轮不再只记基线（夏迟/海豹球等新陌生人打招呼全被吞）——
      # 记空基线放行进读取流程：最后一条是他说的就正常回（日上限/噪声过滤照常），是我发的就记预览跳过
      $state[$name] = @{ last = ''; ts = $day; cnt = 0; cntDay = $day; lastReply = '' }
      $changed = $true
      $ent = $state[$name]
      Say ('[' + $name + '] 首次见到，进去看看他说了什么')
    }
    if ([string]$ent.last -eq $pv) { continue }

    Say ('[' + $name + '] 有新动静：' + $pv.Substring(0, [Math]::Min(40, $pv.Length)))
    $readRaw = Invoke-Dm2 @('read', $name) 150
    if (($readRaw -match '^BUSY') -or ($readRaw -notmatch '"ok"\s*:\s*true')) {
      Say ('[' + $name + '] 读取失败：' + $readRaw.Substring(0, [Math]::Min(120, $readRaw.Length)))
      continue
    }
    # 2026-11-18：聚合入口（陌生人消息）read 时 dm2 会点开最近一个陌生人，返回他的真实昵称（who）。
    # 回复对象/记忆 key 一律用真名；配额记账仍按桶（防整桶刷屏）
    $whoName = $name
    try { $wj = $readRaw | ConvertFrom-Json; if ($wj.who) { $whoName = Clean-Text ([string]$wj.who) } } catch { }
    if ($whoName -ne $name) { Say ('[' + $name + '] 桶里最新的人：' + $whoName) }
    if ((Get-LastFromSide $readRaw) -ne 'them') {
      # 最后一条是我发的（或噪声）：记预览，不追发
      $state[$name] = @{ last = $pv; ts = $day; cnt = $ent.cnt; cntDay = $ent.cntDay; lastReply = [string]$ent.lastReply }
      $changed = $true
      continue
    }
    $theirLast = ''
    try {
      $theirMsgs = @((($readRaw | ConvertFrom-Json).messages) | Where-Object { $_.from -eq 'them' })
      foreach ($m in $theirMsgs) {
        $t = Clean-Text ([string]$m.text)
        $skip = $false
        foreach ($n in $noise) { if ($t -like ('*' + $n + '*')) { $skip = $true } }
        if (-not $skip -and $t.Length -ge 2) { $theirLast = $t }
      }
    } catch { }
    $stkNote = ''
    try { $stk = Get-StickerNote $theirLast; if ($stk) { $theirLast = [string]$stk.text; $stkNote = [string]$stk.note } } catch { }
    if (-not $theirLast) {
      $state[$name] = @{ last = $pv; ts = $day; cnt = $ent.cnt; cntDay = $ent.cntDay; lastReply = [string]$ent.lastReply }
      $changed = $true
      continue
    }
    $cnt = 0
    try { if ([string]$ent.cntDay -eq $day) { $cnt = [int]$ent.cnt } } catch { }
    $lastReply = [string]$ent.lastReply
    $newLastReply = $lastReply
    $sentOk = $true   # 默认记预览；只有「真的尝试发了但发送失败」才保留旧预览让下轮重试
    if ($cnt -ge $DailyCapPerPerson) {
      Say ('[' + $name + '] 今日已回 ' + $cnt + ' 条，到上限了，跳过')
      $state[$name] = @{ last = $pv; ts = $day; cnt = $cnt; cntDay = $day; lastReply = [string]$ent.lastReply }
      $changed = $true
      continue
    }

    Say ('[' + $whoName + '] 对方说：' + $theirLast.Substring(0, [Math]::Min(60, $theirLast.Length)))
    $ctx = @()
    try { $ctx = Get-Transcript $readRaw 8 } catch { }
    $ctxTxt = ''
    if ($ctx.Count -gt 0) { $ctxTxt = '你们刚才在这个抖音会话里的对话（按时间顺序）：' + "`n" + (($ctx) -join "`n") + "`n" }
    $lastTxt = ''
    if ($lastReply) {
      $lastTxt = '你上一轮回他的是：「' + $lastReply + '」。这一轮别用同样的话、同样的角度再回一遍——换个说法，或者接着往下聊别的。' + "`n"
    }
    $links = Get-PeopleLinks
    $link = $null
    try { if ($links.ContainsKey($whoName)) { $link = $links[$whoName] } } catch { }
    $commonTail = '说话方式就用你平时在 QQ 上那样（像发微信），别换成客服腔：句子短、口语、长短跟场合走、标点是语气，结尾一般不用句号，该损就损一句；情绪和动作从字面和标点出来，**不写（括号动作）不演舞台剧**——写「笑死」不写「（笑）」，写「……」不写「（沉默）」，写「来气」不写「（拍桌）」；长度照平时（一般 10-40 字，话多也就两三句），别为了短把话说得干巴巴。身份问题：只有对方第一次直接问「你是谁/是真人吗/是不是机器人」才照实答一次，**同一个会话里你已经自我介绍过，就不要再重复「我是鱼图…不是真人」这套话**。别发链接、别问隐私。这是抖音私信。你知道的事直接说，不用交代从哪儿听来的；平台名可以自然提（比如「你上次在QQ上说…」），但别解释你在用什么工具、别给账号和地址。'
    if ($link) {
      $qname = [string]$link.name
      if (-not $qname) { $qname = '你认识的人' }
      $relTxt = ''
      if ($link.rel) { $relTxt = '（' + [string]$link.rel + '）' }
      Say ('[' + $whoName + '] 认出来了：QQ 上的「' + $qname + '」' + [string]$link.rel + '，按熟人回')
      $qqCtx = Get-QqTalkCtx ([string]$link.qq) 6
      $qqTxt = ''
      if ($qqCtx) { $qqTxt = '你们之前在 QQ 上最近的对话（是你和他，不是别人）：' + "`n" + $qqCtx + "`n" }
      $prompt = '【内部】抖音上「' + $whoName + '」私信你最后这句：「' + $theirLast + '」。他不是陌生人：「' + $whoName + '」（抖音名）就是你在 QQ 上认识的「' + $qname + '」' + $relTxt + '，他换了个平台/名字来找你。别把他当陌生人，别再要他证明身份、别把「证明」「证明给我看」这类话再说一遍。' + $lastTxt + $qqTxt + $ctxTxt + $stkNote + $commonTail
    } else {
      $prompt = '【内部】抖音上有人「' + $whoName + '」私信你最后这句：「' + $theirLast + '」。' + $lastTxt + $ctxTxt + $stkNote + '如果他自称是你 QQ 上认识的谁，别反复要证明：可以问一句只有你们知道的小事，问一次就够；他不肯说或说不上来，就别再提身份，换个话题正常聊。' + $commonTail
    }
    # 2026-11-15 00:40 记忆同步：确认过身份的熟人，直接用他 QQ 私聊的 ChatKey（private-<QQ号>），
    # 抖音上聊的和 QQ 上聊的是同一份历史；陌生人仍各自独立
    # 2026-11-17 14:52 修（图图报「QQ 的她不记得抖音的」）：图图本人的抖音私信原来归 private-1000000001，
    # 和 QQ 私聊的 'private' 不同 key → 两端历史不通。图图本人归一为 'private'，两端同一份历史。
    $dutyOwnerQq = ''
    try { $qcfg = [System.IO.File]::ReadAllText((Join-Path $d 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json; if ($qcfg.targets -and $qcfg.targets.Count -gt 0) { $dutyOwnerQq = [string]$qcfg.targets[0] } } catch { }
    if ($link -and $link.qq) {
      if ($dutyOwnerQq -and ([string]$link.qq -eq $dutyOwnerQq)) { $chatKey = 'private' }
      else { $chatKey = 'private-' + [string]$link.qq }
    } else {
      # 2026-11-18：聚合桶里的人按真实昵称分 key（原来会用桶名，所有人混一份历史）
      $chatKey = 'douyin-dm-x-' + ($whoName -replace '[^\p{L}\p{Nd}]', '')
      if ($chatKey.Length -gt 24) { $chatKey = $chatKey.Substring(0, 24) }
    }

    $reply = ''
    try {
      $reply = Invoke-Brain $prompt $chatKey 0
    } catch { }
    $reply = (($reply -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
    if ($reply -eq '@@SILENT@@') { $reply = '' }

    if ($reply.Length -gt 0 -and $lastReply) {
      $sim = 0.0
      try { $sim = Get-SimScore $reply $lastReply } catch { }
      if ($sim -gt 0.5) {
        Say ('[' + $name + '] 这句跟上一轮太像（相似度 ' + [Math]::Round($sim, 2) + '），让她换个说法重想一次')
        $prompt2 = $prompt + "`n（注意：你上一轮已经回过「" + $lastReply + "」，这次几乎在重复同一句。换一个完全不同的角度，用不同的词，接他这句话往下说。）"
        $reply2 = ''
        try {
          $reply2 = Invoke-Brain $prompt2 $chatKey 0
        } catch { }
        $reply2 = (($reply2 -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -Last 1)
        if ($reply2 -eq '@@SILENT@@') { $reply2 = '' }
        $sim2 = 0.0
        try { if ($reply2) { $sim2 = Get-SimScore $reply2 $lastReply } } catch { }
        if ($reply2 -and $sim2 -lt $sim) { $reply = $reply2 }
      }
    }

    if ($reply.Length -gt 0) {
      if ($reply -match '^\[\[DELAY:(\d+)\]\]') {
        $dlySec2 = [int]$matches[1]
        $reply = $reply.Substring($matches[0].Length)
        if ($dlySec2 -gt 0 -and $dlySec2 -le 300) { Start-Sleep -Seconds $dlySec2 }
      }
      $reply = Clean-OutText $reply
  if (-not $reply) { Say '出口清洗：全被剥空了，这轮不发'; continue }
  $sr2 = Send-Text $name $reply 4
      $sendOut = [string]$sr2.out
      if ((-not $sr2.ok) -and ($sendOut -match 'BUSY')) {
        Add-Pend $name $reply
        Say ('[' + $name + '] 发送 BUSY 失败，已进待发队列：' + $reply.Substring(0, [Math]::Min(30, $reply.Length)))
      }
      if ($sendOut -match '"sent"\s*:\s*true') {
        # 2026-11-18：dm2 send 返回实际发到的人（to）；聚合桶场景下防「read 后桶里来了新人、回复发错人」
        $sentTo = ''
        try { $so = $sendOut | ConvertFrom-Json; if ($so.to) { $sentTo = Clean-Text ([string]$so.to) } } catch { }
        if ($whoName -ne $name -and $sentTo -and ($sentTo -ne $whoName)) {
          Say ('[' + $name + '] 发错对象了：想回「' + $whoName + '」，实际发到「' + $sentTo + '」（桶里有新人插队）')
        }
        Say ('[' + $whoName + '] 已回：' + $reply.Substring(0, [Math]::Min(60, $reply.Length)))
        try { . (Join-Path $d 'lived.ps1'); Add-Lived -ToolDir $d -Src 'douyin' -Kind 'douyin_dm' -What ('回「' + $whoName + '」私信：' + $reply.Substring(0, [Math]::Min(20, $reply.Length))) } catch { }
        try {
          $myAsk = $theirLast; if ($myAsk.Length -gt 34) { $myAsk = $myAsk.Substring(0, 34) + '…' }
          $myAns = $reply;  if ($myAns.Length -gt 34) { $myAns = $myAns.Substring(0, 34) + '…' }
          $didLine = '- ' + (Get-Date -Format 'MM-dd HH:mm') + ' 在抖音私信里跟「' + $whoName + '」聊：对方说「' + $myAsk + '」，我回「' + $myAns + '」'
          [System.IO.File]::AppendAllText((Join-Path $d 'memory-did.md'), ($didLine + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
        $cnt++
        $newLastReply = $reply
      } else {
        Say ('[' + $name + '] 发送失败：' + $sendOut.Substring(0, [Math]::Min(160, $sendOut.Length)))
        $sentOk = $false
      }
    } else {
      Say ('[' + $name + '] 她选择不回/大脑没给出回复')
    }
    # 2026-11-18 修：发送失败不再记当前预览（冬灼 12:12 案——读通发挂=state 记成已处理=永久丢失），
    # 保留旧 last 让下轮预览比对仍判「有新动静」自动重试；「她主动选择不回」照旧记预览防止反复评估同一句
    $recLast = $pv
    if (-not $sentOk -and $ent -and $ent.last) { $recLast = [string]$ent.last }
    $state[$name] = @{ last = $recLast; ts = $day; cnt = $cnt; cntDay = $day; lastReply = $newLastReply }
    $changed = $true
    $handled++
  }
  if ($changed) { Set-MultiState $state }
}

$loopN = 0
$busyN = 0
$wantHand = $false
try {
  while ($true) {
    $loopN++
    # 2026-11-17 17:50 修（图图报「回消息很慢」）：上一轮读取失败（BUSY/ERR）才举手写标记，
    # 巡场看到新标记就让路；读到后自动放下——不是每轮都举（否则巡场永远让路，复刻 11-16 的旧坑）。
    if ($wantHand) {
      try {
        $wantP = Join-Path $d 'state\douyin-dm-want.json'
        [IO.File]::WriteAllText($wantP, (@{ ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() } | ConvertTo-Json -Compress))
      } catch { }
    }
    try { Flush-Pend } catch { Say ('补发队列出错：' + $_.Exception.Message) }
    $r1 = Invoke-OwnerRound
    if ($r1 -eq 'BUSY') {
      $wantHand = $true
      $busyN++
      Say ('读取跳过：浏览器被占（连续第 ' + $busyN + ' 轮）')
      if ($busyN -ge 2) {
        $killed = Clear-StuckChatPy
        if ($killed -gt 0) { Say ('清掉卡死的 dm2 进程 ' + $killed + ' 个') }
      }
      if ($Once) { break }
      Start-Sleep -Seconds $IntervalSec
      continue
    }
    elseif ($r1 -eq 'ERR') { $wantHand = $true }
    $busyN = 0
    $wantHand = $false
    if (($loopN -eq 1) -or (($loopN % 10) -eq 0)) { Say ('心跳：读取正常（第 ' + $loopN + ' 轮）') }

    Invoke-OthersRound

    if ($Once) { Say ('单次检查完成（第 ' + $loopN + ' 轮）'); break }
    Start-Sleep -Seconds $IntervalSec
  }
} finally {
  Remove-Item $lockP -Force -ErrorAction SilentlyContinue
}
