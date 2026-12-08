# study-learn.ps1 —— 她自己决定去贴吧进修：抓最近三天的帖子 → 她自己挑 1-2 句 → 记进学过的招
param(
  [string]$ToolDir = 'D:\dsh-pet-tools',
  [switch]$FilterTest
)
$ErrorActionPreference = 'Continue'
function Say2([string]$m) { $p = Join-Path $ToolDir 'life-log.txt'; [System.IO.File]::AppendAllText($p, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m + "`n"), (New-Object System.Text.UTF8Encoding($false))) }
# 2026-11-22：贴吧候选质量闸（老大让加）——太短/没信息/问句/吧内吐槽/脏话/喊口号/广告 一律不要
function Test-StudyLine([string]$tx) {
  $tx = ([string]$tx).Trim()
  if ($tx.Length -lt 10 -or $tx.Length -gt 36) { return $false }
  $han = ([regex]::Matches($tx, '[\u4e00-\u9fa5]')).Count
  if ($han -lt 8) { return $false }
  if ($tx -match '[\uD800-\uDFFF]') { return $false }
  if ($tx -match '(吧里|吧友|这吧|贴吧)') { return $false }
  if ($tx -match '[?？]\s*$') { return $false }
  if ($tx -match 'http|www\.|\.com|加微|微信|群号|私信|主页|同款|链接|下单|优惠|购买|广告') { return $false }
  if ($tx -match '^(可以啊|确实|真好|笑死|好家伙|离谱|绝了|服了|牛|厉害|好看|支持)') { return $false }
  if ($tx -match '(妈的|他妈|你妈|尼玛|傻逼|煞笔|狗日|日你|滚你|去死|死妈|贱人|婊|操你|草泥马)') { return $false }
  $ex = ([regex]::Matches($tx, '[!！]')).Count
  if ($ex -ge 2) { return $false }
  if ($tx -match '(谁给我|求求|救命|有没有人|在线等)') { return $false }
  return $true
}
if ($FilterTest) {
  $samples = @(
    '我缺的哈基米大旋风跟窝心脚谁给我补啊。',
    '妈的！这人太坏了！作弄猫猫！',
    '这个吧里面全是🐔，不管管？',
    '看它自己下载、自己跑完，突然有点羡慕——我干活还得一句一句地想。',
    '当年背纯净物混合物背到脑壳疼，现在你整个探案剧，我居然想重学一遍。',
    '我妈今天做了红烧肉，肥而不腻，我吃了两碗饭。',
    '可以啊'
  )
  foreach ($x in $samples) { '{0}  =>  {1}' -f (Test-StudyLine $x), $x }
  return
}
$stDay = Join-Path $ToolDir 'state\study-day.json'
$today = (Get-Date).ToString('yyyy-MM-dd')
$n = 0
try { $d = Get-Content $stDay -Raw -Encoding UTF8 | ConvertFrom-Json; if ([string]$d.date -eq $today) { $n = [int]$d.n } } catch { }
if ($n -ge 3) { Say2 '进修：今天已经去过 3 次了，先不去了'; return }
$py = 'D:\Python315\python.exe'
$pyF = Join-Path $ToolDir 'tieba-study.py'
if (-not (Test-Path $py) -or -not (Test-Path $pyF)) { Say2 '进修：没有贴吧读取脚本'; return }
# 2026-11-17 图图拍板：不要弱智吧味儿，改生活分享类吧——她学的是活人讲自己的事
$kws = @('做饭', '猫咪', '狗', '旅游', '健身', '养花', '钓鱼', '烘焙', '跑步', '骑行', '手工', '上班')
$raw = ''
for ($i = 0; $i -lt 3; $i++) {
  $kw = $kws | Get-Random
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $py
    $psi.Arguments = '"' + $pyF + '" ' + $kw + ' 10'
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $pr = [System.Diagnostics.Process]::Start($psi)
    $out = $pr.StandardOutput.ReadToEnd()
    $null = $pr.WaitForExit(90000)
  } catch { $out = '' }
  if ($out -match '"text"') { $raw = $out; break }
}
$items = @()
if ($raw) { try { $o = $raw | ConvertFrom-Json; $items = @($o.items) } catch { } }
if ($items.Count -eq 0) { Say2 '进修：这会儿没看到什么值得记的'; return }
# 2026-11-22（老大让加的）：候选先过质量闸——太短/没信息/问句/吧内吐槽/带表情 一律不给她挑
$goodItems = @()
foreach ($it in $items) {
  $tx = ([string]$it.text).Trim()
  if (-not (Test-StudyLine $tx)) { continue }
  $goodItems += @{ text = $tx }
}
if ($goodItems.Count -eq 0) { Say2 '进修：这次翻到的都不够像人话，先不记'; return }
$items = @($goodItems)
$lines = @()
$idx = 0
foreach ($it in $items) { $idx++; $lines += (([string]$idx) + ') ' + [string]$it.text) }
$listTxt = ($lines -join "`n")
$inbox = Join-Path $ToolDir 'inbox-study.txt'
# 2026-11-16 19:50：不要让她照抄原句——照抄会被「复读」出口消毒拦掉，正文全丢。
# 改成只回编号，我们按编号取原句。
$ask = '【内部】你刚去贴吧看人说话，翻到几条网友的说法（只要编号）：' + "`n" + $listTxt + "`n`n" + '挑 1 条（最多 2 条）你真心觉得有意思、以后自己可能用得上的，只回复编号（如 2 或 2,5），不要回复原句、不要解释。都不喜欢只回复 0。'
[System.IO.File]::WriteAllText($inbox, $ask, (New-Object System.Text.UTF8Encoding($false)))
$runStart = Get-Date
$outFile = Join-Path $ToolDir ('state\reply-' + [guid]::NewGuid().ToString('N') + '.txt')
try {
  $null = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $ToolDir 'pet-brain.ps1') -TextFile $inbox -ChatKey 'ownstudy' -NoHistory -NoPost -Owner 1 -Tag auto -OutFile $outFile 2>$null
} catch { }
$reply = ''
if (Test-Path $outFile) { try { $reply = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8) } catch { } }
Remove-Item $outFile -Force -ErrorAction SilentlyContinue
if (-not $reply) { try { $reply = [System.IO.File]::ReadAllText((Join-Path $ToolDir 'last-reply.txt'), [System.Text.Encoding]::UTF8) } catch { } }
if ([string]$reply -match '^@@SILENT@@') { $reply = '' }
$reply = ([string]$reply) -replace "`r", ''
# 2026-11-16 19:52：她真正的选择记在「先想过」里（那一轮 Say 会另写一句聊天腔，不能当选择）。
# 从 brain-log 找本轮之后的「先想过：N」行，取最后一个。
$planTxt = ''
try {
  $logP = Join-Path $ToolDir 'brain-log.txt'
  if (Test-Path $logP) {
    $tail = @(Get-Content $logP -Encoding UTF8 -Tail 60)
    foreach ($ln in $tail) {
      if ($ln -match '\[(\d{2}-\d{2} \d{2}:\d{2}:\d{2})\] 先想过：(.*)$') {
        $t = [datetime]::ParseExact(('2026-' + $matches[1]), 'yyyy-MM-dd HH:mm:ss', $null)
        if ($t -ge $runStart.AddSeconds(-5)) { $planTxt = [string]$matches[2] }
      }
    }
  }
} catch { }
$pickSrc = if ($planTxt) { $planTxt } else { $reply }
$picked = @()
$all = @($items | ForEach-Object { [string]$_.text })
foreach ($m in [regex]::Matches([string]$pickSrc, '\d+')) {
  $k = 0
  if ([int]::TryParse($m.Value, [ref]$k) -and $k -ge 1 -and $k -le $all.Count) {
    $cand = $all[$k - 1]
    if ($cand.Length -ge 10 -and $cand.Length -le 36 -and ($picked -notcontains $cand)) { $picked += $cand }
  }
}
if ($picked.Count -eq 0) {
  # 兜底：她要是还是照抄了原句，就按包含关系对上号
  foreach ($ln in ($reply -split "`n")) {
    $t = $ln.Trim()
    $t = $t -replace '^[-*·•\d\.、\)）\s]+', ''
    $t = $t.Trim('「', '」', '"', '“', '”', ' ')
    if ($t.Length -lt 4) { continue }
    foreach ($cand in $all) {
      if ($t.Length -ge 6 -and ($cand.Contains($t) -or $t.Contains($cand))) { if ($picked -notcontains $cand) { $picked += $cand }; break }
    }
  }
}
if ($picked.Count -eq 0) { Say2 '进修：看了一圈，没挑中要记的'; return }
$picked = @($picked | Select-Object -First 2 | Select-Object -Unique)
. (Join-Path $ToolDir 'lessons.ps1')
foreach ($t in $picked) { Add-Lesson -ToolDir $ToolDir -Source 'tieba' -Kind 'observe' -Trigger '看到别人这么说' -Lesson $t -Weight 2 }
$n++
try { [System.IO.File]::WriteAllText($stDay, (ConvertTo-Json @{ date = $today; n = $n } -Compress), (New-Object System.Text.UTF8Encoding($false))) } catch { }
$log = Join-Path $ToolDir 'proactive-log.txt'
[System.IO.File]::AppendAllText($log, ((Get-Date).ToString('MM-dd HH:mm') + ' 去贴吧看人说话，记下：' + ($picked -join ' / ') + "`n"), (New-Object System.Text.UTF8Encoding($false)))
Say2 ('进修：记下 ' + $picked.Count + ' 句 → ' + ($picked -join ' / '))
