# tools-a.ps1 -- 工具执行体（前半：表情/磁盘/清理/群/空间/待办/静音/邀请）
# 由 pet-brain.ps1 点选加载；$name / $tc / $result / $toolDir 等由调用方提供

# brain-tools.ps1 -- 18 个工具的执行逻辑（由 pet-brain.ps1 点选加载）
#
# 依赖调用方提供：$name 工具名、$tc 工具调用对象、$result 结果、$toolDir / $cmd / $dangerP 等
#


# ---- 同意判定（2026-10-25 抽成函数：修引用回复/合并消息/口语误伤）----
# 规则：必须图图本人；必须整句是简短答应；带否定/疑问不算；容忍句尾标点、口语尾词、引用前缀。
function Test-ConsentText([string]$rawText, [string]$owner) {
  if ([string]$owner -ne '1') { return $false }
  $b = ($rawText -replace '^【[^】]*】\s*', '').Trim()
  # 引用回复前缀（含全角/半角括号、原话里可能还有括号）
  $b = ($b -replace '(?s)^（他在回复[^\n]*）\s*', '')
  $b = ($b -replace '(?s)^\(他在回复[^\n]*\)\s*', '')
  $b = ($b -replace '[「」『』]', ' ')
  $b = ($b -replace '[。！!～~，,、\s]+$', '').Trim()
  # 否定 / 疑问 / 请求 一律不算同意
  if ($b -match '别|不|算了|取消|先不|等会|再说|吗|？|\?') { return $false }
  $b = ($b -replace '^(那就|那|就|这|现在|马上)\s*', '').Trim()
  # “发吧发吧”“发吧发吧发吧”这类重复答应
  if ($b -match '^(发吧|回吧|评吧|好的|行吧|好吧){2,}$') { return $true }
  # 去掉词内多余空格（“发 吧” → “发吧”）
  $b = ($b -replace '(?<=[\u4e00-\u9fa5]) (?=[\u4e00-\u9fa5])', '')
  $core = '发|发吧|发了|发出去|发\d{1,2}|回|回吧|可以回|评|评吧|可以评|回复吧|可以|同意|可以发|同意发|好|行|嗯|行吧|好吧|好的|好嘞|好呀|好滴|嗯嗯|可以的|ok|okay'
  $fill = '那就|就|那|现在|马上|这|条|也|都|吧'
  $toks = @(($b -split '[\s，,、]+') | Where-Object { $_ })
  if ($toks.Count -eq 0) { return $false }
  $anyCore = $false
  foreach ($t in $toks) {
    $t2 = ($t -replace '[啊呀啦了嘞吧滴～~]$', '')
    if (-not $t2) { $t2 = $t }
    if ($t2 -match ('^(' + $core + ')$')) { $anyCore = $true }
    elseif ($t2 -match ('^(' + $fill + ')$')) { }
    else { return $false }
  }
  return $anyCore
}

  if ($name -eq 'send_sticker') {
    $stkQ = ''
    try {
      $a9 = $tc.function.arguments | ConvertFrom-Json
      if ($a9.query) { $stkQ = [string]$a9.query }
    } catch { }
    $stkQ = ($stkQ -replace '[\r\n]', ' ').Trim()
    if (-not $stkQ) { $stkQ = '1' }
    Say ('工具: 发表情包（' + $stkQ + '）')
    # 2026-12-03 图图：工具调用当场真发，拿到 msgid 才算数（治"说了没发"）
    $ck = 'private'
    try { if ($ChatKey) { $ck = [string]$ChatKey } } catch { }
    # 2026-12-07 限流 v2（参考 astrbot emoji-sticker 的「概率 + 冷却 + 限额」三件套）：
    #   ①用户点名要图 → 不看概率/冷却（仍受日限）
    #   ②否则 30% 抽签（可配 STICKER_PROB）
    #   ③同会话 150 秒冷却；10 分钟 ≤2；1 小时 ≤6
    #   ④每会话每天 ≤8 张；每种情绪每天 ≤2 张；最近 3 次不重复同一情绪
    $stkSkip = $false; $stkWhy = ''
    try {
      $stkMood = ($stkQ -replace '\s+', '').Trim()
      $askedRe = '表情包|来张图|发张图|发个图|贴纸|斗图|发这个|发这张'
      $stkAsked = ($Text -match $askedRe)
      $rateP = Join-Path 'D:\dsh-pet-tools' 'state\sticker-rate.json'
      $nowS = [DateTimeOffset]::Now.ToUnixTimeSeconds()
      $dayS = [DateTimeOffset]::Now.ToUnixTimeSeconds() - ([DateTimeOffset]::Now.ToUnixTimeSeconds() % 86400)
      $rate = @{}
      if (Test-Path $rateP) { try { $rate = (Get-Content $rateP -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $rate = @{} } }
      $hist = @()
      try { $prop = $rate.PSObject.Properties | Where-Object { $_.Name -eq $ck }; if ($prop) { $hist = @($prop.Value) } } catch { }
      $hist = @($hist | Where-Object { $nowS - [long]$_ -lt 3600 })
      $maxTs = 0; if ($hist.Count -gt 0) { $maxTs = ($hist | Measure-Object -Maximum).Maximum }
      $gap = if ($hist.Count -gt 0) { $nowS - [long]$maxTs } else { 999999 }
      $in10 = @($hist | Where-Object { $nowS - [long]$_ -lt 600 }).Count
      $dayKey = 'day|' + $ck
      $dayHist = @(); try { $dp = $rate.PSObject.Properties | Where-Object { $_.Name -eq $dayKey }; if ($dp) { $dayHist = @($dp.Value | Where-Object { [long]$_ -ge $dayS }) } } catch { }
      $moodKey = 'mood|' + $ck + '|' + $stkMood
      $moodHist = @(); try { $mp = $rate.PSObject.Properties | Where-Object { $_.Name -eq $moodKey }; if ($mp) { $moodHist = @($mp.Value | Where-Object { [long]$_ -ge $dayS }) } } catch { }
      $recentKey = 'recent|' + $ck
      $recent = @(); try { $rp = $rate.PSObject.Properties | Where-Object { $_.Name -eq $recentKey }; if ($rp) { $recent = @($rp.Value) } } catch { }
      $prob = 30
      if ($env:STICKER_PROB -match '^\d+$') { $prob = [int]$env:STICKER_PROB }
      if (-not $stkAsked) {
        if ($stkMood -and ($recent -contains $stkMood)) { $stkSkip = $true; $stkWhy = ('最近刚发过「' + $stkMood + '」，别重样') }
        elseif ((Get-Random -Minimum 1 -Maximum 101) -gt $prob) { $stkSkip = $true; $stkWhy = ('这次抽签没过（' + $prob + '% 概率），用文字接') }
      }
      if (-not $stkSkip) {
        if ($gap -lt 150) { $stkSkip = $true; $stkWhy = ('刚发过表情包（' + $gap + ' 秒前），太密') }
        elseif ($in10 -ge 2) { $stkSkip = $true; $stkWhy = ('10 分钟内已发 ' + $in10 + ' 条，太密') }
        elseif ($hist.Count -ge 6) { $stkSkip = $true; $stkWhy = ('一小时里发了 ' + $hist.Count + ' 条，太多') }
        elseif ($dayHist.Count -ge 8) { $stkSkip = $true; $stkWhy = ('今天已经发了 ' + $dayHist.Count + ' 张表情包，够了') }
        elseif ($stkMood -and $moodHist.Count -ge 2) { $stkSkip = $true; $stkWhy = ('「' + $stkMood + '」今天已经用过 2 次') }
      }
      if ($stkSkip) { Say ('表情包限流：' + $ck + ' ' + $stkWhy + $(if ($stkAsked) { '（他点名要的也拦了）' } else { '' })) }
      else {
        $obj = [ordered]@{}
        foreach ($pp in $rate.PSObject.Properties) { $obj[$pp.Name] = @($pp.Value) }
        $obj[$ck] = @($hist) + $nowS
        $obj[$dayKey] = @($dayHist) + $nowS
        if ($stkMood) { $obj[$moodKey] = @($moodHist) + $nowS }
        $nrecent = @($recent) + $(if ($stkMood) { @($stkMood) } else { @() })
        if ($nrecent.Count -gt 3) { $nrecent = $nrecent[($nrecent.Count - 3)..($nrecent.Count - 1)] }
        $obj[$recentKey] = @($nrecent)
        [IO.File]::WriteAllText($rateP, ($obj | ConvertTo-Json -Depth 5 -Compress), (New-Object System.Text.UTF8Encoding($false)))
      }
    } catch { }
    $sendRes = ''
    if (-not $stkSkip) {
      try {
        $qs = Join-Path 'D:\dsh-pet-tools' 'qq-send.ps1'
        $sendRes = ((& powershell -NoProfile -ExecutionPolicy Bypass -File $qs -Kind sticker -Query $stkQ -ChatKey $ck 2>$null) -join '')
      } catch { $sendRes = '' }
    } else {
      $sendRes = '{"sent":false,"reason":"' + $stkWhy + '，用文字接一句"}'
    }
    $okSend = $false; $mid = ''; $why = 'unknown'
    try {
      $j = $sendRes | ConvertFrom-Json
      $okSend = [bool]$j.sent
      if ($j.msgid) { $mid = [string]$j.msgid }
      if ($j.reason) { $why = [string]$j.reason }
    } catch { }
    if ($okSend) {
      $result = ('（已经发出去了，msgid=' + $mid + '。表情包是顺手丢过去的，不用跟他汇报，也别提"发你了"；接着把原来那句话说下去。）')
      try { [IO.File]::WriteAllText((Join-Path 'D:\dsh-pet-tools' 'state\last-sticker-sent.json'), ('{"ts":' + [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + ',"msgid":"' + $mid + '"}'), (New-Object System.Text.UTF8Encoding($false))) } catch { }

    } else {
      $result = ('（这次没发出去：' + $why + '。不许说已经发了；可以说"我这儿有张想发你"，或者干脆不提图。）')
    }
  } elseif ($name -eq 'disk_report') {
    Say '工具: 磁盘报告'
    $topN = 10
    try { $a0 = $tc.function.arguments | ConvertFrom-Json; if ($a0.top) { $topN = [int]$a0.top } } catch { }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('【各盘空间】')
    Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Used -ne $null } | ForEach-Object {
      [void]$sb.AppendLine('  ' + $_.Name + ': 已用 ' + [math]::Round($_.Used/1GB,1) + 'G / 可用 ' + [math]::Round($_.Free/1GB,1) + 'G')
    }
    [void]$sb.AppendLine('【用户目录最大的文件夹】')
    Get-ChildItem $env:USERPROFILE -Directory -ErrorAction SilentlyContinue | ForEach-Object {
      $sz = (Get-ChildItem $_.FullName -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
      if ($sz -gt 0) { [pscustomobject]@{ P = $_.FullName; GB = [math]::Round($sz/1GB,2) } }
    } | Sort-Object GB -Descending | Select-Object -First $topN | ForEach-Object {
      [void]$sb.AppendLine('  ' + $_.GB + ' GB  ' + $_.P)
    }
    [void]$sb.AppendLine('【最大的文件】')
    Get-ChildItem $env:USERPROFILE -Recurse -File -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First $topN | ForEach-Object {
      [void]$sb.AppendLine('  ' + [math]::Round($_.Length/1MB,1) + ' MB  ' + $_.FullName)
    }
    $result = $sb.ToString()
  } elseif ($name -eq 'download_file') {
    Say '工具: 下载'
    $au = $null
    try { $au = $tc.function.arguments | ConvertFrom-Json } catch { }
    $url = ''
    if ($au -and $au.url) { $url = [string]$au.url }
    if (-not $url) { $result = '（要给我 url）' }
    else {
      $dir = 'D:\dsh-pet-tools\downloads'
      if ($au -and $au.dir) { $want = [string]$au.dir; if ($want -match '(?i)^<PROJECT_DIR>\\downloads|^$env:USERPROFILE\\Downloads') { $dir = $want } }
      try { New-Item -ItemType Directory -Force -Path $dir | Out-Null } catch { }
      $nm = ''
      if ($au -and $au.name) { $nm = [string]$au.name }
      if (-not $nm) { try { $nm = [System.IO.Path]::GetFileName(([Uri]$url).AbsolutePath) } catch { } }
      if (-not $nm) { $nm = 'download.bin' }
      $nm = ($nm -replace '[^\w\.\-\u4e00-\u9fa5]', '_')
      $out = Join-Path $dir $nm
      $ok = $false
      $curlExe = Join-Path $env:SystemRoot 'System32\curl.exe'
      if (Test-Path $curlExe) {
        try { & $curlExe -L --fail --silent --show-error --max-time 180 -o $out $url 2>&1 | Out-Null } catch { }
        if ((Test-Path $out) -and ((Get-Item $out).Length -gt 0)) { $ok = $true }
      }
      if (-not $ok) {
        try { Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop; if ((Test-Path $out) -and ((Get-Item $out).Length -gt 0)) { $ok = $true } } catch { }
      }
      if ($ok) {
        $fi = Get-Item $out
        $sha = ''
        try { $sha = (Get-FileHash $out -Algorithm SHA256).Hash } catch { }
        $result = ('已下载：' + $fi.FullName + ' | ' + $fi.Length + ' 字节（' + [math]::Round($fi.Length/1KB,1) + ' KB）| sha256 ' + $sha + ' | 要看内容用 list_archive')
      } else {
        $result = ('（没下成：' + $url + ' 拉不下来——网络/代理不通，或者链接失效。别跟他说"下好了"。）')
      }
    }
  } elseif ($name -eq 'list_archive') {
    Say '工具: 看压缩包'
    $ap = $null
    try { $ap = $tc.function.arguments | ConvertFrom-Json } catch { }
    $path = ''
    if ($ap -and $ap.path) { $path = [string]$ap.path }
    $mx = 40
    if ($ap -and $ap.max) { try { $mx = [int]$ap.max } catch { } }
    if (-not $path -or -not (Test-Path $path)) { $result = ('（没这个文件：' + $path + '）') }
    elseif ($path -match '(?i)\.(zip|docx|xlsx|pptx)$') {
      $py = 'D:\Python315\python.exe'
      $code = 'import sys,zipfile;z=zipfile.ZipFile(sys.argv[1]);n=z.namelist();print("TOTAL:"+str(len(n)));print("\n".join(n[:int(sys.argv[2])]))'
      $tmpPy = Join-Path $env:TEMP 'jn_ziplist.py'
      [System.IO.File]::WriteAllText($tmpPy, $code, (New-Object System.Text.UTF8Encoding($false)))
      $lines = @(& $py $tmpPy $path $mx 2>&1 | ForEach-Object { [string]$_ })
      if ($lines.Count -eq 0) { $result = '（没读出条目）' }
      else { $result = ('压缩包 ' + $path + '：' + ($lines -join [Environment]::NewLine)) }
    }
    else {
      $all = @(& tar -tzf $path 2>&1 | ForEach-Object { [string]$_ })
      if ($all.Count -eq 0) { $result = '（没读出条目，可能不是 tar 系压缩包）' }
      else {
        $head = $all | Select-Object -First $mx
        $result = ('压缩包 ' + $path + '：条目 ' + $all.Count + ' 个。前 ' + $mx + ' 条：' + [Environment]::NewLine + ($head -join [Environment]::NewLine))
      }
    }

  } elseif ($name -eq 'find_junk') {
    Say '工具: 扫描可清理项'
    $rows = @()
    foreach ($dir in @($env:TEMP, (Join-Path $env:WINDIR 'Temp'), (Join-Path $env:LOCALAPPDATA 'Temp'))) {
      if ($dir -and (Test-Path $dir)) {
        $sz = (Get-ChildItem $dir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        $rows += [pscustomobject]@{ 类型 = '临时文件'; 大小MB = [math]::Round($sz/1MB,1); 路径 = $dir }
      }
    }
    $dl = Join-Path $env:USERPROFILE 'Downloads'
    if (Test-Path $dl) {
      Get-ChildItem $dl -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 104857600 } | ForEach-Object {
        $rows += [pscustomobject]@{ 类型 = '下载大文件'; 大小MB = [math]::Round($_.Length/1MB,1); 路径 = $_.FullName }
      }
    }
    $rb = Get-ChildItem 'C:\$Recycle.Bin' -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum
    $rows += [pscustomobject]@{ 类型 = '回收站'; 大小MB = [math]::Round($rb.Sum/1MB,1); 路径 = 'C:\$Recycle.Bin' }
    $result = ($rows | Sort-Object 大小MB -Descending | Format-Table -AutoSize | Out-String)
    if (-not $result.Trim()) { $result = '（没扫到明显可清理的东西）' }
  } elseif ($name -eq 'clean_junk') {
    Say '工具: 清理'
    $paths = @()
    try { $a1 = $tc.function.arguments | ConvertFrom-Json; $paths = @($a1.paths) } catch { }
    if ($paths.Count -eq 0) { $result = '（没有给路径）' }
    else {
      Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue
      $done = @(); $skip = @()
      foreach ($pp in $paths) {
        if (-not $pp) { continue }
        try { $full = [System.IO.Path]::GetFullPath([string]$pp) } catch { $skip += ($pp + ' 路径非法'); continue }
        $blocked = $false
        foreach ($b in @($env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)})) {
          if ($b -and $full.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)) { $blocked = $true }
        }
        if ($full -match '^[A-Za-z]:\\?$') { $blocked = $true }
        if ($blocked) { $skip += ($full + ' 系统目录，拒绝'); continue }
        if (-not (Test-Path $full)) { $skip += ($full + ' 不存在'); continue }
        try {
          if ((Get-Item $full).PSIsContainer) {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($full, 'OnlyErrorDialogs', 'SendToRecycleBin')
          } else {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($full, 'OnlyErrorDialogs', 'SendToRecycleBin')
          }
          $done += $full
        } catch { $skip += ($full + ' 失败') }
      }
      $result = ('已放进回收站: ' + ($done -join '; ')) + [Environment]::NewLine + ('跳过: ' + ($skip -join '; '))
    }
  } elseif ($name -eq 'list_groups') {
    Say '工具: 查群列表'
    try {
      $qc2 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $req2 = [System.Net.WebRequest]::Create('http://' + $qc2.host + ':' + $qc2.port + '/get_group_list')
      $req2.Proxy = $null; $req2.Method = 'POST'; $req2.ContentType = 'application/json; charset=utf-8'
      $req2.Headers.Add('Authorization', 'Bearer ' + $qc2.token)
      $b2 = [System.Text.Encoding]::UTF8.GetBytes('{}')
      $req2.ContentLength = $b2.Length
      $s2 = $req2.GetRequestStream(); $s2.Write($b2,0,$b2.Length); $s2.Close()
      $r2 = $req2.GetResponse()
      $sr2 = New-Object System.IO.StreamReader($r2.GetResponseStream(), [System.Text.Encoding]::UTF8)
      $j2 = $sr2.ReadToEnd(); $sr2.Close(); $r2.Close()
      $groups = @((($j2 | ConvertFrom-Json).data))
      $sb2 = New-Object System.Text.StringBuilder
      foreach ($gr in $groups) { [void]$sb2.AppendLine(('群 ' + $gr.group_id + '  ' + $gr.group_name)) }
      $result = $sb2.ToString()
      if (-not $result) { $result = '（没找到群）' }
    } catch { $result = '查群失败: ' + $_.Exception.Message }
  } elseif ($name -eq 'group_free') {
    Say '工具: 群自由发言'
    $mins = 10; $grp = ''; $off = $false; $ch = -1
    try {
      $a5 = $tc.function.arguments | ConvertFrom-Json
      if ($a5.minutes) { $mins = [int]$a5.minutes }
      $grp = [string]$a5.group
      $off = [bool]$a5.off
      if ($null -ne $a5.chance) { $ch = [int]$a5.chance }
    } catch { }
    $fp = Join-Path $toolDir 'group-free.json'
    if ($off) {
      Remove-Item $fp -Force -ErrorAction SilentlyContinue
      $result = '已关闭群自由发言'
    } else {
      $until = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + $mins * 60000
      $payloadObj = @{ until = $until; group = $grp }
      if ($ch -ge 0) { $payloadObj.chance = [math]::Max(0, [math]::Min(100, $ch)) }
      [System.IO.File]::WriteAllText($fp, (ConvertTo-Json -InputObject $payloadObj -Compress), (New-Object System.Text.UTF8Encoding($false)))
      $tail = if ($ch -ge 0) { '，搭话概率 ' + [math]::Max(0, [math]::Min(100, $ch)) + '%' } else { '' }
      $result = ('接下来 ' + $mins + ' 分钟' + $(if ($grp) { '在群 ' + $grp } else { '在所有群' }) + '可以自由搭话' + $tail)
    }
  } elseif ($name -eq 'post_qzone') {
    Say '工具: 发说说'
    try { $ct = [string](($tc.function.arguments | ConvertFrom-Json).content) } catch { }
    # 2026-10-25 图图澄清：发说说**不用先问他**（她自己想发就发，他让她发也发）。
    # 只有"评论/回复别人的说说"才需要他同意（在下面 qzone 分支里把关）。
    # 这里只拦两件事：不是图图本人触发的（外人不能借她的号发），以及 10 分钟内重复内容。
    $lastP = Join-Path $toolDir 'qzone-last-post.json'
    $lastHash = ''; $lastTs = 0; $recentPost = @()
    if (Test-Path $lastP) {
      try {
        $lo = [System.IO.File]::ReadAllText($lastP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $lastHash = [string]$lo.hash; $lastTs = [long]$lo.ts
        $recentPost = @($lo.recent)
      } catch { }
    }
    $ctHash = ''
    if ($ct) {
      $md5 = [System.Security.Cryptography.MD5]::Create()
      $ctHash = ([System.BitConverter]::ToString($md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($ct))) -replace '-', '').ToLower()
    }
    $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    if (-not $ct) { $result = '（没有内容）' }
    elseif ([string]$Owner -ne '1') {
      $result = '（这个只有图图能让我做，别人的话不算。）'
      Say '拦下：外人想让她发说说'
    }
    elseif ($lastTs -gt 0 -and (($nowMs - $lastTs) -lt 120000)) {
      # 她发说说会改写内容，靠"同内容哈希"防不住连发；短窗口内一律不连发第二条
      $result = '（刚发过一条，缓一缓；过两分钟再发。）'
      Say '拦下：120 秒内连发说说'
    }
    elseif ($ctHash -and (@(@($recentPost) | Where-Object { $_ -and ([string]$_.h -eq $ctHash) -and (($nowMs - [long]$_.ts) -lt 600000) }).Count -gt 0 -or ($lastHash -eq $ctHash -and (($nowMs - $lastTs) -lt 600000)))) {
      $result = '（这条刚发过了，别重复发。已经发出去了。）'
      Say '拦下：10 分钟内重复内容'
    }
    else {
      try {
        $qc = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $body = @{ content = $ct } | ConvertTo-Json -Compress
        $req = [System.Net.WebRequest]::Create('http://' + $qc.host + ':' + $qc.port + '/send_qzone_msg')
        $req.Proxy = $null; $req.Method = 'POST'; $req.ContentType = 'application/json; charset=utf-8'
        $req.Headers.Add('Authorization', 'Bearer ' + $qc.token)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $req.ContentLength = $bytes.Length
        $s = $req.GetRequestStream(); $s.Write($bytes,0,$bytes.Length); $s.Close()
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $json = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
        # 真的看结果：retcode/status 都 ok 才算发出去（以前直接当成功，导致她以为失败又发一遍）
        $okPost = $false; $why = ''; $postTid = ''
        try {
          $jo = $json | ConvertFrom-Json
          if ([string]$jo.status -eq 'ok' -and [int]$jo.retcode -eq 0) {
            $okPost = $true
            # 2026-10-27：记下 tid（NapCat 的 send_qzone_msg 返回 data.tid）。以后要核实/删除这条说说，只有 tid 靠得住。
            try { $postTid = [string]$jo.data.tid } catch { }
          }
          else { $why = [string]$jo.wording; if (-not $why) { $why = [string]$jo.message } }
        } catch { $why = '返回看不懂' }
        if ($okPost) {
          try {
            $newRecent = @(@($recentPost) | Where-Object { $_ -and ([string]$_.h) } | Select-Object -Last 9)
            $newRecent = @($newRecent) + @([pscustomobject]@{ h = $ctHash; ts = $nowMs })
            $lastObj = @{ hash = $ctHash; ts = $nowMs; text = $ct; tid = $postTid; recent = @($newRecent) } | ConvertTo-Json -Depth 6 -Compress
            [System.IO.File]::WriteAllText($lastP, $lastObj, (New-Object System.Text.UTF8Encoding($false)))
          } catch { }
          $result = '（说说已经发出去了。只说一句"发好了"就行，别念返回内容，也别再发第二遍。）'
          Say ('工具: 发说说成功 tid=' + $postTid)
        } else {
          $result = ('（说说没发出去：' + $why + '。别自己重试第二遍，先告诉图图。）')
        }
      } catch { $result = ('（说说没发出去：' + $_.Exception.Message + '。别重试第二遍，先告诉图图。）') }
    }
  } elseif ($name -eq 'set_avatar') {
    Say '工具: 换头像'
    $avPath = ''
    try { $avPath = [string](($tc.function.arguments | ConvertFrom-Json).file) } catch { }
    if (-not $avPath) { $avPath = Join-Path $toolDir 'avatar.png' }
    if (-not (Test-Path $avPath)) { $result = ('（找不到图片：' + $avPath + '）') }
    else {
      try {
        $avCfg = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $avBody = @{ file = $avPath } | ConvertTo-Json -Compress
        $avUin = [string]$avCfg.selfId
        $avHash = {
          param($u)
          try {
            $tmp = Join-Path $env:TEMP ('av_' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.png')
            Invoke-WebRequest ('http://qlogo3.store.qq.com/qzone/' + $u + '/' + $u + '/100?' + (Get-Random)) -OutFile $tmp -UseBasicParsing -TimeoutSec 12
            $h2 = (Get-FileHash $tmp -Algorithm MD5).Hash
            Remove-Item $tmp -Force -ErrorAction SilentlyContinue
            return $h2
          } catch { return '' }
        }
        $beforeHash = & $avHash $avUin
        $avRes = Invoke-RestMethod ('http://' + $avCfg.host + ':' + $avCfg.port + '/set_qq_avatar') -Method POST -Headers @{ Authorization = 'Bearer ' + $avCfg.token } -ContentType 'application/json' -Body ([System.Text.Encoding]::UTF8.GetBytes($avBody)) -TimeoutSec 30
        Start-Sleep -Seconds 4
        $afterHash = & $avHash $avUin
        if ($afterHash -and $beforeHash -and ($afterHash -ne $beforeHash)) {
          $result = '头像换好了。'
        } elseif (-not $afterHash -or -not $beforeHash) {
          $result = '（头像接口回了 ok，但我没法确认到底换没换。图图找你要的图时你该顺手看一眼。）'
        } else {
          $result = '（换了但没好：服务端头像没变。可能图片太大或格式不支持，换个 jpg 再试。）'
        }
      } catch { $result = '换头像失败: ' + $_.Exception.Message }
    }
    try {
      $avLogP = Join-Path $toolDir 'state\avatar-log.jsonl'
      $avLog = @{ ts = (Get-Date).ToString('yyyy-MM-dd HH:mm'); result = [string]$result } | ConvertTo-Json -Compress
      [System.IO.File]::AppendAllText($avLogP, $avLog + "`n", [System.Text.UTF8Encoding]::new($false))
    } catch { }
  } elseif ($name -eq 'qzone') {
    Say '工具: QQ空间'
    $qa = $null
    try { $qa = $tc.function.arguments | ConvertFrom-Json } catch { }
    $qact = if ($qa -and $qa.action) { [string]$qa.action } else { 'read' }
    if ($qact -match '^(draft|草稿|存草稿|写草稿)') { $qact = 'draft' }
    if ($qact -match '^(draftlist|草稿列表|看草稿)') { $qact = 'draftlist' }
    # 模型偶尔给非数字 index，[int] 直接转会抛异常把整轮打断 → 用 TryParse 兜住
    $qidx = 1
    $qIdxBad = $false
    if ($qa -and ($null -ne $qa.index)) {
      $tmpQ = 0
      if ([int]::TryParse([string]$qa.index, [ref]$tmpQ)) { $qidx = [math]::Max(1, $tmpQ) } else { $qIdxBad = $true }
    }
    $qtext = if ($qa -and $qa.text) { [string]$qa.text } else { '' }
    $quin = if ($qa -and $qa.uin) { [string]$qa.uin } else { '' }
    $qmatch = if ($qa -and $qa.match) { [string]$qa.match } else { '' }
    $qarg = @{ action = $qact; index = $qidx }
    if ($qtext) { $qarg.text = $qtext }
    if ($quin) { $qarg.uin = $quin }
    if ($qmatch) { $qarg.match = $qmatch }
    # person 不给 uin 的话，qzone.py 一定失败 → 直接让她先问清楚
    $qNoUin = (($qact -eq 'person') -and (-not $quin))

    # ---- 写操作确认门（2026-10-24 修：以前只拦 comment，delcomment/unlike 没门，否定句还能绕过）----
    $qIsOwner = ([string]$Owner -eq '1')
    $qConsent = (Test-ConsentText $Text $Owner)
    $qWrite = @('comment', 'unlike', 'delcomment')
    $qIdxGiven = ($qa -and ($null -ne $qa.index))
    $qAllowed = @('read', 'mine', 'feed', 'list', 'person', 'like', 'comment', 'unlike', 'delcomment', 'draft', 'draftlist')
    # 2026-11-07 图图选 A：评论保持草稿制——先把草稿存下来给他过目，不真发
    if ($qact -eq 'draft') {
      $draftP = Join-Path $toolDir 'state\qzone-drafts.json'
      $arr = @()
      if (Test-Path $draftP) {
        try {
          $rawD = @(Get-Content $draftP -Raw -Encoding UTF8 | ConvertFrom-Json)
          $flatD = @()
          foreach ($x in $rawD) { if ($x -is [array]) { $flatD += $x } else { $flatD += $x } }
          $arr = @($flatD)
        } catch { $arr = @() }
      }
      $arr = @($arr | Where-Object { $_ -and $_.text })
      if (-not $qIdxGiven) {
        $result = '（要哪条动态？给我个序号（1、2、3…），我才知道给哪条写。）'
        Say '拦下：草稿没给序号'
      } elseif ([string]::IsNullOrWhiteSpace($qtext)) {
        $result = '（评论正文是空的，先想好要说什么。）'
      } else {
        $n = $arr.Count + 1
        $arr += [pscustomobject]@{ i = $n; index = $qidx; text = $qtext; ts = (Get-Date -Format 'MM-dd HH:mm') }
        $dj = (ConvertTo-Json -InputObject @($arr) -Depth 5)
        [IO.File]::WriteAllText($draftP, $dj, (New-Object System.Text.UTF8Encoding($false)))
        $result = ('（草稿已存好：第 ' + $n + ' 条，给第 ' + $qidx + ' 条动态：「' + $qtext + '」。这轮确实存进去了，可以告诉他；还没发出去，等他说「发第 ' + $n + ' 条」）')
        Say ('草稿：第 ' + $n + ' 条 → #' + $qidx + ' ' + $qtext)
        $script:draftSavedTurn = $true
      }
    } elseif ($qact -eq 'draftlist') {
      $draftP = Join-Path $toolDir 'state\qzone-drafts.json'
      if (-not (Test-Path $draftP)) { $result = '（还没有草稿）' }
      else {
        $arr = @(Get-Content $draftP -Raw -Encoding UTF8 | ConvertFrom-Json)
        if ($arr.Count -eq 0) { $result = '（还没有草稿）' }
        else { $result = ('草稿共 ' + $arr.Count + ' 条：' + "`r`n" + (($arr | ForEach-Object { '第' + $_.i + '条 → #' + $_.index + '「' + $_.text + '」(' + $_.ts + ')' }) -join "`r`n")) }
      }
    }
    if ($qact -eq 'draft' -or $qact -eq 'draftlist') { }
    if ($qNoUin) {
      $result = '（要看谁的空间？给我他的 QQ 号，才能打开他那页。）'
      Say '拦下：person 没给 uin'
    } elseif ($qAllowed -notcontains $qact) {
      if ($script:draftSavedTurn) { $result = '（草稿已经存好了，不用再调别的 action；直接告诉图图草稿内容、等他说发第几条。）' }
      elseif (([string]$env:YUTU_DRAFT_WANTED -eq '1') -and $qtext -and $qIdxGiven) {
        # 他说要草稿、她写错 action 名 → 直接当 draft 存进去，别让她来回试
        $draftP2 = Join-Path $toolDir 'state\qzone-drafts.json'
        $arr2 = @()
        if (Test-Path $draftP2) { try { $arr2 = @(Get-Content $draftP2 -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $arr2 = @() } }
        $arr2 = @($arr2 | Where-Object { $_ -and $_.text })
        $n2 = $arr2.Count + 1
        $arr2 += [pscustomobject]@{ i = $n2; index = $qidx; text = $qtext; ts = (Get-Date -Format 'MM-dd HH:mm') }
        [IO.File]::WriteAllText($draftP2, (ConvertTo-Json -InputObject @($arr2) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
        $result = ('（草稿已存好：第 ' + $n2 + ' 条，给第 ' + $qidx + ' 条动态：「' + $qtext + '」。等他点头再发。）')
        $script:draftSavedTurn = $true
        Say ('未知动作按草稿处理 → 第 ' + $n2 + ' 条')
      }
      else { $result = ('（空间工具没有这个动作：' + $qact + '）') }
      Say '拦下：未知空间动作'
    } elseif (($qWrite -contains $qact) -and (-not $qIsOwner)) {
      $result = '（这个只有图图能让我做，别人的话不算。）'
      Say '拦下：外人想操作她的空间'
    } elseif (($qWrite -contains $qact) -and (-not $qIdxGiven)) {
      $result = '（要动第几条？给我个序号（1、2、3…），我才知道是哪条。）'
      Say '拦下：写操作没给序号'
    } elseif (($qWrite -contains $qact) -and -not $qConsent) {
      $result = '（先别动：评论、回复、删评论、取消赞之前要先问图图，等他明确说「可以回/发吧」才做。）'
      Say ('拦下：没经过图图同意，不做 ' + $qact)
    } elseif (($qWrite -contains $qact) -and $qIdxBad) {
      $result = '（你说的"第几条"不是数字，我没动手。请说第 1、2、3… 条。）'
      Say '拦下：index 不是数字'
    } else {
      $qjson = Join-Path $toolDir ('qzone-arg-' + [guid]::NewGuid().ToString('N').Substring(0,6) + '.json')
      [System.IO.File]::WriteAllText($qjson, ($qarg | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
      $qSkip = $false
      try {
        $qbzP = Join-Path $toolDir 'qzone-browser.ps1'
        if (Test-Path $qbzP) {
          $qReady = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $qbzP -Ensure 2>&1 | Out-String)
          if ($qReady -match '可能要重新扫码|没起来') { $result = '（QQ 空间浏览器没起来，可能要重新扫一次码）'; $qSkip = $true }
        }
        if (-not $qSkip) {
          $qraw = (& 'D:\Python315\python.exe' (Join-Path $toolDir 'qzone.py') '--file' $qjson 2>&1 | Out-String).Trim()
          $qobj = $null
          try { $qobj = $qraw | ConvertFrom-Json } catch { }
          if (-not $qobj) { $result = ('空间操作失败: ' + $qraw) }
          elseif (-not $qobj.ok) { $result = ('空间操作没成: ' + [string]$qobj.error) }
          elseif ($qact -eq 'list') {
            $its = @($qobj.items)
            if ($its.Count -eq 0) { $result = '（这会儿空间里没读到动态）' }
            else {
              $ls = @()
              foreach ($it in $its) {
                $tag2 = if ($it.is_ad) { '（广告，别理）' } elseif ($it.is_self) { '（你自己发的）' } else { '' }
                $mark2 = if ($it.liked) { ' [已赞]' } else { '' }
                $ls += ('#' + [string]$it.index + ' 【' + [string]$it.author + '】' + [string]$it.time + ' ' + [string]$it.text + $tag2 + $mark2)
              }
              $result = ('空间动态共 ' + $its.Count + ' 条：' + "`r`n" + ($ls -join "`r`n"))
              if ([string]$env:YUTU_DRAFT_WANTED -eq '1') { $result += ("`r`n（先别回话：马上再调 qzone，action=draft，index 填你要评的那条序号，text 填你写的那句，把草稿存下来。）") }
            }
          }
          elseif (@('read', 'mine', 'feed') -contains $qact) {
            $result = [string]$qobj.text
            if (-not $result) { $result = '（这会儿空间里没读到动态）' }
            if ([string]$env:YUTU_DRAFT_WANTED -eq '1') { $result += ("`r`n（先别回话：马上再调 qzone，action=draft，index 填你要评的那条序号，text 填你写的那句，把草稿存下来。）") }
          }
          elseif ($qact -eq 'comment') {
            if ($qobj.appeared) { $result = '（评论已经发出去了，不用在话里提）' }
            else { $result = '评论好像没发出去（没在页面上看到）。' }
          }
          elseif ($qact -eq 'like') { if ($qobj.liked) { $result = '赞了。' } else { $result = '这条已经赞过，刚才取消了。' } }
          elseif ($qact -eq 'unlike') {
            if ($qobj.unliked) { $result = '（取消赞做完了）' } else { $result = '（取消赞好像没成，页面上没确认到）' }
          }
          elseif ($qact -eq 'delcomment') {
            if ($qobj.gone) { $result = '（评论删掉了，页面上已经看不到）' }
            elseif ($qobj.deleted_text) { $result = '（删了，但页面上还能看到——可能没成功）' }
            else { $result = '（没删成：没找到那条评论）' }
          }
          else { $result = ('空间操作结果: ' + $qraw.Substring(0, [Math]::Min(120, $qraw.Length))) }
        }
      } catch { $result = '空间操作出错: ' + $_.Exception.Message }
      finally { Remove-Item $qjson -Force -ErrorAction SilentlyContinue }
    }
  }
