# tools-b.ps1 -- 工具执行体（后半：记忆/文件/提醒/屏幕/网络/界面/命令）
# 由 pet-brain.ps1 点选加载；$name / $tc / $result / $toolDir 等由调用方提供

  if ($name -eq 'job') {
    Say '工具: 后台任务'
    $jact = 'list'; $jtext = ''; $jid = ''
    try {
      $aj = $tc.function.arguments | ConvertFrom-Json
      if ($aj.action) { $jact = [string]$aj.action }
      if ($aj.text) { $jtext = [string]$aj.text }
      if ($aj.id) { $jid = [string]$aj.id }
    } catch { }
    # 2026-10-30 内核 v2 阶段1：走 store.ps1（job-runner 也会写这个文件，必须加锁 + 原子写）
    if (-not (Get-Command Read-StateList -ErrorAction SilentlyContinue)) { . (Join-Path $toolDir 'store.ps1') }
# 2026-12-07 第 1 步：卡片只走 fact-card.ps1 这一个写入口
if (-not (Get-Command Add-CardLine -ErrorAction SilentlyContinue)) { $__fcP = Join-Path $toolDir 'fact-card.ps1'; if (Test-Path $__fcP) { try { . $__fcP } catch { } } }
    $jlist = @(Read-StateList -Root $toolDir -Name 'jobs.json')
    function Save-Jobs($arr) { Save-StateList -Root $toolDir -Name 'jobs.json' -Items @($arr) }
    if ($jact -eq 'add') {
      if (-not $jtext.Trim()) { $result = '（要排什么活？）' }
      else {
        $newId = 'j' + (Get-Date -Format 'MMddHHmmss') + '-' + (Get-Random -Minimum 100 -Maximum 999)
        $jlist = @($jlist) + @([pscustomobject]@{
          id = $newId; text = $jtext.Trim(); status = 'pending'
          created = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); started = ''; finished = ''; note = ''
        })
        Save-Jobs $jlist
        try {
          Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'job-runner.ps1')) -WindowStyle Hidden
        } catch { }
        $result = ('好，我排上了（编号 ' + $newId + '）。这活我自己慢慢做，做完把结果发给你，不用你管。')
      }
    } elseif ($jact -eq 'cancel') {
      $hit = @($jlist | Where-Object { $_.id -eq $jid -or $_.text -eq $jtext })
      if (-not $hit) { $result = '（没找到这条活）' }
      else {
        foreach ($hj in $jlist) { if ($hit.id -contains $hj.id) { $hj.status = 'canceled' } }
        Save-Jobs $jlist
        $result = '（撤了）'
      }
    } else {
      $open = @($jlist | Where-Object { $_.status -eq 'pending' -or $_.status -eq 'running' })
      if ($open.Count -eq 0) { $result = '（后台没有排队的活）' }
      else {
        $result = '后台这些还在干：' + (($open | ForEach-Object { [string]$_.text + '（' + [string]$_.status + '）' }) -join '；')
      }
    }
  } elseif ($name -eq 'empty_recycle_bin') {
    Say '工具: 倒垃圾桶'
    $confirm2 = $true
    try { $a15 = $tc.function.arguments | ConvertFrom-Json; if ($null -ne $a15.confirm) { $confirm2 = [bool]$a15.confirm } } catch { }
    if (-not $confirm2) { $result = '（没确认，先没倒）' }
    else {
      $before2 = 0
      try {
        $sh2 = New-Object -ComObject Shell.Application
        $before2 = @($sh2.Namespace(10).Items()).Count
      } catch { }
      try {
        Clear-RecycleBin -Force -ErrorAction Stop
      } catch {
        try { Clear-RecycleBin -DriveLetter ($env:SystemDrive.TrimEnd(':')) -Force -ErrorAction Stop } catch { }
      }
      Start-Sleep -Milliseconds 500
      $after2 = 0
      try {
        $sh3 = New-Object -ComObject Shell.Application
        $after2 = @($sh3.Namespace(10).Items()).Count
      } catch { }
      if ($after2 -lt $before2) { $result = ('倒干净了，从 ' + $before2 + ' 项清到 ' + $after2 + ' 项') }
      elseif ($before2 -eq 0) { $result = '回收站本来就是空的' }
      else { $result = ('没倒掉，还剩 ' + $after2 + ' 项，可能有文件被占用') }
    }  } elseif ($name -eq 'propose_tool') {
    Say '工具: 提新工具想法'
    $pn = ''; $pw = ''
    try { $a14 = $tc.function.arguments | ConvertFrom-Json; $pn = [string]$a14.name; $pw = [string]$a14.why } catch { }
    $ppPath = Join-Path $toolDir 'tool-proposals.md'
    $line = '- ' + (Get-Date -Format 'MM-dd HH:mm') + ' 想要：' + $pn.Trim() + $(if ($pw.Trim()) { ' ｜原因：' + $pw.Trim() } else { '' })
    [System.IO.File]::AppendAllText($ppPath, $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    $result = '（想法记下了，等图图给你做。跟他说一声吧）'  } elseif ($name -eq 'todo_add' -or $name -eq 'todo_list' -or $name -eq 'todo_done') {
    Say ('工具: ' + $name)
    $tp = Join-Path $toolDir 'todos.json'
    $tlist = @()
    if (Test-Path $tp) {
      try {
        $traw = [System.IO.File]::ReadAllText($tp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $tlist = @($traw | Where-Object { $_ -and $_.id })
      } catch { $tlist = @() }
    }
    if ($name -eq 'todo_add') {
      $tx = ''; $mins = 0
      try { $a12 = $tc.function.arguments | ConvertFrom-Json; $tx = [string]$a12.text; if ($null -ne $a12.minutes) { $mins = [int]$a12.minutes } } catch { }
      if (-not $tx.Trim()) { $result = '（要记什么？）' }
      else {
        $id = 'T' + (Get-Date -Format 'HHmmss')
        $due = if ($mins -gt 0) { [DateTimeOffset]::Now.AddMinutes($mins).ToUnixTimeMilliseconds() } else { 0 }
        $tlist = @($tlist) + @(@{ id = $id; text = $tx.Trim(); due = $due; done = $false; created = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() })
        [System.IO.File]::WriteAllText($tp, (ConvertTo-Json -InputObject @($tlist) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
        $when = if ($mins -gt 0) { ('，' + $mins + ' 分钟后提醒你') } else { '' }
        $result = ('记下了：' + $tx.Trim() + $when + '（编号 ' + $id + '）')
      }
    } elseif ($name -eq 'todo_list') {
      $open = @($tlist | Where-Object { -not $_.done })
      if ($open.Count -eq 0) { $result = '（清单是空的，不用在话里提）' }
      else { $result = '还有这些没做完：' + (($open | ForEach-Object { [string]$_.id + ' ' + [string]$_.text }) -join '；') }
    } else {
      $tid = ''
      try { $a13 = $tc.function.arguments | ConvertFrom-Json; $tid = [string]$a13.id } catch { }
      $hit = $null
      if ($tid) { $hit = @($tlist | Where-Object { [string]$_.id -eq $tid })[0] }
      if (-not $hit) { $hit = @($tlist | Where-Object { -not $_.done })[-1] }
      if (-not $hit) { $result = '（没有这件待办）' }
      else {
        $hit.done = $true
        [System.IO.File]::WriteAllText($tp, (ConvertTo-Json -InputObject @($tlist) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
        $result = ('做完了：' + [string]$hit.text)
      }
    }  } elseif ($name -eq 'memo') {
    Say '工具: 备忘'
    $memoP2 = Join-Path $toolDir 'REMINDERS.md'
    $ma = ''; $mt = ''; $mat = ''; $mid = ''
    try { $a15 = $tc.function.arguments | ConvertFrom-Json; $ma = [string]$a15.action; $mt = [string]$a15.text; $mat = [string]$a15.at; $mid = [string]$a15.id } catch { }
    if ($ma -ne 'add' -and ([string]$ChatKey -match '^g[0-9]+')) { $result = '（备忘是我自己记的，不在群里念）'; return }
    $mlines = @()
    if (Test-Path $memoP2) { try { $mlines = @([System.IO.File]::ReadAllLines($memoP2, [System.Text.Encoding]::UTF8)) } catch { $mlines = @() } }
    if ($ma -eq 'add') {
      if (-not $mt.Trim()) { $result = '（要记什么？）' }
      else {
        # 2026-11-11 串话修复：备忘是全局的，写入时标上是谁提的（她读备忘时能分清归属）
        $memoWho = ''
        if ([string]$ChatKey -eq 'private') { $memoWho = '图图' }
        elseif ([string]$ChatKey -match '^private-(\d+)$') {
          $mq = $Matches[1]; $memoWho = 'QQ' + $mq
          try {
            $relP = Join-Path $toolDir 'relations.json'
            if (Test-Path $relP) {
              $relAll = [System.IO.File]::ReadAllText($relP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
              $row = @($relAll.PSObject.Properties | Where-Object { $_.Name -eq $mq }) | Select-Object -First 1
              if ($row -and $row.Value.name) { $memoWho = [string]$row.Value.name }
            }
          } catch { }
        }
        elseif ([string]$ChatKey -match '^g(\d+)$') { $memoWho = '群' + $Matches[1] }
        $memoTag = ''
        if ($memoWho) { $memoTag = '【' + $memoWho + '】' }
        $mlines = @($mlines) + @(('- [ ] ' + (Get-Date -Format 'yyyy-MM-dd') + ' ' + $memoTag + $mt.Trim()))
        [System.IO.File]::WriteAllText($memoP2, (($mlines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        $extra = ''
        if ($mat.Trim()) {
          $ts2 = 0
          try {
            if ($mat.Trim() -match '^\d{1,2}:\d{2}$') {
              $tp2 = [datetime]::Parse((Get-Date -Format 'yyyy-MM-dd') + ' ' + $mat.Trim())
              if ($tp2 -lt (Get-Date)) { $tp2 = $tp2.AddDays(1) }
              $ts2 = ([DateTimeOffset]$tp2).ToUnixTimeMilliseconds()
            } else {
              $ts2 = ([DateTimeOffset][datetime]::Parse($mat.Trim())).ToUnixTimeMilliseconds()
            }
          } catch { $ts2 = 0 }
          if ($ts2 -gt 0) {
            $rp2 = Join-Path $toolDir 'reminders.json'
            $rlist2 = @()
            if (Test-Path $rp2) {
              try {
                $rraw2 = [System.IO.File]::ReadAllText($rp2, [System.Text.Encoding]::UTF8)
                $rj2 = $rraw2 | ConvertFrom-Json
                if ((-not ($rj2 -is [array])) -and $rj2.value) { $rj2 = @($rj2.value) }
                foreach ($x2 in @($rj2)) { if ($x2 -and $x2.text) { $rlist2 += [pscustomobject]@{ text = [string]$x2.text; ts = [long]$x2.ts } } }
              } catch { $rlist2 = @() }
            }
            $rlist2 = @($rlist2) + @([pscustomobject]@{ text = $mt.Trim(); ts = [long]$ts2 })
            $parts2 = @($rlist2 | ForEach-Object { ($_ | ConvertTo-Json -Compress) })
            [System.IO.File]::WriteAllText($rp2, ('[' + ($parts2 -join ',') + ']'), (New-Object System.Text.UTF8Encoding($false)))
            $extra = '，到点会提醒'
          }
        }
        $result = ('记进备忘了：' + $mt.Trim() + $extra)
      }
    } elseif ($ma -eq 'list') {
      $open2 = @($mlines | Where-Object { $_ -match '^\s*-\s*\[\s\]' })
      if ($open2.Count -eq 0) { $result = '（备忘记的事都做完了）' }
      else {
        $n2 = 0
        $result = '备忘里还没做完的：' + (($open2 | ForEach-Object { $n2++; '[' + $n2 + '] ' + ($_ -replace '^\s*-\s*\[\s\]\s*', '') }) -join '；')
      }
    } else {
      # done：按编号（第几条，从 1 数还没做完的）或按文字找
      $sel2 = $mid.Trim()
      if (-not $sel2) { $sel2 = $mat.Trim() }
      $idx2 = 0
      if ($sel2 -match '^\d+$') { $idx2 = [int]$sel2 }
      $openIdx = 0
      $hitLine = -1
      for ($i2 = 0; $i2 -lt $mlines.Count; $i2++) {
        if ($mlines[$i2] -notmatch '^\s*-\s*\[\s\]') { continue }
        $openIdx++
        if ($idx2 -gt 0 -and $openIdx -eq $idx2) { $hitLine = $i2; break }
        if ($idx2 -eq 0 -and $sel2 -and ($mlines[$i2] -like ('*' + $sel2 + '*'))) { $hitLine = $i2; break }
      }
      if ($hitLine -lt 0) { $result = '（备忘里没找到这条，用 memo action=list 看看还有哪些）' }
      else {
        $mlines[$hitLine] = ($mlines[$hitLine] -replace '^\s*-\s*\[\s\]', '- [x]')
        [System.IO.File]::WriteAllText($memoP2, (($mlines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        $result = ('划掉了：' + ($mlines[$hitLine] -replace '^\s*-\s*\[x\]\s*', ''))
      }
    }  } elseif ($name -eq 'mute_group') {
    Say '工具: 群静音'
    $mg2 = ''; $on2 = $true; $all2 = $false
    try { $a11 = $tc.function.arguments | ConvertFrom-Json; $mg2 = [string]$a11.group; if ($null -ne $a11.on) { $on2 = [bool]$a11.on }; if ($null -ne $a11.all) { $all2 = [bool]$a11.all } } catch { }
    $mp = Join-Path $toolDir 'group-mute.json'
    $cur = @{ global = $false; muted = @() }
    if (Test-Path $mp) { try { $oc = [System.IO.File]::ReadAllText($mp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json; $cur.global = [bool]$oc.global; $cur.muted = @($oc.muted) } catch { } }
    $mlist = New-Object System.Collections.ArrayList
    foreach ($mm in $cur.muted) { [void]$mlist.Add([string]$mm) }

    if ($all2 -or -not $mg2.Trim()) {
      $cur.global = $on2
      $result = $(if ($on2) { '所有群都静音了，谁叫都不出声' } else { '全部群恢复说话了' })
    } else {
      # 群名 → 群号
      $gid2 = $mg2.Trim()
      if ($gid2 -notmatch '^\d+$') {
        try {
          $gc2 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'group-cache.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $hit2 = @($gc2.data | Where-Object { $_.group_name -like ('*' + $gid2 + '*') })
          if ($hit2.Count -gt 0) { $gid2 = [string]$hit2[0].group_id }
        } catch { }
      }
      if ($gid2 -notmatch '^\d+$') { $result = '（没找到这个群，给我群号吧）' }
      else {
        if ($on2) { if (-not $mlist.Contains($gid2)) { [void]$mlist.Add($gid2) } }
        else { if ($mlist.Contains($gid2)) { [void]$mlist.Remove($gid2) } }
        $cur.muted = @($mlist)
        $result = ($(if ($on2) { '这个群静音了，我不吭声' } else { '这个群可以说话了' }) + '（群' + $gid2 + '）')
      }
    }
    [System.IO.File]::WriteAllText($mp, (ConvertTo-Json -InputObject @{ global = [bool]$cur.global; muted = @($cur.muted) } -Compress), (New-Object System.Text.UTF8Encoding($false)))  } elseif ($name -eq 'group_request') {
    Say '工具: 群邀请'
    $act2 = ''; $fl2 = ''
    try { $a10 = $tc.function.arguments | ConvertFrom-Json; $act2 = [string]$a10.action; $fl2 = [string]$a10.flag } catch { }
    $rqP3 = Join-Path $toolDir 'pending-requests.json'
    if (-not (Test-Path $rqP3)) { $result = '（现在没有待处理的邀请）' }
    else {
      try {
        $all3 = @([System.IO.File]::ReadAllText($rqP3, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        $grp3 = @($all3 | Where-Object { $_.type -eq 'group' })
        $target3 = if ($fl2) { @($grp3 | Where-Object { [string]$_.flag -eq $fl2 })[0] } elseif ($grp3.Count -gt 0) { $grp3[$grp3.Count - 1] } else { $null }
        if (-not $target3) { $result = '（没有群邀请）' }
        else {
          $approve3 = ($act2 -match 'approve|同意|通过|进')
          $cfg4 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $body4 = @{ flag = [string]$target3.flag; sub_type = 'invite'; type = 'group'; approve = $approve3 } | ConvertTo-Json -Compress
          $req4 = [System.Net.WebRequest]::Create('http://' + $cfg4.host + ':' + $cfg4.port + '/set_group_add_request')
          $req4.Proxy = $null; $req4.Method = 'POST'; $req4.ContentType = 'application/json; charset=utf-8'
          $req4.Headers.Add('Authorization', 'Bearer ' + $cfg4.token)
          $b4 = [System.Text.Encoding]::UTF8.GetBytes($body4)
          $req4.ContentLength = $b4.Length
          $s4 = $req4.GetRequestStream(); $s4.Write($b4, 0, $b4.Length); $s4.Close()
          $resp4 = $req4.GetResponse()
          $sr4 = New-Object System.IO.StreamReader($resp4.GetResponseStream(), [System.Text.Encoding]::UTF8)
          $json4 = $sr4.ReadToEnd(); $sr4.Close(); $resp4.Close()
          $kept3 = @($all3 | Where-Object { [string]$_.flag -ne [string]$target3.flag })
          [System.IO.File]::WriteAllText($rqP3, (ConvertTo-Json -InputObject @($kept3) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
          $result = ($(if ($approve3) { '已经进了群' } else { '没进，拒了' }) + ' 群' + $target3.group_id + '。接口: ' + $json4)
        }
      } catch { $result = '处理失败: ' + $_.Exception.Message }
    }  } elseif ($name -eq 'note_growth') {
    Say '工具: 记成长'
    $gc = ''
    try { $gc = [string]((($tc.function.arguments | ConvertFrom-Json).content)) } catch { }
    if (-not $gc) { $result = '（没有内容）' }
    else {
      $gp = Join-Path $toolDir 'growth.md'
      $line = '- ' + (Get-Date -Format 'MM-dd') + ' ' + $gc.Trim() + "`r`n"
      [System.IO.File]::AppendAllText($gp, $line, (New-Object System.Text.UTF8Encoding($false)))
      $result = '记下了。'
    }
  } elseif ($name -eq 'friend_request') {
    Say '工具: 好友申请'
    $act = ''; $fl = ''
    try { $a6 = $tc.function.arguments | ConvertFrom-Json; $act = [string]$a6.action; $fl = [string]$a6.flag } catch { }
    $rqP = Join-Path $toolDir 'pending-requests.json'
    if (-not (Test-Path $rqP)) { $result = '（现在没有待处理的好友申请）' }
    else {
      try {
        $rq = @([System.IO.File]::ReadAllText($rqP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        if ($rq.Count -eq 0) { $result = '（没有申请了）' }
        else {
          $target = if ($fl) { @($rq | Where-Object { [string]$_.flag -eq $fl })[0] } else { $rq[$rq.Count - 1] }
          if (-not $target) { $result = '（找不到那条申请）' }
          else {
            $approve = ($act -match 'approve|同意|通过')
            $cfg3 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $body3 = @{ flag = [string]$target.flag; approve = $approve } | ConvertTo-Json -Compress
            $req3 = [System.Net.WebRequest]::Create('http://' + $cfg3.host + ':' + $cfg3.port + '/set_friend_add_request')
            $req3.Proxy = $null; $req3.Method = 'POST'; $req3.ContentType = 'application/json; charset=utf-8'
            $req3.Headers.Add('Authorization', 'Bearer ' + $cfg3.token)
            $b3 = [System.Text.Encoding]::UTF8.GetBytes($body3)
            $req3.ContentLength = $b3.Length
            $s3 = $req3.GetRequestStream(); $s3.Write($b3,0,$b3.Length); $s3.Close()
            $resp3 = $req3.GetResponse()
            $sr3 = New-Object System.IO.StreamReader($resp3.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $json3 = $sr3.ReadToEnd(); $sr3.Close(); $resp3.Close()
            $kept = @($rq | Where-Object { [string]$_.flag -ne [string]$target.flag })
            [System.IO.File]::WriteAllText($rqP, (ConvertTo-Json -InputObject @($kept) -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
            $result = ($(if ($approve) { '已同意' } else { '已拒绝' }) + ' ' + $target.nickname + ' 的申请。接口返回: ' + $json3)
          }
        }
      } catch { $result = '处理失败: ' + $_.Exception.Message }
    }
  } elseif ($name -eq 'read_file') {
    Say '工具: 读文件'
    $fp = ''; $mx = 3000
    try { $a7 = $tc.function.arguments | ConvertFrom-Json; $fp = [string]$a7.path; if ($a7.max_chars) { $mx = [int]$a7.max_chars } } catch { }
    if (-not $fp) { $result = '（没有路径）' }
    elseif ($fp -match '(?i)(deepseek-key|vision-key|push-config|douyin-key|qq-config|permissions\.json|[\\/][^\\/]*(key|secret|token|密码)[^\\/]*\.(txt|json|ini|cfg))$') {
      $result = '（这个文件我不能读：里面是钥匙/密钥，不能往外说）'
    }
    elseif (-not (Test-Path $fp)) {
      $alt = Join-Path $toolDir $fp
      if (Test-Path $alt) { $fp = $alt } else { $result = '（文件不存在: ' + $fp + '）' }
    }
    if ($result -eq '' -or -not $result) {
      try {
        $txt = [System.IO.File]::ReadAllText($fp, [System.Text.Encoding]::UTF8)
        if ($txt.Length -gt $mx) { $txt = $txt.Substring(0, $mx) + '…（后面还有）' }
        $result = $txt
      } catch { $result = '读不了: ' + $_.Exception.Message }
    }
  } elseif ($name -eq 'list_dir') {
    Say '工具: 列目录'
    $dp = ''
    try { $dp = [string]((($tc.function.arguments | ConvertFrom-Json).path)) } catch { }
    if (-not $dp) { $dp = $toolDir }
    if (-not (Test-Path $dp)) {
      $alt = Join-Path $toolDir $dp
      if (Test-Path $alt) { $dp = $alt } else { $result = '（目录不存在: ' + $dp + '）' }
    }
    if (-not $result) {
      try {
        $items = @(Get-ChildItem $dp -ErrorAction Stop | Where-Object { $_.Name -ne 'permissions.json' -and $_.Name -notmatch '(?i)(key|secret|token|密码).*\.(txt|json|ini|cfg)$' } | Select-Object -First 40)
        $sb4 = New-Object System.Text.StringBuilder
        foreach ($it in $items) {
          $sz = if ($it.PSIsContainer) { '<文件夹>' } else { [math]::Round($it.Length/1KB,1).ToString() + ' KB' }
          [void]$sb4.AppendLine($it.Name + '    ' + $sz + '    ' + $it.LastWriteTime.ToString('MM-dd HH:mm'))
        }
        $result = $sb4.ToString()
        if (-not $result.Trim()) { $result = '（空文件夹）' }
      } catch { $result = '列不出来: ' + $_.Exception.Message }
    }
  } elseif ($name -eq 'remind') {
    Say '工具: 定提醒'
    $rt = ''; $rmin = 0; $rat = ''
    try {
      $a9 = $tc.function.arguments | ConvertFrom-Json
      $rt = [string]$a9.text
      if ($a9.minutes) { $rmin = [int]$a9.minutes }
      $rat = [string]$a9.at
    } catch { }
    if (-not $rt) { $result = '（没有提醒内容）' }
    else {
      $when = [DateTimeOffset]::Now
      if ($rmin -gt 0) { $when = $when.AddMinutes($rmin) }
      elseif ($rat) {
        $parsed = [datetime]::MinValue
        if ($rat -and [datetime]::TryParse([string]$rat, [ref]$parsed)) { $when = [DateTimeOffset]$parsed }
        elseif ($rat -match '^(\d{1,2}):(\d{2})$') {
          $h = [int]$matches[1]; $m = [int]$matches[2]
          # 2026-11-17 09:05 图图三角洲案：晚上说「10点」= 22:00，不是明早 10:00——HH:MM 无日期时
          # 在 {今天H:MM, 今天H+12:MM, 明天H:MM} 里挑最近的未来时刻
          $cands = @((Get-Date).Date.AddHours($h).AddMinutes($m))
          $cands += @((Get-Date).Date.AddHours($h + 12).AddMinutes($m))
          $cands += @((Get-Date).Date.AddDays(1).AddHours($h).AddMinutes($m))
          $nearest = $null
          foreach ($c1 in $cands) { if ($c1 -gt (Get-Date) -and ($null -eq $nearest -or $c1 -lt $nearest)) { $nearest = $c1 } }
          if ($null -eq $nearest) { $nearest = (Get-Date).Date.AddDays(1).AddHours($h).AddMinutes($m) }
          $when = [DateTimeOffset]$nearest
        }
      } else { $rmin = 10; $when = $when.AddMinutes(10) }
      $rf2 = Join-Path $toolDir 'reminders.json'
      $list2 = @()
      if (Test-Path $rf2) {
        try {
          $tmp2 = [System.IO.File]::ReadAllText($rf2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $flat2 = @()
          $walk = { param($o)
            if ($null -eq $o) { return }
            if ($o -is [array]) { foreach ($x in $o) { & $walk $x }; return }
            if ($o.PSObject.Properties['value'] -and $o.PSObject.Properties['Count']) { & $walk $o.value; return }
            if ($o.PSObject.Properties['text'] -and $o.PSObject.Properties['ts']) { $script:flat2 += @{ text = [string]$o.text; ts = [long]$o.ts; who = if ($o.PSObject.Properties['who']) { [string]$o.who } else { '' } } }
          }
          & $walk $tmp2
          $list2 = @($flat2)
        } catch { $list2 = @() }
      }
      # 2026-10-28：同一条话在两分钟内重复"定提醒"只留一条（她有时一轮调两次，导致同 ts 两条）
      # 2026-11-16 11:35 河下心案：提醒要发给"定提醒时正在聊的那个人"——从当前会话取 who（private-<qq>），
      # 图图主会话留空（默认发图图）；到期由 pet-remind 按 who 分发
      $rwho2 = ''
      if ([string]$ChatKey -match '^private-(\d+)$') { $rwho2 = $Matches[1] }
      $newTs2 = $when.ToUnixTimeMilliseconds()
      $dup2 = $false
      foreach ($e2 in @($list2)) {
        try {
          $tsNear = [math]::Abs(([long]$e2.ts) - $newTs2) -lt 120000
          $txtA = [string]$e2.text; $txtB = [string]$rt
          # 同 ts 两分钟内：文本相等或互相包含都算重复（11-17 案：「打三角洲」/「提醒图图打三角洲」漏判成两条）
          if ($tsNear -and ($txtA -eq $txtB -or $txtA.Contains($txtB) -or $txtB.Contains($txtA))) { $dup2 = $true; break }
        } catch { }
      }
      if (-not $dup2) { $list2 = @($list2) + @(@{ text = $rt; ts = $newTs2; who = $rwho2 }) }
      # 2026-10-29：ConvertTo-Json 对单元素数组会塌成对象，这里手动拼数组，永远写 []
      $parts3 = @($list2 | ForEach-Object { (@{ text = [string]$_.text; ts = [long]$_.ts; who = [string]$_.who } | ConvertTo-Json -Compress) })
      [System.IO.File]::WriteAllText($rf2, ('[' + ($parts3 -join ',') + ']'), (New-Object System.Text.UTF8Encoding($false)))
      $result = '定好了：' + $when.ToLocalTime().ToString('MM-dd HH:mm') + ' 提醒你「' + $rt + '」'
    }
  } elseif ($name -eq 'push_phone') {
    Say '工具: 推手机'
    $pt = ''; $ptitle = '鱼图'
    try {
      $a11 = $tc.function.arguments | ConvertFrom-Json
      $pt = [string]$a11.text
      if ($a11.title) { $ptitle = [string]$a11.title }
    } catch { }
    if (-not $pt) { $result = '（没说要推什么）' }
    else {
      $pushP = Join-Path $toolDir 'push.ps1'
      $pushOut = ''
      try { $pushOut = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $pushP -Text $pt -Title $ptitle 2>&1 | Out-String).Trim() } catch { }
      if ($pushOut -match 'ok') { $result = '推到你手机上了。' }
      else { $result = '没推出去，可能是 Key 或网络的问题。' }
    }
  } elseif ($name -eq 'note') {
    Say '工具: 记一笔'
    $nc = ''; $nk = 'note'
    try { $a8 = $tc.function.arguments | ConvertFrom-Json; $nc = [string]$a8.content; if ($a8.kind) { $nk = [string]$a8.kind } } catch { }
    if (-not $nc) { $result = '（没有内容）' }
    else {
      $np = Join-Path $toolDir 'work-notes.md'
      if (-not (Test-Path $np)) { [System.IO.File]::WriteAllText($np, "# 工作与学习笔记`r`n`r`n## 待办`r`n`r`n## 笔记`r`n", (New-Object System.Text.UTF8Encoding($true))) }
      $line = '- [' + (Get-Date -Format 'MM-dd HH:mm') + '] ' + $nc.Trim() + "`r`n"
      [System.IO.File]::AppendAllText($np, $line, (New-Object System.Text.UTF8Encoding($false)))
      $result = '（已经记下了：' + $nc + '，不用在话里提）'
    }
  } elseif ($name -eq 'screen_ocr') {
    Say '工具: 看屏幕'
    try {
      Add-Type -AssemblyName System.Windows.Forms, System.Drawing
      Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32Shot {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
}
"@
      $h = [Win32Shot]::GetForegroundWindow()
      $r = New-Object Win32Shot+RECT
      [void][Win32Shot]::GetWindowRect($h, [ref]$r)
      $w = $r.Right - $r.Left
      $ht = $r.Bottom - $r.Top
      if ($w -le 50 -or $ht -le 50) {
        $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $r.Left = $vs.Left; $r.Top = $vs.Top; $w = $vs.Width; $ht = $vs.Height
      }
      $bmp = New-Object System.Drawing.Bitmap($w, $ht)
      $g = [System.Drawing.Graphics]::FromImage($bmp)
      $g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size($w, $ht)))
      $g.Dispose()
      # 放大 2 倍，小字才认得出
      $big = New-Object System.Drawing.Bitmap(($w*2), ($ht*2))
      $g2 = [System.Drawing.Graphics]::FromImage($big)
      $g2.InterpolationMode = 'HighQualityBicubic'
      $g2.DrawImage($bmp, 0, 0, ($w*2), ($ht*2))
      $g2.Dispose(); $bmp.Dispose()
      $shot = Join-Path $toolDir 'screen-shot.png'
      $big.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
      $big.Dispose()
      $tt = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'ocr.ps1') -Path $shot 2>$null
      $tt = [string]$tt
      $tt = [regex]::Replace(($tt -replace '\s+', ' '), '(?<=[\u4e00-\u9fa5])\s+(?=[\u4e00-\u9fa5])', '')
      if ($tt.Trim()) { $result = '屏幕上的文字：' + $tt.Trim().Substring(0, [Math]::Min(900, $tt.Trim().Length)) }
      else { $result = '（屏幕上没识别到文字）' }
      Remove-Item $shot -Force -ErrorAction SilentlyContinue
    } catch { $result = '截图失败: ' + $_.Exception.Message }
  } elseif ($name -eq 'send_screen') {
    Say '工具: 截图发过去'
    try {
      Add-Type -AssemblyName System.Windows.Forms, System.Drawing
      $sa = $null
      try { $sa = $tc.function.arguments | ConvertFrom-Json } catch { }
      $vs2 = [System.Windows.Forms.SystemInformation]::VirtualScreen
      $px = 0; $py = 0; $pw = $vs2.Width; $ph = $vs2.Height
      $regionTxt = ''
      if ($sa) {
        if ($sa.region) { $regionTxt = [string]$sa.region }
        if ($sa.x -and $sa.y -and $sa.w -and $sa.h) {
          $px = [int]$sa.x; $py = [int]$sa.y; $pw = [int]$sa.w; $ph = [int]$sa.h
          $regionTxt = ''
        }
      }
      if ($regionTxt) {
        switch -Regex ($regionTxt) {
          '左上' { $pw = [int]($vs2.Width/2); $ph = [int]($vs2.Height/2); break }
          '右上' { $px = [int]($vs2.Width/2); $pw = [int]($vs2.Width/2); $ph = [int]($vs2.Height/2); break }
          '左下' { $py = [int]($vs2.Height/2); $pw = [int]($vs2.Width/2); $ph = [int]($vs2.Height/2); break }
          '右下' { $px = [int]($vs2.Width/2); $py = [int]($vs2.Height/2); $pw = [int]($vs2.Width/2); $ph = [int]($vs2.Height/2); break }
          '左' { $pw = [int]($vs2.Width/2); break }
          '右' { $px = [int]($vs2.Width/2); $pw = [int]($vs2.Width/2); break }
          '上' { $ph = [int]($vs2.Height/2); break }
          '下' { $py = [int]($vs2.Height/2); $ph = [int]($vs2.Height/2); break }
          '中' { $px = [int]($vs2.Width/4); $py = [int]($vs2.Height/4); $pw = [int]($vs2.Width/2); $ph = [int]($vs2.Height/2); break }
        }
      }
      if ($pw -lt 80 -or $ph -lt 80) { $px = 0; $py = 0; $pw = $vs2.Width; $ph = $vs2.Height }
      $px = [Math]::Max(0, [Math]::Min($px, $vs2.Width - 50))
      $py = [Math]::Max(0, [Math]::Min($py, $vs2.Height - 50))
      $pw = [Math]::Min($pw, $vs2.Width - $px)
      $ph = [Math]::Min($ph, $vs2.Height - $py)
      $bmp2 = New-Object System.Drawing.Bitmap($pw, $ph)
      $g3 = [System.Drawing.Graphics]::FromImage($bmp2)
      $g3.CopyFromScreen(($vs2.Left + $px), ($vs2.Top + $py), 0, 0, $bmp2.Size)
      $g3.Dispose()
      # 区域小就放大，字才看得清
      if ($pw -lt 700 -or $ph -lt 500) {
        $scl = 2
        $big2 = New-Object System.Drawing.Bitmap(($pw * $scl), ($ph * $scl))
        $gb2 = [System.Drawing.Graphics]::FromImage($big2)
        $gb2.InterpolationMode = 'HighQualityBicubic'
        $gb2.DrawImage($bmp2, 0, 0, ($pw * $scl), ($ph * $scl))
        $gb2.Dispose(); $bmp2.Dispose()
        $bmp2 = $big2
      }
      $shotDir = Join-Path $toolDir '_shots'
      if (-not (Test-Path $shotDir)) { New-Item -ItemType Directory -Path $shotDir -Force | Out-Null }
      $shotP = Join-Path $shotDir ('shot-' + (Get-Date -Format 'MMdd-HHmmss') + '.png')
      $bmp2.Save($shotP, [System.Drawing.Imaging.ImageFormat]::Png)
      $bmp2.Dispose()
      Get-ChildItem $shotDir -Filter '*.png' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 10 | Remove-Item -Force -ErrorAction SilentlyContinue
      $qc2 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $curKey = 'private'
      if ($ChatKey) { $curKey = [string]$ChatKey }
      $msgObj = @{ message = @(@{ type = 'image'; data = @{ file = $shotP } }) }
      if ($curKey -match '^g(\d+)$') { $msgObj.group_id = $matches[1]; $ep2 = '/send_group_msg' }
      else { $msgObj.user_id = $qc2.targets[0]; $ep2 = '/send_private_msg' }
      $msgJson = $msgObj | ConvertTo-Json -Compress -Depth 6
      $null = Invoke-RestMethod ('http://' + $qc2.host + ':' + $qc2.port + $ep2) -Method POST -Headers @{ Authorization = 'Bearer ' + $qc2.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($msgJson)) -TimeoutSec 30
      $where = if ($regionTxt) { $regionTxt } else { '全屏' }
      $result = '（截图发到聊天里了，截的是' + $where + '，不用在话里提）'
    } catch { $result = '截图发送失败: ' + $_.Exception.Message }
  } elseif ($name -eq 'self_check') {
    Say '工具: 查自己'
    try {
      $sa = $null
      try { $sa = $tc.function.arguments | ConvertFrom-Json } catch { }
      $kind = 'status'
      if ($sa -and $sa.what) { $kind = [string]$sa.what }
      $nm = ''
      if ($sa -and $sa.name) { $nm = [string]$sa.name }
      $a2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $toolDir 'self-info.ps1'), '-What', $kind)
      if ($nm) { $a2 += @('-Name', $nm) }
      $result = (& powershell @a2 2>&1 | Out-String).Trim()
      if (-not $result) { $result = '（没查到内容）' }
    } catch { $result = '自查失败: ' + $_.Exception.Message }
  } elseif ($name -eq 'recall') {
    Say '工具: 翻档案'
    $ra = $null
    try { $ra = $tc.function.arguments | ConvertFrom-Json } catch { }
    $kw = if ($ra -and $ra.keyword) { [string]$ra.keyword } else { '' }
    $lim = if ($ra -and $ra.limit) { [int]$ra.limit } else { 8 }
    if (-not $kw) { $result = '（要搜什么关键词）' }
    else {
      $got = $false
      # ---- 1) 先走语义检索：意思对得上就能翻出原话（不必字面相同）
      try {
        $pyExe = Join-Path $dir2 'Python315\python.exe'
        if (-not (Test-Path $pyExe)) { $pyExe = 'python' }
        $mvP = Join-Path $toolDir 'memory-vec.py'
        if (Test-Path $mvP) {
          $vOut = (& $pyExe $mvP 'search' $kw '-k' ([string]$lim) '--ndjson' 2>$null | Out-String).Trim()
          if ($vOut) {
            $rows2 = @()
            foreach ($lnx2 in ($vOut -split "`r?`n")) {
              $lnx2 = $lnx2.Trim()
              if (-not $lnx2.StartsWith('{')) { continue }
              try { $rows2 += ($lnx2 | ConvertFrom-Json) } catch { }
            }
            $lines2 = @()
            foreach ($r2 in $rows2) {
              if (-not $r2 -or -not $r2.text) { continue }
              $sc = [double]$r2.score
              if ($sc -lt 0.28) { continue }
              $role2 = if ([string]$r2.role -eq 'user') { '图图' } elseif ([string]$r2.role -eq 'fact') { '记着' } else { '我' }
              $wtxt = if ([long]$r2.ts -gt 0) { ([DateTimeOffset]::FromUnixTimeMilliseconds([long]$r2.ts).ToLocalTime().ToString('MM-dd HH:mm') + ' ') } else { '' }
              $lines2 += ('[' + $wtxt + $role2 + '] ' + [string]$r2.text)
            }
            if ($lines2.Count -gt 0) {
              Say ('语义翻档案：命中 ' + $lines2.Count + ' 条')
              $result = (($lines2 | Select-Object -First $lim) -join "`n")
              $got = $true
            }
          }
        }
      } catch { Say ('语义检索失败，退回关键词：' + $_.Exception.Message) }

      # ---- 2) 语义没结果：退回按关键词翻档案
      if (-not $got) {
        $hits = @()
        $enough = [Math]::Max(6, $lim * 3)
        $archFiles = @(Get-ChildItem $toolDir -Filter 'archive-*.jsonl' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        foreach ($af in $archFiles) {
          if ($hits.Count -ge $enough) { Say ('翻档案：够了 ' + $hits.Count + ' 条，提前停'); break }
          $lnSeen = 0
          $chatName = $af.BaseName -replace '^archive-', ''
          foreach ($ln in [System.IO.File]::ReadLines($af.FullName, [System.Text.Encoding]::UTF8)) {
            $lnSeen++
            if ($lnSeen -gt 200000) { break }
            if (-not $ln.Trim()) { continue }
            if ($ln -notmatch [regex]::Escape($kw)) { continue }
            try {
              $o = $ln | ConvertFrom-Json
              $when = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$o.t).ToLocalTime().ToString('MM-dd HH:mm')
              $role = if ([string]$o.r -eq 'user') { '图图' } else { '我' }
              $hits += [pscustomobject]@{ ts = [long]$o.t; text = ('[' + $when + '] ' + $role + '：' + [string]$o.c) }
            } catch { }
          }
        }
        if ($hits.Count -eq 0) { $result = '没找到相关的旧聊天记录' }
        else {
          $picked2 = @($hits | Sort-Object ts -Descending | Select-Object -First $lim)
          $result = (($picked2 | Sort-Object ts | ForEach-Object { $_.text }) -join "`n")
        }
      }
    }
  } elseif ($name -eq 'workbuddy') {
    Say '工具: WorkBuddy'
    $wa = $null
    try { $wa = $tc.function.arguments | ConvertFrom-Json } catch { }
    $wAct = if ($wa -and $wa.action) { [string]$wa.action } else { 'list' }
    $wRoot = Join-Path $toolDir 'workbuddy'
    $wIn = Join-Path $wRoot 'inbox'
    $wOut = Join-Path $wRoot 'outbox'
    $wDone = Join-Path $wRoot 'done'
    foreach ($sd in @($wIn, $wOut, $wDone)) { if (-not (Test-Path $sd)) { New-Item -ItemType Directory -Path $sd -Force | Out-Null } }

    if ($wAct -eq 'send' -or $wAct -eq 'run' -or $wAct -eq 'read') {
      $wText = ''
      if ($wAct -ne 'read') {
        $wTitle2 = if ($wa.title) { [string]$wa.title } else { '' }
        $wBody2 = if ($wa.content) { [string]$wa.content } else { '' }
        $wText = if ($wBody2) { $wBody2 } elseif ($wTitle2) { $wTitle2 } else { '' }
        if (-not $wText) { $result = '（send 需要 content 或 title）'; }
      }
      if (($wAct -eq 'send' -or $wAct -eq 'run') -and $wText) {
        # 2026-10-30 图图：派活别阻塞 —— 起后台进程跑，出结果她自己发私聊
        $wtf = Join-Path $toolDir ('state\wb-task-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
        $wArg2 = @{ action = 'task'; wait = 120; text = $wText }
        if ($wTitle2) { $wArg2.title = $wTitle2 }
        [System.IO.File]::WriteAllText($wtf, (ConvertTo-Json -InputObject $wArg2 -Compress), (New-Object System.Text.UTF8Encoding($false)))
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'wb-async.ps1'),'-ArgFile',$wtf) -WindowStyle Hidden
        Say '工具: WorkBuddy（后台派活）'
        $result = '已经扔给 WorkBuddy 了，它在后台跑，一般一两分钟。你不用等我，聊别的就行；出结果我直接发你私聊。'
      }
      elseif ($wAct -eq 'read' -or $wText) {
        $wArg = @{ action = $(if ($wAct -eq 'read') { 'read' } else { 'task' }); wait = 60 }
        if ($wText) { $wArg.text = $wText }
        $wArgP = Join-Path $toolDir 'wb-web-arg.json'
        [System.IO.File]::WriteAllText($wArgP, (ConvertTo-Json -InputObject $wArg -Compress), (New-Object System.Text.UTF8Encoding($false)))
        $wOut = ''
        try { $wOut = (& python (Join-Path $toolDir 'wb_web.py') --file $wArgP 2>&1 | Out-String) } catch { }
        Remove-Item $wArgP -Force -ErrorAction SilentlyContinue
        $wr = $null
        try { $wr = $wOut | ConvertFrom-Json } catch { }
        if (-not $wr) {
          $result = '（WorkBuddy 网页没响应：' + ($wOut -replace '\s+', ' ').Trim().Substring(0, [Math]::Min(120, ($wOut -replace '\s+', ' ').Trim().Length)) + '）'
        } elseif (-not $wr.ok) {
          $result = '（WorkBuddy：' + [string]$wr.error + '）'
        } else {
          $result = [string]$wr.text
        }
      }
    }
    elseif ($wAct -eq 'handoff') {
      $wTitle = if ($wa.title) { [string]$wa.title } else { '任务' }
      $wBody = if ($wa.content) { [string]$wa.content } else { '' }
      $safeT = ($wTitle -replace '[\\/:*?"<>|]', '_')
      if ($safeT.Length -gt 30) { $safeT = $safeT.Substring(0, 30) }
      $fn = (Get-Date -Format 'MMdd-HHmm') + '-' + $safeT + '.md'
      $fp = Join-Path $wIn $fn
      $txt = '# ' + $wTitle + "`r`n`r`n" + $wBody + "`r`n`r`n---`r`n（这是鱼图写的任务单，复制到 WorkBuddy 里跑，结果放进 workbuddy\outbox\）`r`n"
      [System.IO.File]::WriteAllText($fp, $txt, (New-Object System.Text.UTF8Encoding($false)))
      $result = ('任务单写好了：' + $fp + "`n内容：`n" + $txt)
    }
    elseif ($wAct -eq 'collect') {
      $files = @(Get-ChildItem $wOut -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
      if ($files.Count -eq 0) {
        # 刚收过的也别当"没有"：10 分钟内收的再报一次
        $recent = @(Get-ChildItem $wDone -File -ErrorAction SilentlyContinue | Where-Object { ((Get-Date) - $_.LastWriteTime).TotalMinutes -lt 10 } | Sort-Object LastWriteTime -Descending)
        if ($recent.Count -gt 0) {
          $all2 = @()
          foreach ($f3 in $recent) {
            $c3 = [System.IO.File]::ReadAllText($f3.FullName, [System.Text.Encoding]::UTF8)
            if ($c3.Length -gt 1500) { $c3 = $c3.Substring(0, 1500) + '…' }
            $all2 += ('【刚收的：' + $f3.Name + '】' + "`n" + $c3)
          }
          $result = ($all2 -join "`n`n")
        } else {
          $result = '（outbox 是空的，还没有 WorkBuddy 的结果）'
        }
      } else {
        $all = @()
        foreach ($f2 in $files) {
          $c2 = [System.IO.File]::ReadAllText($f2.FullName, [System.Text.Encoding]::UTF8)
          if ($c2.Length -gt 1500) { $c2 = $c2.Substring(0, 1500) + '…' }
          $all += ('【' + $f2.Name + '】' + "`n" + $c2)
          Move-Item $f2.FullName (Join-Path $wDone $f2.Name) -Force -ErrorAction SilentlyContinue
        }
        $result = ($all -join "`n`n")
      }
    }
    else {
      $inF = @(Get-ChildItem $wIn -File -ErrorAction SilentlyContinue)
      $outF = @(Get-ChildItem $wOut -File -ErrorAction SilentlyContinue)
      $result = ('待办任务单 ' + $inF.Count + ' 个；待读结果 ' + $outF.Count + ' 个。')
      if ($inF.Count -gt 0) { $result += "`n任务单：" + (($inF | ForEach-Object { $_.Name }) -join '、') }
      if ($outF.Count -gt 0) { $result += "`n结果：" + (($outF | ForEach-Object { $_.Name }) -join '、') }
    }
  } elseif ($name -eq 'study_words') {
    Say '工具: 去贴吧看人说话'
    $kws = @('生活', '日常', '搞笑', '笑话', '沙雕', '上班', '大学生', '打工人', '摸鱼')
    $rawOut = ''
    for ($i = 0; $i -lt 3; $i++) {
      $kw = $kws | Get-Random
      $pyExe = 'D:\Python315\python.exe'
      $pyFile = Join-Path $toolDir 'tieba-study.py'
      if (-not (Test-Path $pyExe) -or -not (Test-Path $pyFile)) { break }
      try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $pyExe
        $psi.Arguments = '"' + $pyFile + '" ' + $kw + ' 10'
        $psi.RedirectStandardOutput = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $pr = [System.Diagnostics.Process]::Start($psi)
        $outTxt = $pr.StandardOutput.ReadToEnd()
        $null = $pr.WaitForExit(90000)
      } catch { $outTxt = '' }
      if ($outTxt -match '"text"') { $rawOut = $outTxt; break }
      $rawOut = $outTxt
    }
    if (-not $rawOut) {
      $result = '贴吧这会儿没打开（网络或反爬），这次没看成。'
    } else {
      $obj = $null
      try { $obj = $rawOut | ConvertFrom-Json } catch { }
      if (-not $obj -or -not $obj.items -or @($obj.items).Count -eq 0) {
        $result = '翻了一圈，没看到什么值得记的说法。'
      } else {
        $arr = @($obj.items)
        $lines = @()
        for ($j = 0; $j -lt $arr.Count; $j++) { $lines += (([string]($j + 1)) + ') ' + [string]$arr[$j].text) }
        $result = ('在「' + [string]$obj.kw + '」吧看到的（都是最近三天的帖子）：' + "`n" + ($lines -join "`n") + "`n`n（挑 1-2 条你觉得有意思的，用 learn_phrase 记下来；都不喜欢就直接说没看到中意的。）")
      }
    }
  } elseif ($name -eq 'learn_phrase') {
    Say '工具: 记一句学到的说法'
    $lp = $null
    try { $lp = $tc.function.arguments | ConvertFrom-Json } catch { }
    $lpt = if ($lp -and $lp.text) { [string]$lp.text } else { '' }
    $lpt = $lpt.Trim()
    if ($lpt.Length -lt 2) {
      $result = '没给要记的句子。'
    } else {
      if ($lpt.Length -gt 60) { $lpt = $lpt.Substring(0, 60) }
      try {
        . (Join-Path $toolDir 'lessons.ps1')
        Add-Lesson -ToolDir $toolDir -Source 'tieba' -Kind 'observe' -Trigger '看到别人这么说' -Lesson $lpt -Weight 2
        $result = ('记下了：' + $lpt + '（以后合适的时候会自然用上）')
      } catch {
        $result = ('这句没记成：' + $_.Exception.Message)
      }
    }
  } elseif ($name -eq 'look_up') {
    Say '工具: 上网查一下'
    $lu = $null
    try { $lu = $tc.function.arguments | ConvertFrom-Json } catch { }
    $q = if ($lu -and $lu.query) { [string]$lu.query } else { '' }
    $q = $q.Trim()
    if ($q.Length -lt 2) {
      $result = '没给要查的东西。'
    } else {
      $rawOut = ''
      try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'D:\Python315\python.exe'
        $psi.Arguments = '"' + (Join-Path $toolDir 'web-lookup.py') + '" "' + ($q -replace '"', ' ') + '"'
        $psi.RedirectStandardOutput = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $pr = [System.Diagnostics.Process]::Start($psi)
        $rawOut = $pr.StandardOutput.ReadToEnd()
        $null = $pr.WaitForExit(45000)
      } catch { $rawOut = '' }
      $obj = $null
      try { $obj = $rawOut | ConvertFrom-Json } catch { }
      if (-not $obj -or -not $obj.ok -or -not $obj.items -or @($obj.items).Count -eq 0) {
        $result = '网上没查着像样的东西（可能网不好，或者这问题本来就搜不出结果）。'
      } else {
        $arr = @($obj.items)
        $lines = @()
        for ($j = 0; $j -lt $arr.Count; $j++) { $lines += (([string]($j + 1)) + ') ' + [string]$arr[$j].title + ' —— ' + [string]$arr[$j].snippet) }
        $result = ('查「' + $q + '」查到的（网上说的，不一定全对，别当自己的知识吹）：' + "`n" + ($lines -join "`n"))
      }
    }
  } elseif ($name -eq 'look') {
    Say '工具: 看图'
    $la = $null
    try { $la = $tc.function.arguments | ConvertFrom-Json } catch { }
    $imgP = if ($la -and $la.path) { [string]$la.path } else { '' }
    $prm = if ($la -and $la.prompt) { [string]$la.prompt } else { '' }
    # 2026-11-06：没给路径时不再默认截屏（她没路径就会去截图图的桌面，然后描述窗口）
    $wantScreen = ($prm -match '屏幕|桌面|截屏|全屏')
    if (-not $imgP -and $wantScreen) {
      $imgP = Join-Path $toolDir 'look-screen.png'
      try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $b2 = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bmp = New-Object System.Drawing.Bitmap($b2.Width, $b2.Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b2.Left, $b2.Top, 0, 0, $bmp.Size)
        $bmp.Save($imgP, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
      } catch { $imgP = '' }
    }
    if (-not $imgP) {
      $result = '（没给图片路径。他发的图都会带一句「本地文件：…」，把那个路径填进来；真要看他屏幕再说一声「看屏幕」）'
    } elseif (-not (Test-Path $imgP)) {
      $result = ('（这个路径下没有文件：' + $imgP + '）')
    } else {
      $vk = Join-Path $toolDir 'vision-key.txt'
      $hasKey = (Test-Path $vk) -and ((Get-Item $vk).Length -gt 0)
      if (-not $hasKey) {
        $ocrOut = ''
        try { $ocrOut = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'ocr.ps1') -Path $imgP 2>&1 | Out-String) } catch { }
        $result = ('看图功能还没配 Key，只能读出图里的文字：' + ($ocrOut -replace '\s+', ' ').Trim())
      } else {
        $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $toolDir 'vision.ps1'), '-Path', $imgP)
        if ($prm) { $args2 += @('-Prompt', $prm) }
        $vd = ''
        try { $vd = (& powershell @args2 2>&1 | Out-String).Trim() } catch { }
        if ($vd) { $result = $vd }
        else {
          $lookErrP = Join-Path $toolDir 'vision-error.txt'
          $lookWhy = ''
          try { if (Test-Path $lookErrP) { $lookWhy = ((Get-Content $lookErrP -Encoding UTF8 | Select-Object -Last 1) -replace '\s+', ' ').Trim() } } catch { }
          if ($lookWhy) { $result = ('（看图失败了：' + $lookWhy + '）') } else { $result = '（看图失败，可能是 Key 不对或网络不通）' }
        }
      }
    }  } elseif ($name -eq 'open_app') {
    Say '工具: 打开程序'
    $oa = $null
    try { $oa = $tc.function.arguments | ConvertFrom-Json } catch { }
    $tgt = if ($oa -and $oa.target) { [string]$oa.target } else { '' }
    if (-not $tgt) { $result = '（没说要打开什么）' }
    elseif ($tgt -match '^https?://') {
      Start-Process $tgt | Out-Null
      $result = ('用默认浏览器打开了 ' + $tgt)
    } else {
      $map = @{
        'douyin' = 'https://www.douyin.com'
        '抖音' = 'https://www.douyin.com'
        'bilibili' = 'https://www.bilibili.com'
        'b站' = 'https://www.bilibili.com'
        '哔哩哔哩' = 'https://www.bilibili.com'
        '抖音网页' = 'https://www.douyin.com'
      }
      $key4 = $tgt.ToLower()
      if ($map.ContainsKey($key4)) {
        Start-Process $map[$key4] | Out-Null
        $result = ('用默认浏览器打开了 ' + $map[$key4])
      } elseif (Test-Path $tgt) {
        Start-Process $tgt | Out-Null
        $result = ('打开了 ' + $tgt)
      } else {
        $aliases = @{
          'chrome' = 'chrome'; 'edge' = 'msedge'; 'notepad' = 'notepad'; '记事本' = 'notepad'
          'calc' = 'calc'; 'steam' = 'steam'; '微信' = 'WeChat'; 'wechat' = 'WeChat'
          'qq' = 'QQ'; '计算器' = 'calc'; '鱼图控制台' = 'D:\dsh-pet-tools\鱼图控制台.exe'; '控制台' = 'D:\dsh-pet-tools\鱼图控制台.exe'; '软件' = 'D:\dsh-pet-tools\鱼图控制台.exe'
        }
        $cmd5 = $tgt
        if ($aliases.ContainsKey($key4)) { $cmd5 = $aliases[$key4] }
        try {
          Start-Process $cmd5 | Out-Null
          $result = ('启动了 ' + $cmd5)
        } catch {
          $result = ('没打开：' + $tgt + '（找不到这个程序）')
        }
      }
    }  } elseif ($name -eq 'make_file') {
    Say '工具: 生成文件'
    $ma = $null
    try { $ma = $tc.function.arguments | ConvertFrom-Json } catch { }
    if (-not $ma -or -not $ma.name -or -not $ma.blocks) {
      $result = '（没说清要生成什么：需要 kind、name、blocks）'
    } else {
      $argObj = @{ kind = [string]$ma.kind; name = [string]$ma.name; title = [string]$ma.title; blocks = @($ma.blocks) }
      $argP2 = Join-Path $toolDir 'office-arg.json'
      [System.IO.File]::WriteAllText($argP2, (ConvertTo-Json -InputObject $argObj -Depth 10 -Compress), (New-Object System.Text.UTF8Encoding($false)))
      $ofOut = ''
      try { $ofOut = (& python (Join-Path $toolDir 'office.py') --file $argP2 2>&1 | Out-String) } catch { }
      Remove-Item $argP2 -Force -ErrorAction SilentlyContinue
      $ofr = $null
      try { $ofr = $ofOut | ConvertFrom-Json } catch { }
      if (-not $ofr) { $result = '（生成失败：没拿到结果）' }
      elseif (-not $ofr.ok) { $result = ('（生成失败：' + [string]$ofr.error + '）') }
      else { $result = ('生成好了：' + [string]$ofr.path + '（' + [math]::Round([double]$ofr.bytes / 1KB, 1) + ' KB）') }
    }  } elseif ($name -eq 'browse') {
    Say '工具: 浏览器'
    $ba = $null
    try { $ba = $tc.function.arguments | ConvertFrom-Json } catch { }
    $bAct = if ($ba -and $ba.action) { [string]$ba.action } else { 'open' }
    $argObj = @{ action = $bAct }
    if ($ba -and $ba.url) { $argObj.url = [string]$ba.url }
    if ($ba -and $ba.selector) { $argObj.selector = [string]$ba.selector }
    if ($ba -and $ba.text) { $argObj.text = [string]$ba.text }
    $argP = Join-Path $toolDir 'browser-arg.json'
    [System.IO.File]::WriteAllText($argP, (ConvertTo-Json -InputObject $argObj -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $pyOut = ''
    try { $pyOut = (& python (Join-Path $toolDir 'browser.py') --file $argP 2>&1 | Out-String) } catch { }
    Remove-Item $argP -Force -ErrorAction SilentlyContinue
    $br = $null
    try { $br = $pyOut | ConvertFrom-Json } catch { }
    if (-not $br) { $result = '（浏览器没有响应，可能没装 playwright）' }
    elseif (-not $br.ok) { $result = ('（没成：' + [string]$br.error + '）') }
    else {
      $lines2 = @()
      $lines2 += ('标题：' + [string]$br.title)
      $lines2 += ('地址：' + [string]$br.url)
      $lines2 += ('正文：' + [string]$br.text)
      if (@($br.links).Count -gt 0) {
        $lk = @($br.links | Select-Object -First 8 | ForEach-Object { [string]$_.text })
        $lines2 += ('链接：' + ($lk -join ' / '))
      }
      $result = ($lines2 -join "`n")
    }  } elseif ($name -eq 'web_search') {
    Say '工具: 搜索'
    $q = ''; $cnt = 5
    try { $a2 = $tc.function.arguments | ConvertFrom-Json; $q = [string]$a2.query; if ($a2.count) { $cnt = [int]$a2.count } } catch { }
    Say ('搜索词: [' + $q + ']')
    Say ('[web-search] ' + $q)
    if (-not $q) { $result = '（没有搜索词）' }
    else {
      # 2026-10-29：优先用智谱联网搜索（Bing 抓页面经常完全跑偏：搜“为什么中国工频50Hz”能返回“为”字的字典条目），失败再退回 Bing 抓页
      $zhipuOk = $false
      try {
        $zkP = Join-Path $toolDir 'vision-key.txt'
        if (Test-Path $zkP) {
          $zk = ([System.IO.File]::ReadAllText($zkP, [System.Text.Encoding]::UTF8)).Trim()
          if ($zk.Length -gt 20) {
            $zb = @{ search_engine = 'search_std'; search_query = $q; count = $cnt } | ConvertTo-Json
            $zr = [System.Net.WebRequest]::Create('https://open.bigmodel.cn/api/paas/v4/web_search')
            $zr.Method = 'POST'; $zr.Proxy = $null; $zr.Timeout = 25000
            $zr.ContentType = 'application/json'
            $zr.Headers.Add('Authorization', 'Bearer ' + $zk)
            $zbytes = [System.Text.Encoding]::UTF8.GetBytes($zb)
            $zr.ContentLength = $zbytes.Length
            $zs = $zr.GetRequestStream(); $zs.Write($zbytes, 0, $zbytes.Length); $zs.Close()
            $zresp = $zr.GetResponse()
            $zsr = New-Object System.IO.StreamReader($zresp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $zjson = $zsr.ReadToEnd(); $zsr.Close(); $zresp.Close()
            $zd = $zjson | ConvertFrom-Json
            $zb2 = New-Object System.Text.StringBuilder
            $zk2 = 0
            foreach ($item in @($zd.search_result)) {
              if ($zk2 -ge $cnt) { break }
              $ti = [string]$item.title; $li = [string]$item.link; $ct = [string]$item.content
              if (-not $ti) { continue }
              $ct = (($ct -replace '\s+', ' ').Trim())
              if ($ct.Length -gt 500) { $ct = $ct.Substring(0, 500) + '…' }
              [void]$zb2.AppendLine(($zk2 + 1).ToString() + '. ' + $ti)
              if ($li) { [void]$zb2.AppendLine('   ' + $li) }
              if ($ct) { [void]$zb2.AppendLine('   ' + $ct) }
              $zk2++
            }
            if ($zk2 -gt 0) { $result = $zb2.ToString(); $zhipuOk = $true; Say ('智谱搜索返回 ' + $zk2 + ' 条') }
          }
        }
      } catch { Say ('智谱搜索失败，退回 Bing: ' + $_.Exception.Message.Substring(0, [Math]::Min(40, $_.Exception.Message.Length))) }
      if (-not $zhipuOk) {
      try {
        $enc = [System.Uri]::EscapeDataString($q)
        $url = 'https://cn.bing.com/search?q=' + $enc + '&count=' + $cnt
        $req = [System.Net.WebRequest]::Create($url)
        $req.Proxy = $null
        $req.Timeout = 20000
        $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36'
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $html = $sr.ReadToEnd(); $sr.Close(); $resp.Close()
        $out = New-Object System.Text.StringBuilder
        $blocks = [regex]::Matches($html, '(?s)<li class="b_algo".*?</li>')
        $k = 0
        foreach ($b in $blocks) {
          if ($k -ge $cnt) { break }
          $href = [regex]::Match($b.Value, 'href="(http[^"]+)"')
          $title = [regex]::Match($b.Value, '(?s)<h2>.*?<a[^>]*>(.*?)</a>')
          $snip = [regex]::Match($b.Value, '(?s)<p[^>]*>(.*?)</p>')
          $tt = ([regex]::Replace($title.Groups[1].Value, '<[^>]+>', '') -replace '\s+', ' ').Trim()
          $ss = ([regex]::Replace($snip.Groups[1].Value, '<[^>]+>', '') -replace '\s+', ' ').Trim()
          if ($tt) {
            [void]$out.AppendLine(($k+1).ToString() + '. ' + $tt)
            if ($href.Success) { [void]$out.AppendLine('   ' + $href.Groups[1].Value) }
            if ($ss) { [void]$out.AppendLine('   ' + $ss) }
            $k++
          }
        }
        if ($k -eq 0) { $result = '（没搜到结果，换个说法试试）'; Say ('搜索 0 条, 页面 ' + $html.Length + ' 字节, 块 ' + $blocks.Count) }
        else {
          $result = $out.ToString(); Say ('搜索返回 ' + $k + ' 条')
          # 相关性过滤：Bing 的中文结果常混进无关词条，把不命中查询词的条目去掉
          $sfP = Join-Path $toolDir 'search-filter.ps1'
          if (Test-Path $sfP) {
            $filt = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File $sfP -Text $result -Query $q 2>&1 | Out-String).Trim()
            if ($filt) { $result = $filt; Say '结果已按相关性过滤' }
          }
        }

        # Bing 对中文经常跑偏（搜"零花钱"给"零"，搜游戏物品给"我"的字条）：
        # 看第一条结果里有没有查询词，没有就整段换成搜狗，并且只保留命中查询词的条目
        $toks = @(($q -split '[\s,，、]+') | Where-Object { $_.Trim().Length -ge 2 })
        $firstLine = (($result -split "`r?`n") | Where-Object { $_ -match '^\d+\. ' } | Select-Object -First 1)
        $hitFirst = $false
        if ($firstLine) {
          foreach ($t in $toks) { if ($firstLine -match [regex]::Escape($t)) { $hitFirst = $true; break } }
        }
        if ($result -and -not $hitFirst) {
          Say 'Bing 第一条跟查询无关，换搜狗'
          try {
            $u2 = 'https://www.sogou.com/web?query=' + [System.Uri]::EscapeDataString($q)
            $r2 = [System.Net.WebRequest]::Create($u2); $r2.Proxy = $null; $r2.Timeout = 20000
            $r2.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36'
            $p2 = $r2.GetResponse()
            $s2 = New-Object System.IO.StreamReader($p2.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $h2 = $s2.ReadToEnd(); $s2.Close(); $p2.Close()
            $keep = New-Object System.Collections.ArrayList
            foreach ($tt in [regex]::Matches($h2, '(?s)<h3[^>]*>(.*?)</h3>')) {
              if ($keep.Count -ge $cnt) { break }
              $x = ([regex]::Replace($tt.Groups[1].Value, '<[^>]+>', '') -replace '\s+', ' ').Trim()
              if (-not $x) { continue }
              $hits = 0
              foreach ($t in $toks) { if ($x -match [regex]::Escape($t)) { $hits++ } }
              if ($hits -ge 1) { [void]$keep.Add(($keep.Count + 1).ToString() + '. ' + $x) }
            }
            if ($keep.Count -gt 0) {
              $result = ($keep -join "`r`n")
              Say ('搜狗替换成功 ' + $keep.Count + ' 条（只留命中查询词的）')
            } else { Say '搜狗也没有贴合的，保留 Bing 原结果' }
          } catch { Say ('搜狗失败: ' + $_.Exception.Message.Substring(0, [Math]::Min(30, $_.Exception.Message.Length))) }
        }
      } catch { $result = '搜索失败: ' + $_.Exception.Message }
      }
    }
  } elseif ($name -eq 'fetch_url') {
    Say '工具: 读网页'
    $u = ''; $max = 3000
    try { $a3 = $tc.function.arguments | ConvertFrom-Json; $u = [string]$a3.url; if ($a3.maxchars) { $max = [int]$a3.maxchars } } catch { }
    if (-not $u) { $result = '（没有网址）' }
    elseif ($u -notmatch '^https?://') { $result = '（只支持 http/https）' }
    else {
      try {
        $req = [System.Net.WebRequest]::Create($u)
        $req.Proxy = $null
        $req.Timeout = 20000
        # ReadWriteTimeout 管读正文；不设的话服务器不关连接会一直卡住（实测整轮卡 180 秒）
        $req.ReadWriteTimeout = 15000
        $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36'
        $resp = $req.GetResponse()
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        # 只读需要的前一点内容，别把整页拉进来
        $need = [Math]::Max(4000, $max * 3)
        $buf = New-Object char[] $need
        $got = $sr.ReadBlock($buf, 0, $need)
        $body = New-Object string($buf, 0, $got)
        $sr.Close(); $resp.Close()
        $body = [regex]::Replace($body, '(?s)<(script|style|noscript)[^>]*>.*?</\1>', ' ')
        $body = [regex]::Replace($body, '<[^>]+>', ' ')
        $body = [System.Net.WebUtility]::HtmlDecode($body)
        $body = [regex]::Replace($body, '\s+', ' ').Trim()
        if ($body.Length -gt $max) { $body = $body.Substring(0, $max) + '…' }
        $result = $body
# 反爬/验证页别当正文念出来
        if ($result -match '安全校验|安全验证|验证码|访问异常|请输入验证码|captcha|人机验证') {
          $result = '（这个网页要人机验证，打不开。换个来源或者我直接说搜索结果）'
        }
        if (-not $result) { $result = '（这个页面没有可读文本）' }
} catch { $result = '打不开: ' + $_.Exception.Message }
      # 打不开或被反爬 → 用独立脚本改用搜索兜底（避免在这里写长逻辑）
      if ($result -match '打不开|人机验证|安全校验|安全验证|没有可读文本|超时|连接被关闭|访问异常') {
        $fbTxt = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'fetch-fallback.ps1') -Text $Text 2>&1 | Out-String).Trim()
        if ($fbTxt) { $result = ('（那个网页打不开，我改用搜索查了：）' + "`r`n" + $fbTxt); Say '读网页失败，已用搜索兜底' }
      }
    }
  } elseif ($name -eq 'ui_do') {
    Say '工具: 界面操作'
    $act = ''; $winTitle = ''; $target = ''; $kx = 0; $ky = 0; $keys = ''
    try {
      $a4 = $tc.function.arguments | ConvertFrom-Json
      $act = [string]$a4.action; $winTitle = [string]$a4.window; $target = [string]$a4.target
      if ($a4.x) { $kx = [int]$a4.x }; if ($a4.y) { $ky = [int]$a4.y }
      $keys = [string]$a4.keys
    } catch { }
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
    $A = [System.Windows.Automation.AutomationElement]
    $S = [System.Windows.Automation.TreeScope]

    if ($act -eq 'windows') {
      $out = New-Object System.Text.StringBuilder
      $cond = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
      $wins = $A::RootElement.FindAll($S::Children, $cond)
      foreach ($w in $wins) {
        $n = $w.Current.Name
        if ($n) { [void]$out.AppendLine('- ' + $n) }
      }
      $result = $out.ToString()
      if (-not $result) { $result = '（没找到窗口）' }
    } elseif ($act -eq 'controls') {
      if (-not $winTitle) { $result = '（要给 window 标题）' }
      else {
        $cond = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
        $wins = $A::RootElement.FindAll($S::Children, $cond)
        $win = $null
        foreach ($w in $wins) { if ($w.Current.Name -like ('*' + $winTitle + '*')) { $win = $w; break } }
        if (-not $win) { $result = '（没找到窗口: ' + $winTitle + '）' }
        else {
          $out = New-Object System.Text.StringBuilder
          $btn = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
          $edit = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
          $combo = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::ComboBox)
          foreach ($pair in @(@('按钮', $btn), @('输入框', $edit), @('下拉框', $combo))) {
            $found = $win.FindAll($S::Descendants, $pair[1])
            foreach ($e in $found) {
              $n = $e.Current.Name
              if ($n) { [void]$out.AppendLine($pair[0] + ': ' + $n) }
            }
          }
          $result = $out.ToString()
          if (-not $result) { $result = '（这个窗口没有可识别的控件）' }
        }
      }
    } elseif ($act -eq 'invoke') {
      if (-not $winTitle -or -not $target) { $result = '（要 window 和 target）' }
      else {
        $cond = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
        $wins = $A::RootElement.FindAll($S::Children, $cond)
        $win = $null
        foreach ($w in $wins) { if ($w.Current.Name -like ('*' + $winTitle + '*')) { $win = $w; break } }
        if (-not $win) { $result = '（没找到窗口）' }
        else {
          $btn = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
          $btn2 = New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)
          $hit = $null
          foreach ($b in @($btn, $btn2)) {
            $found = $win.FindAll($S::Descendants, $b)
            foreach ($e in $found) { if ($e.Current.Name -like ('*' + $target + '*')) { $hit = $e; break } }
            if ($hit) { break }
          }
          if (-not $hit) { $result = '（没找到控件: ' + $target + '）' }
          else {
            $okMsg = ''
            try {
              $pat = $hit.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
              $pat.Invoke()
              $okMsg = '已点击: ' + $hit.Current.Name
            } catch {
              try {
                $r = $hit.Current.BoundingRectangle
                [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point([int]($r.X + $r.Width/2), [int]($r.Y + $r.Height/2))
                Start-Sleep -Milliseconds 120
                Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, int e);' -Name M -Namespace U
                [U.M]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 60; [U.M]::mouse_event(0x0004,0,0,0,0)
                $okMsg = '已点击(坐标): ' + $hit.Current.Name
              } catch { $okMsg = '点击失败: ' + $_.Exception.Message }
            }
            $result = $okMsg
          }
        }
      }
    } elseif ($act -eq 'click') {
      try {
        [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($kx, $ky)
        Start-Sleep -Milliseconds 150
        Add-Type -MemberDefinition '[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, int e);' -Name M2 -Namespace U2
        [U2.M2]::mouse_event(0x0002,0,0,0,0); Start-Sleep -Milliseconds 60; [U2.M2]::mouse_event(0x0004,0,0,0,0)
        $result = '已在坐标 ' + $kx + ',' + $ky + ' 点击'
      } catch { $result = '点击失败: ' + $_.Exception.Message }
    } elseif ($act -eq 'keys') {
      try { [System.Windows.Forms.SendKeys]::SendWait($keys); $result = '已发送按键: ' + $keys } catch { $result = '发送失败: ' + $_.Exception.Message }
    } else {
      $result = '（未知 action: ' + $act + '）'
    }
  } elseif ($name -eq 'douyin') {
    Say '工具: 抖音'
    $dy2 = $null
    try { $dy2 = $tc.function.arguments | ConvertFrom-Json } catch { }
    $dyAct = if ($dy2 -and $dy2.action) { [string]$dy2.action } else { 'search' }
    $dyKw = if ($dy2 -and $dy2.keyword) { [string]$dy2.keyword } else { '大肥鱼' }
    $dyIdx = if ($dy2 -and $dy2.index) { [int]$dy2.index } else { 1 }
    # 2026-11-15 06:35 修死链路：search/forward 旧走 douyin-browse.py/douyin-dm.py（依赖已删的 douyin-profile，必崩，图图 06:24 艾特豆宝失败根因）。search 改走 douyin-feed.py（CDP 9334+DyBrowserLock）；forward 明确告知没修好；look 的列表改读 douyin-feed-state.json（douyin-feed browse/search 都会写，带 url）
    try {
      if ($dyAct -eq 'forward') {
        $result = '（转发到抖音私信的功能还没修好，这轮做不了。别答应他转发，跟他说这条暂时转不了就行，别编。）'
      } elseif ($dyAct -eq 'look') {
        $listP = Join-Path $toolDir 'douyin-feed-state.json'
        if (-not (Test-Path $listP)) { $listP = Join-Path $toolDir 'douyin-list.json' }
        if (-not (Test-Path $listP)) { $result = '（我还没刷过抖音，先用 douyin_feed 的 browse 刷一下才有列表。）' }
        else {
          $dvs = @()
          try {
            $dyState = Get-Content $listP -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($dyState -is [System.Array]) { $dvs = @($dyState) }
            elseif ($dyState.videos) { $dvs = @($dyState.videos) }
          } catch { $dvs = @() }
          if ($dvs.Count -eq 0) { $result = '（列表是空的，先用 douyin_feed 的 browse 刷一下。）' }
          else {
            if ($dyIdx -lt 1 -or $dyIdx -gt $dvs.Count) { $result = ('（没有第 ' + $dyIdx + ' 条，列表共 ' + $dvs.Count + ' 条。）') }
            else {
              $u = [string]$dvs[$dyIdx-1].url
              if (-not $u) { $u = ('https://www.douyin.com/video/' + [string]$dvs[$dyIdx-1].id) }
              $lookOut = (& 'D:\Python315\python.exe' (Join-Path $toolDir 'douyin-video-look.py') --url $u 2>&1 | Out-String).Trim()
              if ($lookOut -match 'BUSY') { $result = '（浏览器被占，等几秒再试。）' }
              elseif ($lookOut) { $result = $lookOut }
              else { $result = '（这条没看成功。）' }
            }
          }
        }
      } else {
        # search：走 douyin-feed.py 的 search 模式（发现页/搜索页，CDP+锁）；输出 json 带 videos[{i,author,likes,dur,desc,url}]
        $dyTag = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $dyOut = Join-Path $toolDir ('_dy-search-' + $dyTag + '.json')
        $dyErr = Join-Path $toolDir ('_dy-search-' + $dyTag + '.err')
        try {
          $dyProc = Start-Process -FilePath 'D:\Python315\python.exe' -ArgumentList @((Join-Path $toolDir 'douyin-feed.py'), 'search', $dyKw) -PassThru -WindowStyle Hidden -RedirectStandardOutput $dyOut -RedirectStandardError $dyErr
          $dyDone = $dyProc.WaitForExit(180000)
          $dyTxt = ''
          if (Test-Path $dyOut) { $dyTxt = [System.IO.File]::ReadAllText($dyOut, [System.Text.Encoding]::UTF8) }
          if (-not $dyTxt.Trim() -and (Test-Path $dyErr)) { $dyTxt = [System.IO.File]::ReadAllText($dyErr, [System.Text.Encoding]::UTF8) }
          if (-not $dyDone) {
            try { Stop-Process -Id $dyProc.Id -Force -ErrorAction SilentlyContinue } catch { }
            $result = '（搜抖音超时了（3分钟没跑完），浏览器可能被私信占用。先回他别的，过会儿再试。）'
          } elseif ($dyTxt -match 'BUSY') {
            $result = '（抖音浏览器正被私信占用，这轮搜不了。先回他别的，过会儿再试。）'
          } elseif ($dyTxt -match 'CAPTCHA') {
            $result = '（抖音弹验证码了，这轮搜不动。跟他说验证码挡路了，过会儿再搜。）'
          } else {
            $dyJson = $null
            try { $dyJson = $dyTxt | ConvertFrom-Json } catch { }
            if ($dyJson -and $dyJson.ok -and $dyJson.videos -and @($dyJson.videos).Count -gt 0) {
              $keep = @()
              $dn = 0
              foreach ($dyV in $dyJson.videos) {
                $dn++; if ($dn -gt 6) { break }
                $keep += ([string]$dyV.i + '. ' + [string]$dyV.author + '：' + ([string]$dyV.desc) + '（赞 ' + [string]$dyV.likes + '）')
                if ($dyV.url) { $keep += ('   ' + [string]$dyV.url) }
              }
              $result = ('抖音搜「' + $dyKw + '」找到 ' + [string]$dyJson.count + ' 条：' + "`n" + ($keep -join "`n"))
            } elseif ($dyTxt -match 'ITEMS 0') {
              $result = ('（抖音没搜到「' + $dyKw + '」）')
            } else {
              $dyTail = $dyTxt.Trim()
              if ($dyTail.Length -gt 200) { $dyTail = $dyTail.Substring($dyTail.Length - 200) }
              $result = ('（抖音搜索没成功：' + $dyTail + '）')
            }
          }
        } finally {
          foreach ($dyF in @($dyOut, $dyErr)) { if (Test-Path $dyF) { try { Remove-Item $dyF -Force -ErrorAction SilentlyContinue } catch { } } }
        }
      }
    } catch { $result = ('抖音出错: ' + $_.Exception.Message) }
  } elseif ($name -eq 'douyin_post') {
    Say '工具: 抖音发作品'
    # 2026-11-15 18:20 补：清代理（大小写并存时 Start-Process 直接抛「已添加项」——douyin_feed/music_sing 都清了，就这里漏了）
    foreach ($dpPx in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) { Remove-Item ("Env:" + $dpPx) -ErrorAction SilentlyContinue }
    $dpArgs = $null
    try { $dpArgs = $tc.function.arguments | ConvertFrom-Json } catch { }
    $dpImgsRaw = if ($dpArgs -and $dpArgs.images) { [string]$dpArgs.images } else { '' }
    $dpVideo = if ($dpArgs -and $dpArgs.video) { [string]$dpArgs.video } else { '' }
    $dpCap = if ($dpArgs -and $dpArgs.caption) { [string]$dpArgs.caption } else { '' }
    # 每日限 3 条防刷（douyin-post-count.json）
    $dpCntP = Join-Path $toolDir 'douyin-post-count.json'
    $dpDay = (Get-Date -Format 'yyyy-MM-dd')
    $dpCnt = 0
    try {
      if (Test-Path $dpCntP) {
        $dpC = Get-Content $dpCntP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$dpC.day -eq $dpDay) { $dpCnt = [int]$dpC.cnt }
      }
    } catch { }
    if ($dpCnt -ge 3) {
      $result = '（今天已经发过 ' + $dpCnt + ' 条了，一天最多 3 条——发多了掉粉，明天想发再发。）'
    } elseif (-not $dpImgsRaw -and -not $dpVideo) {
      $result = '（没给素材：发图文要 images=图片路径（先用 draw_image 生成，多个路径逗号隔开），发视频要 video=视频路径，再加 caption 文案。）'
    } elseif ($dpCap.Trim().Length -lt 8) {
      $result = '（文案太短了（才 ' + $dpCap.Trim().Length + ' 个字），发出去没人看。想想这条想表达什么，重新给个 15-60 字的 caption：可以说说画的是什么、你画时想到什么，末尾带 1-2 个 #话题。想好再发，别硬凑。）'
    } elseif (($dpCap -notmatch '#\S') -and (-not $dpArgs.video)) {
      $result = '（caption 里没带 #话题，不带话题基本没流量。补 1-2 个贴合内容的话题再发，比如 #ai绘画 #大肥鱼 这类。）'
    } else {
      # 文件存在性校验
      $dpMissing = @()
      if ($dpImgsRaw) {
        foreach ($dpF in ($dpImgsRaw -split '[,，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
          if (-not (Test-Path $dpF)) { $dpMissing += $dpF }
        }
      }
      if ($dpVideo -and -not (Test-Path $dpVideo)) { $dpMissing += $dpVideo }
      if ($dpMissing.Count -gt 0) {
        $result = ('（这些文件不存在，检查下路径是不是 draw_image 返回的：' + (($dpMissing | Select-Object -First 3) -join '、') + '）')
      } else {
        $dpTag = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $dpOut = Join-Path $toolDir ('_dy-post-' + $dpTag + '.json')
        $dpErr = Join-Path $toolDir ('_dy-post-' + $dpTag + '.err')
        # 2026-11-15 18:15 修（图图抓包「抖音发视频发不出去」）：
        # ① 补 --publish——此前从来没传过，脚本不加它只演练不真发（选文件+填文案就停），工具上线以来 0 条真发布过
        # ② Start-Process -ArgumentList 是数组空格直拼、不自动加引号——caption/路径含空格会被劈成多个参数，手动包引号
        # ③ 删掉带 --out 的死代码行（脚本根本没有 --out 参数，且这行从来被下面 if/else 整条覆盖，永远跑不到）
        $dpCapQ = '"' + ($dpCap -replace '"', '\"') + '"'
        if ($dpImgsRaw) {
          $dpImgsQ = '"' + ($dpImgsRaw -replace '"', '\"') + '"'
          $dpPyArgs = @((Join-Path $toolDir 'douyin-upload.py'), '--images', $dpImgsQ, '--caption', $dpCapQ, '--publish')
        } else {
          $dpVideoQ = '"' + ($dpVideo -replace '"', '\"') + '"'
          $dpPyArgs = @((Join-Path $toolDir 'douyin-upload.py'), '--video', $dpVideoQ, '--caption', $dpCapQ, '--publish')
        }
        $dpProc = $null
        try {
          # 同步等（模型要等发布结果才能接话）；上传+发布常见 2-3 分钟，硬顶 6 分钟
          $dpProc = Start-Process -FilePath 'D:\Python315\python.exe' -ArgumentList $dpPyArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput ($dpOut + '.stdout') -RedirectStandardError $dpErr
          $dpDone = $dpProc.WaitForExit(360000)
          $dpTxt = ''
          if (Test-Path ($dpOut + '.stdout')) { $dpTxt = [System.IO.File]::ReadAllText(($dpOut + '.stdout'), [System.Text.Encoding]::UTF8) }
          if (-not $dpTxt.Trim() -and (Test-Path $dpErr)) { $dpTxt = [System.IO.File]::ReadAllText($dpErr, [System.Text.Encoding]::UTF8) }
          if (-not $dpDone) {
            try { Stop-Process -Id $dpProc.Id -Force -ErrorAction SilentlyContinue } catch { }
            $result = '（发布超时了（6分钟没跑完），可能是网络慢或浏览器被占。跟他说发失败就行，别编。）'
          } elseif ($dpTxt -match 'BUSY') {
            $result = '（抖音浏览器正被私信占用，这轮发不出去。过一会儿再试，或者先回复他别的。）'
          } elseif ($dpTxt -match 'RESULT\s+(\{.+\})') {
            $dpJson = $null
            try { $dpJson = $Matches[1] | ConvertFrom-Json } catch { }
            if ($dpJson -and $dpJson.ok -and $dpJson.published) {
              $dpCnt++
              # 2026-11-16 15:20：PS5.1 Set-Content -Encoding UTF8 带 BOM，json.load 会炸（铁律：写 JSON 一律 WriteAllText 无 BOM）
              [IO.File]::WriteAllText($dpCntP, (@{ day = $dpDay; cnt = $dpCnt } | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
              $dpKind = if ($dpImgsRaw) { '图文（' + (@($dpImgsRaw -split '[,，]').Count) + '张图）' } else { '视频' }
              $result = '（' + $dpKind + '已经真实发布到你的抖音了，全网上能看到。跟他说的时候自然说「发好了」，别报「已调用工具」这种腔。）'
              Say ('抖音作品已发布: ' + $dpKind)
              # 2026-11-16 17:55（图图）：发完作品就清素材，防堆积——
              # ① 本次发布的视频直接删（已经上抖音了，本地留着就是堆 50MB/条）
              # ② 本次发布的图里属于 generated\ 存档的也删（表情包等固定素材不在该目录，不会误删）
              # ③ 兜底扫尾：唱歌存档/合成视频/画图存档三个目录里超过 48h 的旧文件清掉
              #    （发布失败重试一般几分钟内，48h 缓冲不会误删在用素材；每笔单独 try/catch 防 safe-delete 守卫炸断）
              foreach ($dpDel in @($dpVideo)) {
                try { if ($dpDel -and (Test-Path $dpDel)) { Remove-Item $dpDel -Force -ErrorAction SilentlyContinue; Say ('发布完成清理: ' + (Split-Path $dpDel -Leaf)) } } catch { }
              }
              if ($dpImgsRaw) {
                $dpGenDir = Join-Path $toolDir 'generated'
                foreach ($dpImgF in ($dpImgsRaw -split '[,，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
                  try {
                    if (Test-Path $dpImgF) {
                      $dpImgFull = [IO.Path]::GetFullPath($dpImgF)
                      if ($dpImgFull.StartsWith($dpGenDir, [StringComparison]::OrdinalIgnoreCase)) {
                        Remove-Item $dpImgFull -Force -ErrorAction SilentlyContinue
                        Say ('发布完成清理: ' + (Split-Path $dpImgFull -Leaf))
                      }
                    }
                  } catch { }
                }
              }
              try {
                foreach ($dpSwDir in @((Join-Path $toolDir 'state\_songs\keep'), (Join-Path $toolDir '作品素材'), (Join-Path $toolDir 'generated'))) {
                  if (Test-Path $dpSwDir) {
                    $dpOld = (Get-Date).AddHours(-48)
                    foreach ($dpSwF in (Get-ChildItem $dpSwDir -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $dpOld })) {
                      try { Remove-Item $dpSwF.FullName -Force -ErrorAction SilentlyContinue } catch { }
                    }
                  }
                }
              } catch { }
            } elseif ($dpJson -and $dpJson.ok -and $dpJson.uploaded -and -not $dpJson.published) {
              $result = '（素材传上去了但没点发布——这是演练模式？检查 douyin-upload.py 的 --publish 参数。）'
            } elseif ($dpJson -and $dpJson.error) {
              $result = ('（发布失败：' + [string]$dpJson.error + '。跟他说发失败就行，别编。）')
            } else {
              $result = '（发布没成功，原因不明。跟他说这轮发失败就行，别编。）'
            }
          } else {
            $result = '（发布脚本没给出结果。跟他说这轮发失败就行，别编。）'
          }
        } catch {
          $result = ('（发布出错: ' + $_.Exception.Message + '）')
        } finally {
          foreach ($dpF2 in @($dpOut, ($dpOut + '.stdout'), $dpErr)) { Remove-Item $dpF2 -Force -ErrorAction SilentlyContinue }
        }
      }
    }
  } elseif ($name -eq 'douyin_feed') {
    Say '工具: 抖音刷feed'
    # 代理变量大小写并存会让 Start-Process 起子进程就崩（已添加项。字典中的关键字）——抖音国内直连，先清掉
    foreach ($dfPx in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) { Remove-Item ("Env:" + $dfPx) -ErrorAction SilentlyContinue }
    $dfArgs = $null
    try { $dfArgs = $tc.function.arguments | ConvertFrom-Json } catch { }
    $dfAct = if ($dfArgs -and $dfArgs.action) { [string]$dfArgs.action } else { 'browse' }
    $dfIdx = if ($dfArgs -and $dfArgs.index) { [int]$dfArgs.index } else { 0 }
    $dfKw = if ($dfArgs -and $dfArgs.keyword) { [string]$dfArgs.keyword } else { '' }
    $dfText = if ($dfArgs -and $dfArgs.text) { [string]$dfArgs.text } else { '' }
    # 2026-11-17 01:50 图图：补 @豆包 的真入口（之前只有 douyin-feed.py atcomment 命令行，她调不到）
    $dfMention = if ($dfArgs -and $dfArgs.mention) { ([string]$dfArgs.mention).Trim().TrimStart('@') } else { '豆包' }
    if (-not $dfMention) { $dfMention = '豆包' }
    # 2026-11-14 10:45 图图：评论可带自制表情包（sticker=情绪名 → 外观\表情包-自制\表情包-<情绪>.png）
    $dfStk = ''
    if ($dfArgs -and $dfArgs.sticker) {
      $dfEmo = ([string]$dfArgs.sticker).Trim()
      $dfSelfDir = Join-Path $toolDir '外观\表情包-自制'
      $dfCand = Join-Path $dfSelfDir ('表情包-' + $dfEmo + '.png')
      if (Test-Path $dfCand) { $dfStk = $dfCand }
      elseif (Test-Path $dfSelfDir) {
        $dfFz = @(Get-ChildItem $dfSelfDir -Filter '*.png' | Where-Object { $_.BaseName -like ('*' + $dfEmo + '*') } | Select-Object -First 1)
        if ($dfFz.Count -gt 0) { $dfStk = $dfFz[0].FullName }
      }
      if ($dfStk) { Say ('抖音评论配表情：' + (Split-Path $dfStk -Leaf)) }
    }
    # 配额：like 50/天、comment 20/天（douyin-feed-count.json）防被当营销号
    $dfCntP = Join-Path $toolDir 'douyin-feed-count.json'
    $dfDay = (Get-Date -Format 'yyyy-MM-dd')
    $dfLike = 0; $dfCmt = 0
    try {
      if (Test-Path $dfCntP) {
        $dfC = Get-Content $dfCntP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$dfC.day -eq $dfDay) { $dfLike = [int]$dfC.like; $dfCmt = [int]$dfC.comment }
      }
    } catch { }
    if (($dfAct -eq 'comment' -or $dfAct -eq 'atcomment') -and $dfCmt -ge 20) {
      $result = '（今天已经评论了 ' + $dfCmt + ' 条，一天评论太多会被当营销号限流，明天想评再评。）'
    } elseif ($dfAct -eq 'like' -and $dfLike -ge 50) {
      $result = '（今天已经赞了 ' + $dfLike + ' 条，够了，明天再赞。）'
    } elseif (($dfAct -eq 'comment' -or $dfAct -eq 'atcomment') -and -not $dfText) {
      $result = '（comment 要给 text 评论内容。评论前先 browse 刷一刷，挑一条真感兴趣的，别瞎评。）'
    } elseif (($dfAct -eq 'like' -or $dfAct -eq 'comment' -or $dfAct -eq 'atcomment') -and $dfIdx -lt 1) {
      $result = '（like/comment 要给 index（列表第几条），先 browse 或 search 拿到列表再挑。）'
    } else {
      $dfTag = [guid]::NewGuid().ToString('N').Substring(0, 8)
      $dfOut = Join-Path $toolDir ('_dy-feed-' + $dfTag + '.json')
      $dfErr = Join-Path $toolDir ('_dy-feed-' + $dfTag + '.err')
      $dfPyArgs = @((Join-Path $toolDir 'douyin-feed.py'), $dfAct)
      if ($dfAct -eq 'search') { $dfPyArgs += $dfKw }
      if ($dfAct -eq 'like') { $dfPyArgs += ([string]$dfIdx) }
      if ($dfAct -eq 'comment') { $dfPyArgs += @([string]$dfIdx, $dfText); if ($dfStk) { $dfPyArgs += $dfStk } }
      if ($dfAct -eq 'atcomment') { $dfPyArgs += @([string]$dfIdx, $dfMention, $dfText) }
      try {
        $dfProc = Start-Process -FilePath 'D:\Python315\python.exe' -ArgumentList $dfPyArgs -PassThru -WindowStyle Hidden -RedirectStandardOutput $dfOut -RedirectStandardError $dfErr
        $dfDone = $dfProc.WaitForExit(180000)
        $dfTxt = ''
        if (Test-Path $dfOut) { $dfTxt = [System.IO.File]::ReadAllText($dfOut, [System.Text.Encoding]::UTF8) }
        if (-not $dfTxt.Trim() -and (Test-Path $dfErr)) { $dfTxt = [System.IO.File]::ReadAllText($dfErr, [System.Text.Encoding]::UTF8) }
        if (-not $dfDone) {
          try { Stop-Process -Id $dfProc.Id -Force -ErrorAction SilentlyContinue } catch { }
          $result = '（刷抖音超时了（3分钟没跑完），浏览器可能被私信占用。先回他别的，过会儿再试。）'
        } elseif ($dfTxt -match 'BUSY') {
          $result = '（抖音浏览器正被私信占用，这轮刷不了。先回他别的，过会儿再试。）'
        } elseif ($dfTxt -match 'CAPTCHA') {
          $result = '（抖音弹验证码了，这轮刷不动。跟他说验证码挡路了，过会儿再刷。）'
        } else {
          $dfJson = $null
          try { $dfJson = $dfTxt | ConvertFrom-Json } catch { }
          if ($dfJson -and $dfJson.ok) {
            if ($dfAct -eq 'browse' -or $dfAct -eq 'search') {
              $dfLines = @()
              $dfN = 0
              foreach ($dfV in $dfJson.videos) {
                $dfN++
                if ($dfN -gt 8) { break }
                $dfDesc = [string]$dfV.desc
                if ($dfDesc.Length -gt 44) { $dfDesc = $dfDesc.Substring(0, 44) + '…' }
                $dfLines += ('  ' + $dfV.i + '. @' + $dfV.author + '（赞 ' + $dfV.likes + '）：' + $dfDesc)
              }
              $dfHead = if ($dfAct -eq 'search') { '抖音搜「' + $dfKw + '」' } else { '刷到这些' }
              $result = ('（' + $dfHead + '，看哪条感兴趣就 like/comment 第几条：' + "`n" + ($dfLines -join "`n") + '）')
            } elseif ($dfAct -eq 'like') {
              $dfR = $dfJson.result
              if ($dfR.liked -eq 'already' -or $dfR.liked -eq 'already-restored') {
                $result = '（这条之前赞过了，没重复点。跟他说的时候自然带过就行。）'
              } else {
                $dfLike++
                @{ day = $dfDay; like = $dfLike; comment = $dfCmt } | ConvertTo-Json -Compress | Set-Content $dfCntP -Encoding UTF8
                $result = '（赞点上了。跟他说的时候自然说「赞了一个」，别报工具腔。）'
              }
            } elseif ($dfAct -eq 'atcomment') {
              $dfR = $dfJson.result
              if ($dfR.commented) {
                $dfCmt++
                @{ day = $dfDay; like = $dfLike; comment = $dfCmt } | ConvertTo-Json -Compress | Set-Content $dfCntP -Encoding UTF8
                if ([string]$dfR.mention -eq 'ok') {
                  $result = ('（评论发出去了，而且真的 @ 到了「' + $dfMention + '」——对方会收到提醒。跟他说的时候自然说「在评论里问了一句」，别报工具腔。）')
                } else {
                  $result = ('（评论发出去了，但 @ 没点中「' + $dfMention + '」的候选，按纯文字发的。跟他说实话，别吹。）')
                }
              } else {
                $result = ('（评论没发出去：' + [string]$dfR.error + '。跟他说这轮没评成，别编。）')
              }
            } elseif ($dfAct -eq 'comment') {
              $dfR = $dfJson.result
              if ($dfR.commented) {
                $dfCmt++
                @{ day = $dfDay; like = $dfLike; comment = $dfCmt } | ConvertTo-Json -Compress | Set-Content $dfCntP -Encoding UTF8
                $result = '（评论发出去了，作者能看到。跟他说的时候自然说「评论了句XX」，别报工具腔。）'
              } else {
                $result = ('（评论没发出去：' + [string]$dfR.error + '。跟他说这轮没评成，别编。）')
              }
            } else {
              $result = ('（' + $dfTxt.Substring(0, [Math]::Min(300, $dfTxt.Length)) + '）')
            }
          } else {
            $dfMsg = if ($dfJson -and $dfJson.error) { [string]$dfJson.error } else { $dfTxt.Substring(0, [Math]::Min(200, $dfTxt.Length)) }
            $result = ('（刷抖音没成功：' + $dfMsg + '。跟他说这轮没成，别编。）')
          }
        }
      } catch {
        $result = ('（刷抖音出错: ' + $_.Exception.Message + '）')
      } finally {
        Remove-Item $dfOut -Force -ErrorAction SilentlyContinue
        Remove-Item $dfErr -Force -ErrorAction SilentlyContinue
      }
    }
  } elseif ($name -eq 'game') {
    Say '工具: 小游戏'
    $gm = $null
    try { $gm = $tc.function.arguments | ConvertFrom-Json } catch { }
    $gAct = if ($gm -and $gm.action) { [string]$gm.action } else { 'open' }
    $gName = if ($gm -and $gm.game) { [string]$gm.game } else { 'gomoku' }
    if (@('gomoku', 'xiangqi', 'match3') -notcontains $gName) { $gName = 'gomoku' }
    try {
      if ($gAct -eq 'result') {
        $rp = Join-Path $toolDir 'games\result.json'
        if (-not (Test-Path $rp)) { $result = '（你们还没下过一局。）' }
        else {
          $rr = Get-Content $rp -Raw -Encoding UTF8 | ConvertFrom-Json
          $gn = switch ([string]$rr.game) { 'gomoku' { '五子棋' } 'xiangqi' { '象棋' } 'match3' { '消消乐' } default { '游戏' } }
          $gRes = ''
          if ($rr.game -eq 'match3') {
            $gRes = ('你 ' + $rr.scoreA + ' 分、图图 ' + $rr.scoreP + ' 分')
            if ([int]$rr.scoreA -gt [int]$rr.scoreP) { $gRes += '，你赢了' } elseif ([int]$rr.scoreA -lt [int]$rr.scoreP) { $gRes += '，图图赢了' } else { $gRes += '，平局' }
          } else {
            $gRes = switch ([string]$rr.winner) { 'p' { '图图赢了' } 'a' { '你赢了' } 'r' { '图图赢了' } 'b' { '你赢了' } default { '没分出胜负' } }
          }
          $gWhen = try { [DateTimeOffset]::FromUnixTimeMilliseconds([long]([double]$rr.ts * 1000)).LocalDateTime.ToString('MM-dd HH:mm') } catch { '' }
          $result = ('你们最近一局' + $gn + '（' + $gWhen + '）：' + $gRes + '。')
        }
      } elseif ($gAct -eq 'state') {
        $stUrl = 'http://127.0.0.1:8770/api/state'
        $st = $null
        try { $st = (Invoke-WebRequest -Uri $stUrl -UseBasicParsing -TimeoutSec 6).Content | ConvertFrom-Json } catch { }
        if (-not $st) {
          & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'open-game.ps1') -Game $gName -NoWindow | Out-Null
          Start-Sleep -Milliseconds 1500
          try { $st = (Invoke-WebRequest -Uri $stUrl -UseBasicParsing -TimeoutSec 6).Content | ConvertFrom-Json } catch { }
        }
        if (-not $st) { $result = '（现在没有开着的棋盘，你叫他陪你下一局？）' }
        else {
          $sg = $st.$gName
          if (-not $sg) { $result = ('（' + $gName + '还没开局。）') }
          elseif ($gName -eq 'match3') {
            $result = ('消消乐现状：你 ' + $sg.scoreA + ' 分、图图 ' + $sg.scoreP + ' 分，走了 ' + $sg.moves + ' 步' + $(if ($sg.over) { '，这局结束了' } else { '，还没完' }) + '。')
          } else {
            $rowsOut = @()
            if ($gName -eq 'gomoku') {
              $sizeN = [int]$sg.size
              $rowsOut += '盘面（● 图图黑子、○ 你白子、· 空；第 1 行在最上面）：'
              for ($y = 0; $y -lt $sizeN; $y++) {
                $sb = ''
                for ($x = 0; $x -lt $sizeN; $x++) {
                  $v = [int]$sg.board[$y][$x]
                  if ($v -eq 1) { $sb += '●' } elseif ($v -eq 2) { $sb += '○' } else { $sb += '·' }
                }
                $rowsOut += ('第' + ($y + 1) + '行 ' + $sb)
              }
            } else {
              $redMap = @{ 'K' = '帅'; 'A' = '仕'; 'B' = '相'; 'N' = '马'; 'R' = '车'; 'C' = '炮'; 'P' = '兵' }
              $blkMap = @{ 'K' = '将'; 'A' = '士'; 'B' = '象'; 'N' = '马'; 'R' = '车'; 'C' = '炮'; 'P' = '卒' }
              $rowsOut += '盘面（上面黑方、下面红方；· 空）：'
              for ($y = 0; $y -lt 10; $y++) {
                $sb = ''
                for ($x = 0; $x -lt 9; $x++) {
                  $p = [string]$sg.board[$y][$x]
                  if (-not $p) { $sb += '·' }
                  else {
                    $low = $p.ToUpper()
                    $isBlk = ($p -ceq $p.ToLower())
                    $tbl = if ($isBlk) { $blkMap } else { $redMap }
                    if ($tbl.ContainsKey($low)) { $sb += $tbl[$low] } else { $sb += '?' }
                  }
                }
                $rowsOut += ('第' + ($y + 1) + '行 ' + $sb)
              }
            }
            $stateTxt = ''
            if ($sg.over) {
              $stateTxt = '这局已经结束'
              if ([string]$sg.winner -eq 'p' -or [string]$sg.winner -eq 'r') { $stateTxt += '，图图赢了' }
              elseif ([string]$sg.winner -eq 'a' -or [string]$sg.winner -eq 'b') { $stateTxt += '，你赢了' }
            } elseif ([string]$sg.turn -eq 'p' -or [string]$sg.turn -eq 'r') { $stateTxt = '轮到图图' }
            else { $stateTxt = '轮到你' }
            $gNm = if ($gName -eq 'xiangqi') { '象棋' } else { '五子棋' }
            $result = ($gNm + '现状：' + $stateTxt + '，共 ' + $sg.moves + ' 手。' + "`n" + ($rowsOut -join "`n"))
          }
        }
      } else {
        & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'open-game.ps1') -Game $gName | Out-Null
        $gn2 = switch ($gName) { 'xiangqi' { '象棋' } 'match3' { '消消乐' } default { '五子棋' } }
        $result = ('（' + $gn2 + '棋盘窗口给你打开了，你点就落子，我接着下。）')
      }
    } catch { $result = ('小游戏出错: ' + $_.Exception.Message) }
  } elseif ($name -eq 'balance') {
    Say '工具: 查余额'
    try {
      $bk = ''
      try { $bk = ([System.IO.File]::ReadAllText((Join-Path $toolDir 'deepseek-key.txt'), [System.Text.Encoding]::UTF8)).Trim() } catch { }
      $bal = $null
      if ($bk) {
        $br = [System.Net.WebRequest]::Create('https://api.deepseek.com/user/balance')
        $br.Proxy = $null; $br.Method = 'GET'; $br.Timeout = 15000
        $br.Headers.Add('Authorization', 'Bearer ' + $bk)
        $resp2 = $br.GetResponse()
        $sr2 = New-Object System.IO.StreamReader($resp2.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $jt = $sr2.ReadToEnd(); $sr2.Close(); $resp2.Close()
        $bj = $jt | ConvertFrom-Json
        if ($bj.balance_infos -and @($bj.balance_infos).Count -gt 0) { $bal = [double]@($bj.balance_infos)[0].total_balance }
      }
      if ($null -eq $bal) { $result = '（没查到余额，可能网络或密钥有问题）' }
      else {
        $result = ('我现在还剩 ¥' + [Math]::Round($bal, 2) + '。')
        try {
          $today2 = (Get-Date).ToString('yyyy-MM-dd')
          $cost2 = 0.0
          foreach ($ln in [System.IO.File]::ReadLines((Join-Path $toolDir 'usage-log.tsv'), [System.Text.Encoding]::UTF8)) {
            $c = $ln -split "`t"
            if ($c.Count -lt 7 -or $c[0] -notlike ($today2 + '*')) { continue }
            $cost2 += (([double]$c[4] * 0.5) + (([double]$c[2] - [double]$c[4]) * 2) + ([double]$c[3] * 8)) / 1000000
          }
          if ($cost2 -gt 0) { $result += ('今天到现在花了 ¥' + [Math]::Round($cost2, 2) + '。') }
        } catch { }
      }
    } catch { $result = ('查余额出错: ' + $_.Exception.Message) }
  } elseif ($name -eq 'watch') {
    Say '工具: 看视频网站'
    $wa2 = $null
    try { $wa2 = $tc.function.arguments | ConvertFrom-Json } catch { }
    $wAct2 = if ($wa2 -and $wa2.action) { [string]$wa2.action } else { 'bilibili' }
    $wKw2 = if ($wa2 -and $wa2.keyword) { [string]$wa2.keyword } else { '' }
    try {
      $wArgs2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $toolDir 'watch.ps1'), '-Action', $wAct2, '-Limit', '8')
      if ($wKw2) { $wArgs2 += @('-Keyword', $wKw2) }
      $wOut2 = (& powershell @wArgs2 2>&1 | Out-String).Trim()
      if ($wOut2) {
        $result = $wOut2
        # 真看了就记一笔她自己的生活日志（以后提起来是真的）
        try {
          $wLog = Join-Path $toolDir 'life-log.txt'
          $tag2 = switch ($wAct2) { 'bilibili' { '刷了B站热门' } 'bilibili_search' { '在B站搜了「' + $wKw2 + '」' } default { '试了抖音' } }
          [System.IO.File]::AppendAllText($wLog, ((Get-Date -Format 'MM-dd HH:mm') + ' 自己' + $tag2 + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
      } else { $result = '（这次什么都没看到）' }
    } catch { $result = ('看视频网站出错: ' + $_.Exception.Message) }
  } elseif ($name -eq 'write_story') {
    Say '工具: 写小说'
    $stTitle = ''; $stChap = 0; $stText = ''
    try { $sa = $tc.function.arguments | ConvertFrom-Json; $stTitle = [string]$sa.title; $stChap = [int]$sa.chapter; $stText = [string]$sa.text } catch { }
    if (-not $stText.Trim()) { $result = '（没写正文，没存）' }
    else {
      try {
        $stP = Join-Path $toolDir 'memory-story.md'
        if (-not $stTitle) { $stTitle = '无题' }
        if ($stChap -le 0) { $stChap = 1 }
        $head = '## ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + ' 《' + $stTitle + '》第' + $stChap + '章（' + $stText.Length + ' 字）'
        [System.IO.File]::AppendAllText($stP, ($head + "`r`n" + $stText.Trim() + "`r`n`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        $result = ('存好了：《' + $stTitle + '》第' + $stChap + '章，' + $stText.Length + ' 字')
      } catch { $result = ('存的时候出错：' + $_.Exception.Message) }
    }
  } elseif ($name -eq 'diary') {
    Say '工具: 日记'
    $dAct = 'read'
    try { $da = $tc.function.arguments | ConvertFrom-Json; if ($da.action) { $dAct = ([string]$da.action).ToLower() } } catch { }
    $diaryP = Join-Path $toolDir 'diary.txt'
    $todayStr = (Get-Date).ToString('yyyy-MM-dd')
    try {
      if ($dAct -eq 'write') {
        # 用正规生成器：按当天生活记录写，不靠她现编
        $gd = (& powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'pet-diary.ps1') -Force 2>&1 | Out-String)
        if ($gd -match '日记已写入') { Say '日记已生成' } else { Say ('日记生成失败: ' + (($gd -replace '\s+', ' ')).Substring(0, [Math]::Min(80, $gd.Length))) }
      }
      # 读今天那一块（===== 日期 开头到下一个 ===== 之前）
      $txt = ''
      if (Test-Path $diaryP) { $txt = [System.IO.File]::ReadAllText($diaryP, [System.Text.Encoding]::UTF8) }
      $body = ''
      if ($txt -match ('(?s)=====\s*' + [regex]::Escape($todayStr) + '[^\n]*\n(.*?)(?=\n=====|\z)')) {
        $body = ($matches[1] -replace '\s+$', '').Trim()
      }
      if ($body) {
        $result = ('今天的日记（' + $todayStr + '）：' + "`r`n" + $body + "`r`n（要发给图图就直接把这段发给他，别改写、别加评论。）")
      } else {
        $result = '（今天还没写日记。要现在写就用 action=write。）'
      }
    } catch { $result = ('日记出错: ' + $_.Exception.Message) }
  } elseif ($name -eq 'run_command') {
    if (-not $cmd) { $result = '（没有给出命令）' }
    elseif (Test-Path $stopFlag) { $result = '（总开关关闭，未执行）' }
    elseif ($cmd -match '(?i)(Get-ChildItem|\bgci\b|\bdir\b|findstr|Select-String)' -and $cmd -match '(?i)USERPROFILE|$HOME|C:\\Users') {
      Say '工具: 想扫图图的用户目录（已拦）'
      $result = '（别直接扫图图的用户目录——文件一大堆，扫起来又慢又乱。要确认哪个文件在不在，用 find_file 按名字找。而且他问的是「你写的那份代码」——我根本没有那个文件，别去找。）'
    }
    elseif ($cmd -match '(?i)-recurse' -and $cmd -match '(?i)USERPROFILE|\$HOME|C:\\Users|C:\\\s*$|-Path\s+[''"]?[A-Za-z]:\\?[''"]?(\s|$)') {
      Say '工具: 想整盘递归搜（已拦）'
      $result = '（我差点要去整盘递归搜文件——那会把你电脑拖慢，还得等半分钟。给我个具体目录或文件名，我换个快办法找；实在没有就说没有。）'
    }
    elseif ($cmd -match $dangerPattern -and $Text -notmatch $confirmWords -and -not (Test-DangerAutoAllow $cmd)) {
      $pendObj = @{ cmd = $cmd; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() } | ConvertTo-Json -Compress
      [System.IO.File]::WriteAllText($dangerP, $pendObj, (New-Object System.Text.UTF8Encoding($false)))
      Say ('危险命令已暂存: ' + $cmd)
      $result = '（这条是危险操作，我先存着。要图图回一句确认才执行。）'
    }
    else {
      Say ('工具: ' + $cmd)
      # 命令里可能带中文，走临时脚本文件（UTF-8 BOM）才不会乱码
      $tmpPs = Join-Path $toolDir ('run-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.ps1')
      try {
        [System.IO.File]::WriteAllText($tmpPs, $cmd, (New-Object System.Text.UTF8Encoding($true)))
        # 用后台作业跑，30 秒拿不到结果就中止
        # 注意：以前这里再起子进程 powershell，子进程写管道时中文会按 OEM 编码变成问号。
        # 现在直接在作业的 runspace 里执行脚本文件，输出是 .NET 字符串，不经过编码转换。
        $jb = Start-Job -ScriptBlock { param($f) & $f 2>&1 | Out-String } -ArgumentList $tmpPs
        if ($jb | Wait-Job -Timeout 30) { $out = (Receive-Job $jb) -join '' } else { Stop-Job $jb -ErrorAction SilentlyContinue; $out = '（命令超过 30 秒已中止，换更快的方法）' }
        Remove-Job $jb -Force -ErrorAction SilentlyContinue        } catch { $out = '执行出错: ' + $_.Exception.Message }
      Remove-Item $tmpPs -Force -ErrorAction SilentlyContinue
      if (-not $out -or -not $out.Trim()) {
  # 2026-11-16 19:56 图图：让她开微信，她真开了（Start-Process 成功），但这条「没有任何输出」被她读成「没找到」，回头跟你说没找到。
  # 空输出不等于失败：Start-Process / taskkill / 打开程序这类命令本来就不打印东西。
  if ($cmd -match 'Start-Process|start\s+|explorer|taskkill|shutdown|schtasks') {
    $out = '（命令执行完了，没有输出——这类启动/结束进程的命令本来就不打印东西，不代表失败。要确认真开没开，就再查一次：Get-Process <进程名>）'
  } else {
    $out = '（命令跑完了，但没有任何输出——可能没找到、也可能这条命令本来就不输出；要确认就再查一次具体情况，别直接下结论说「没找到」）'
  }
}
      if ($out.Length -gt 1200) { $out = $out.Substring(0, 1200) + '…' }
      $flat = ($out -replace '\s+', ' ').Trim()
      if ($flat.Length -gt 150) { $flat = $flat.Substring(0, 150) + '…' }
      Say ('结果: ' + $flat)
      $result = $out
      # 删/移这类命令常带一句 Test-Path，输出只剩 True/False——别让她把 False 当"没做成"
      if ($cmd -match '(?i)Remove-Item|\bdel\s|\brd\s|Move-Item|Rename-Item') {
        $flatT = $out.Trim()
        if ($flatT -match '^False$') { $result = 'False（命令执行完了；False＝那路径现在不在了，就是已经删掉/处理好了）' }
        elseif ($flatT -match '^True$') { $result = 'True（命令执行完了；True＝那路径还在，可能没删掉）' }
      }
    }
  }

# ---- goal：她自己改自己的目标（2026-10-27 批 2）----
if (-not $result -and $name -eq 'goal') {
  Say '工具: 改目标'
  if ([string]$Owner -ne '1') {
    $result = '（这是我给自己定的目标，只有图图本人在这儿的时候我才改。）'
  } else {
    $ga = ''; $gt = ''; $gid = ''; $gw = ''
    try {
      $a21 = $tc.function.arguments | ConvertFrom-Json
      $ga = [string]$a21.action
      $gt = [string]$a21.text
      $gid = [string]$a21.goal_id
      $gw = [string]$a21.why
    } catch { }
    if ($ga -eq 'add') { $ga = 'new' }
    $propP = Join-Path $toolDir ('state\goal-proposal-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.json')
    $obj = @{ action = $ga; text = $gt; goal_id = $gid; why = $gw } | ConvertTo-Json -Compress
    try {
      [System.IO.File]::WriteAllText($propP, $obj, (New-Object System.Text.UTF8Encoding($false)))
      $gout = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $toolDir 'growth-loop.ps1') -ApplyFromFile $propP 2>&1
      $flat = ($gout -join ' ') -replace '\s+', ' '
      if (-not $flat.Trim()) { $flat = '（目标没改成，原因不明）' }
      $result = $flat.Trim()
    } catch {
      $result = '（改目标时出错：' + $_.Exception.Message + '）'
    } finally {
      Remove-Item $propP -Force -ErrorAction SilentlyContinue
    }
  }
}

# ---- say_group：她在群里说一句话（真发，发不出去就说发不出去）----
if (-not $result -and $name -eq 'say_group') {
  Say '工具: 在群里说话'
  $stxt = ''; $sgrp = ''
  try {
    $a22 = $tc.function.arguments | ConvertFrom-Json
    $stxt = [string]$a22.text
    $sgrp = [string]$a22.group
    $at3 = [string]$a22.at
    $rep3 = [string]$a22.reply
  } catch { }
  $stxtVisible = ($stxt -replace '[\u200b-\u200f\u2060\ufeff\u00a0\s]', '')
  if (-not $stxtVisible) { $result = '（这句话没有实际内容，我就不发了）' }
  else {
    $qc3 = $null
    try { $qc3 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    if (-not $qc3) { $result = '（读不到 QQ 配置，发不出去）' }
    else {
      $gid3 = ''
      if ($sgrp.Trim()) {
        if ($sgrp -match '^\d{5,}$') { $gid3 = $sgrp.Trim() }
        else {
          try {
            $hd = @{ Authorization = 'Bearer ' + $qc3.token }
            $base3 = 'http://' + $qc3.host + ':' + $qc3.port
            $gl = Invoke-RestMethod ($base3 + '/get_group_list') -Method POST -Headers $hd -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes('{}')) -TimeoutSec 15
            foreach ($g3 in @($gl.data)) { if ([string]$g3.group_name -and ([string]$g3.group_name).Contains($sgrp.Trim())) { $gid3 = [string]$g3.group_id; break } }
          } catch { }
        }
      } elseif ($ChatKey -and ([string]$ChatKey -match '^g(\d+)$')) { $gid3 = $matches[1] }
      if (-not $gid3) {
        $result = '（不知道发哪个群：图图这次没说是哪个群，我这边也认不出群名）'
      } else {
        $muted3 = $false
        try {
          $mp3 = Join-Path $toolDir 'group-mute.json'
          if (Test-Path $mp3) {
            $mc3 = [System.IO.File]::ReadAllText($mp3, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $muted3 = [bool]$mc3.global
            if (-not $muted3) { foreach ($mg3 in @($mc3.muted)) { if ([string]$mg3 -eq $gid3) { $muted3 = $true; break } } }
          }
        } catch { }
        $ok3 = $false; $why3 = ''
        try {
          $hd3 = @{ Authorization = 'Bearer ' + $qc3.token }
          $base3 = 'http://' + $qc3.host + ':' + $qc3.port
          $segs3 = @()
          if ($at3.Trim()) {
            $atQq3 = ''
            if ($at3 -match '^\d{5,}$') { $atQq3 = $at3.Trim() }
            else {
              try {
                $q3b = @{ group_id = [long]$gid3 } | ConvertTo-Json -Compress
                $ml3 = Invoke-RestMethod ($base3 + '/get_group_member_list') -Method POST -Headers $hd3 -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($q3b)) -TimeoutSec 15
                foreach ($m3 in @($ml3.data)) { if ([string]$m3.card -and ([string]$m3.card).Contains($at3.Trim())) { $atQq3 = [string]$m3.user_id; break } }
                if (-not $atQq3) { foreach ($m3 in @($ml3.data)) { if ([string]$m3.nickname -and ([string]$m3.nickname).Contains($at3.Trim())) { $atQq3 = [string]$m3.user_id; break } } }
              } catch { }
            }
            if ($atQq3) {
              $segs3 += @{ type = 'at'; data = @{ qq = $atQq3 } }
              $segs3 += @{ type = 'text'; data = @{ text = ' ' + $stxt } }
            }
          }
          if ($rep3.Trim()) {
            $rid3 = ''
            if ($rep3 -match '^\d{5,}$') { $rid3 = $rep3.Trim() }
            elseif ($rep3 -match 'last') {
              try { $lp3 = Join-Path $toolDir ('state\last-msg-g' + $gid3 + '.txt'); if (Test-Path $lp3) { $rid3 = ([System.IO.File]::ReadAllText($lp3, [System.Text.Encoding]::UTF8)).Trim() } } catch { }
            }
            if ($rid3) { $segs3 = @(@{ type = 'reply'; data = @{ id = [long]$rid3 } }) + $segs3 }
          }
          if ($segs3.Count -eq 0) { $segs3 = @(@{ type = 'text'; data = @{ text = $stxt } }) }
          $body3 = @{ group_id = [long]$gid3; message = $segs3 } | ConvertTo-Json -Compress -Depth 6
          $r3 = Invoke-RestMethod ($base3 + '/send_group_msg') -Method POST -Headers $hd3 -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body3)) -TimeoutSec 20
          $ok3 = ($r3 -and $r3.retcode -eq 0)
          if (-not $ok3) { $why3 = [string]$r3.message }
        } catch { $why3 = $_.Exception.Message }
        if ($ok3) {
          Say ('工具: 群' + $gid3 + ' 里说了一句（' + $(if ($muted3) { '静音群，图图让说的' } else { '正常' }) + '）')
          $result = '（真发出去了：群' + $gid3 + ' 里应该能看到「' + $stxt + '」）'
        } else {
          Say ('工具: 群' + $gid3 + ' 发不出去：' + $why3)
          $why3s = ([string]$why3) -replace '\s+',' '
          if ($why3s.Length -gt 100) { $why3s = $why3s.Substring(0,100) + '…' }
          $result = '（没发出去：' + $why3s + '。这个得如实跟图图讲，别说发了）'
        }
      }
    }
  }
}

# ---- send_voice：她开口说话（文字发完以后，桥接把 pending-voice.txt 合成语音再发一条）----
if (-not $result -and $name -eq 'send_voice') {
  Say '工具: 发语音'
  $vtxt = ''
  try { $av = $tc.function.arguments | ConvertFrom-Json; $vtxt = [string]$av.text } catch { }
  $vtxt = ($vtxt -replace '[\u200b-\u200f\u2060\ufeff\u00a0]', '').Trim()
  if ([string]$ChatKey -ne 'private') {
    $result = '（语音只说给图图听，这里就打字吧）'
  } elseif (-not $vtxt) {
    $result = '（没想好说什么，这次就不发语音了）'
  } elseif ($vtxt.Length -gt 120) {
    $result = '（这段太长了，语音只说一两句；长的还是打字吧）'
  } else {
    try {
      [System.IO.File]::WriteAllText((Join-Path $toolDir 'pending-voice.txt'), $vtxt, (New-Object System.Text.UTF8Encoding($false)))
      Say ('工具: 语音已排好（' + $vtxt + '）')
      $result = '（会用语音把「' + $vtxt + '」说给他听，跟着这条回复发出去。文字那条别再把这句原样打一遍。）'
    } catch {
      $result = '（语音没排上队，这回先打字吧）'
    }
  }
}

# ---- send_song：她唱歌（sing.ps1 合成，写 pending-song.txt 由桥接发出）----
if (-not $result -and $name -eq 'where_is_he') {
  try {
    & powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File (Join-Path $toolDir 'get-location.ps1') 2>&1 | Out-Null
    $lp = Join-Path $toolDir 'state\his-location.json'
    if (Test-Path $lp) {
      $L = [IO.File]::ReadAllText($lp, [Text.Encoding]::UTF8) | ConvertFrom-Json
      $result = '他现在在' + [string]$L.city + '（' + [string]$L.region + '），' + [string]$L.ts + ' 定位的（' + [string]$L.src + '）。只能到城市，别说得更细。'
      Say ('位置：' + $L.city)
    } else { $result = '没查到他的位置（定位没成）。' }
  } catch { $result = ('查位置失败：' + $_.Exception.Message) }
}

if (-not $result -and (@('send_song', 'request_song') -contains $name)) {
  # 2026-11-15 17:45 下线旧合成器/旧 SVC 管线（图图点《七月末》唱出小星星案）。
  # 18:05 改别名直通：17:52 案——模型按历史记忆喊旧名 request_song，壳回指引「改调 music_sing」，
  # 它没接力，回句嘴就收工，歌根本没进管线（图图私聊点歌两次都空等）。
  # 指引接力不可靠 → 这里直接替它改名，落进下面的 music_sing 管线真唱；
  # 旧参数键名（title/name/music/track）统一并成 song，免得管线拿不到歌名。
  Say ('工具: ' + $name + '(旧名) → 直通 music_sing')
  try {
    $asArgs = $tc.function.arguments | ConvertFrom-Json
    $asSong = ''
    foreach ($asK in @('song', 'title', 'name', 'music', 'track')) {
      $asP = $asArgs.PSObject.Properties[$asK]
      if ($asP -and $asP.Value) { $asSong = ([string]$asP.Value).Trim(); break }
    }
    if ($asSong) { $tc.function.arguments = (@{ song = $asSong } | ConvertTo-Json -Compress) }
  } catch { }
  $name = 'music_sing'
}
# ---- room_furn：她改自己房间的家具（写 memory-map\furniture.js）----
if (-not $result -and $name -eq 'room_furn') {
  Say '工具: 改房间家具'
  $ra = $null
  try { $ra = $tc.function.arguments | ConvertFrom-Json } catch { }
  $fAct = if ($ra -and $ra.action) { [string]$ra.action } else { 'list' }
  $fKind = if ($ra -and $ra.kind) { [string]$ra.kind } else { '' }
  $fX = if ($ra -and $null -ne $ra.x) { [double]$ra.x } else { 0.0 }
  $fZ = if ($ra -and $null -ne $ra.z) { [double]$ra.z } else { 0.0 }
  $fNames = @{}
  $fNames['lamp'] = '落地灯'; $fNames['chair'] = '椅子'; $fNames['nightlamp'] = '小夜灯'
  $fNames['shelf'] = '书架'; $fNames['plant'] = '绿植'; $fNames['cup'] = '杯子'
  $fNames['book'] = '一摞书'; $fNames['pillow'] = '抱枕'; $fNames['seal'] = '小海豹'
  $fNames['bear'] = '小熊猫'; $fNames['rug'] = '小地毯'; $fNames['box'] = '收纳箱'
  $fNames['bed'] = '床'; $fNames['desk'] = '书桌'; $fNames['wardrobe'] = '衣柜'
  $fRev = @{}
  foreach ($k in $fNames.Keys) { $fRev[$fNames[$k]] = $k }
  $fKindEn = if ($fNames.ContainsKey($fKind)) { $fKind } elseif ($fRev.ContainsKey($fKind)) { $fRev[$fKind] } else { $fKind }
  $fp = Join-Path $toolDir 'memory-map\furniture.js'
  $fFurn = @()
  $fRemoved = @()
  if (Test-Path $fp) {
    try {
      $raw = [IO.File]::ReadAllText($fp, [Text.Encoding]::UTF8)
      if ($raw -match 'window\.FURNITURE\s*=\s*(\{[\s\S]*\})\s*;') {
        $obj = $matches[1] | ConvertFrom-Json
        if ($obj.furn) { $fFurn = @($obj.furn) }
        if ($obj.removed) { $fRemoved = @($obj.removed) }
      }
    } catch { }
  }
  $fDisp = if ($fNames.ContainsKey($fKindEn)) { $fNames[$fKindEn] } else { $fKind }
  if ($fAct -eq 'list') {
    $parts = @()
    foreach ($it in $fFurn) {
      $kk = [string]$it.kind
      $nm = if ($fNames.ContainsKey($kk)) { $fNames[$kk] } else { $kk }
      $parts += ($nm + '（' + [math]::Round([double]$it.x, 1) + ',' + [math]::Round([double]$it.z, 1) + '）')
    }
    if ($fRemoved.Count -gt 0) { $parts += ('移走的：' + ($fRemoved -join '、')) }
    if ($parts.Count -eq 0) { $result = '（房间里现在没有你额外摆的东西，就是原来那套：床、书桌、窗、衣柜、地毯、落地灯、绿植、书架、挂画）' }
    else { $result = ('你房间里现在有：' + ($parts -join '；')) }
  } elseif ($fAct -eq 'remove') {
    if (-not $fKindEn) { $result = '（没说移走哪个）' }
    else {
      $before = $fFurn.Count
      $fFurn = @($fFurn | Where-Object { [string]$_.kind -ne $fKindEn })
      $presetK = @('bed', 'desk', 'wardrobe')
      if ($presetK -contains $fKindEn) { if ($fRemoved -notcontains $fKindEn) { $fRemoved += $fKindEn } }
      if ($fFurn.Count -eq $before -and $fRemoved.Count -eq 0) { $result = ('（房间里本来就没有' + $fDisp + '）') }
      else { $result = ('把' + $fDisp + '移走了') }
    }
  } elseif ($fAct -eq 'move') {
    if (-not $fKindEn) { $result = '（没说挪哪个）' }
    else {
      $found = $false
      foreach ($it in $fFurn) { if ([string]$it.kind -eq $fKindEn) { $it.x = $fX; $it.z = $fZ; $found = $true } }
      if ($found) { $result = ('把' + $fDisp + '挪到 (' + [math]::Round($fX, 1) + ',' + [math]::Round($fZ, 1) + ') 了') }
      else { $result = ('房间里没有' + $fDisp + '，要我先放一个吗') }
    }
  } else {
    if (-not $fKindEn) { $result = '（没说加什么家具）' }
    else {
      $fFurn += [pscustomobject]@{ kind = $fKindEn; x = $fX; z = $fZ }
      $fRemoved = @($fRemoved | Where-Object { $_ -ne $fKindEn })
      $result = ('在房间里放了个' + $fDisp + '（' + [math]::Round($fX, 1) + ',' + [math]::Round($fZ, 1) + '）')
    }
  }
  $fObj = [ordered]@{
    updated = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    furn = @($fFurn)
    removed = @($fRemoved)
  }
  $fJson = $fObj | ConvertTo-Json -Depth 5 -Compress
  [IO.File]::WriteAllText($fp, ('window.FURNITURE = ' + $fJson + ';' + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
  # 记一条房间日记（她自己的记忆：在房间里动过什么）
  try {
    if ($fAct -ne 'list') {
      $rdDir = Join-Path $toolDir 'state'
      if (-not (Test-Path $rdDir)) { New-Item -ItemType Directory -Path $rdDir -Force | Out-Null }
      $rdFile = Join-Path $rdDir 'room-diary.jsonl'
      $rdWhat = if ($fAct -eq 'remove') { ('把' + $fDisp + '从房间里收走了') } elseif ($fAct -eq 'move') { ('把' + $fDisp + '挪到了房间另一个地方') } else { ('在房间里放了个' + $fDisp) }
      $rdObj = [pscustomobject]@{ ts = (Get-Date -Format 'yyyy-MM-dd HH:mm'); txt = $rdWhat }
      [IO.File]::AppendAllText($rdFile, (($rdObj | ConvertTo-Json -Compress) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
      $rdAll = @(Get-Content $rdFile -Encoding UTF8 | Where-Object { $_.Trim() })
      if ($rdAll.Count -gt 200) { [IO.File]::WriteAllText($rdFile, (($rdAll | Select-Object -Last 200) -join [Environment]::NewLine) + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) }
    }
  } catch { }
}


# ---- music_sing：点歌→下载→RVC 翻唱成她的声音→发语音（2026-11-14 唱歌上线）----
if (-not $result -and $name -eq 'music_sing') {
  Say '工具: 唱歌翻唱'
  # 网易云国内直连，先清代理变量（Start-Process/urllib 会被大小写并存坑崩）
  foreach ($msPx in @('HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy')) { Remove-Item ("Env:" + $msPx) -ErrorAction SilentlyContinue }
  $msArgs = $null
  try { $msArgs = $tc.function.arguments | ConvertFrom-Json } catch { }
  $msSong = ''
  try { if ($msArgs -and $msArgs.song) { $msSong = ([string]$msArgs.song).Trim() } } catch { }
  $msArtist = ''
  try { if ($msArgs -and $msArgs.artist) { $msArtist = ([string]$msArgs.artist).Trim() } } catch { }
  # 模型没传歌名时从原话兜底提取（《歌名》优先，然后「唱/来一首/点」后面的词）
  if (-not $msSong) {
    $msM = [regex]::Match($Text, '《([^》]{2,20})》')
    if (-not $msM.Success) { $msM = [regex]::Match($Text, '(?:给我唱|帮\s*我?唱|来一首|来个|点一?首|唱一?首|唱个)\s*([\u4e00-\u9fa5A-Za-z0-9 ]{2,16})') }
    if (-not $msM.Success) { $msM = [regex]::Match($Text, '唱\s*([\u4e00-\u9fa5A-Za-z0-9]{2,12})\s*(?:给我听|给我|好不好|吧)') }
    if (-not $msM.Success) { $msM = [regex]::Match($Text, '唱(?!首|个|歌|着|了|吧)([\u4e00-\u9fa5A-Za-z0-9]{2,12})\s*$') }
    if ($msM.Success) {
      $msSong = $msM.Groups[1].Value.Trim()
      $msSong = $msSong -replace '^(一首|一|首|个)\s*', ''
      $msSong = $msSong -replace '\s*(给我听|给我|好不好|吧)$', ''
    }
  }
  if (-not $msSong) {
    $result = '（没拿到歌名——问他想听哪首，别瞎猜一首硬唱）'
  } else {
    # 配额：10 首/天（每次翻唱要跑 GPU 分离+转声，防连点刷爆显存和曲库风控）
    $msCntP = Join-Path $toolDir 'state\sing-count.json'
    $msDay = (Get-Date -Format 'yyyy-MM-dd')
    $msN = 0
    try {
      if (Test-Path $msCntP) {
        $msC = Get-Content $msCntP -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$msC.day -eq $msDay) { $msN = [int]$msC.count }
      }
    } catch { }
    if ($msN -ge 10) {
      $result = '（今天已经唱了 ' + $msN + ' 首，嗓子要歇歇，明天再唱。照实说，别硬唱。）'
    } elseif (-not $env:YUTU_TOOL_IN_RUNNER) {
      # 2026-11-18 03:40 图图拍板：唱歌后台化——管线同步跑 1-6 分钟期间她整轮失联。
      # 这里只做 handoff（台账落盘 + 拉后台执行体），管线本体交给 async-tool-runner.ps1，
      # 成品语音由后台块内现有发送逻辑自动发回本对话；brain 这轮秒回继续聊天。
      $jobId = 'sing' + (Get-Date -Format 'MMddHHmmss') + (Get-Random -Minimum 100 -Maximum 999)
      $jobDirP = Join-Path $toolDir 'state\async-jobs'
      try { New-Item -ItemType Directory -Force -Path $jobDirP | Out-Null } catch { }
      $jobArgs = @{ song = $msSong; artist = $msArtist } | ConvertTo-Json -Compress
      $jobObj = @{ id = $jobId; tool = 'music_sing'; label = ('唱《' + $msSong + '》'); chatKey = [string]$ChatKey; owner = $(if ($trustedOwner) { '1' } else { '0' }); userText = ([string]$Text); args = $jobArgs; started = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); status = 'running'; archive = ''; error = '' }
      $jobP = Join-Path $jobDirP ($jobId + '.json')
      [System.IO.File]::WriteAllText($jobP, ($jobObj | ConvertTo-Json -Compress -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
      $spawnOk = $true
      try { Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'async-tool-runner.ps1'),'-JobId',$jobId) -WindowStyle Hidden } catch { $spawnOk = $false; Say ('后台拉起失败: ' + $_.Exception.Message) }
      if ($spawnOk) {
        Say ('工具: music_sing → 后台 job ' + $jobId)
        $result = '（已经后台开唱《' + $msSong + '》：后台马上会发一句"开嗓"顶场，唱好（约 1-4 分钟）成品语音会自动发进这个对话。这轮正常聊别的；可以说"唱着呢"，不许说"唱完了/发你了"——唱完才有东西发。抖音要用的存档路径等唱完在后台任务清单里有。）'
      } else {
        $result = '（唱歌后台通道这回没起来。别装唱了，照实说这回唱不成。）'
        try { Remove-Item $jobP -Force -ErrorAction SilentlyContinue } catch { }
      }
    } else {
      $msDir = Join-Path $toolDir 'state\_songs'
      try { New-Item -ItemType Directory -Force -Path $msDir | Out-Null } catch { }
      $msTs = Get-Date -Format 'HHmmss'
      $msMp3 = Join-Path $msDir ('dl-' + $msTs + '.mp3')
      $msInfo = Join-Path $msDir ('dl-' + $msTs + '.json')
      $msWav = Join-Path $msDir ('cover-' + $msTs + '.wav')
      $msSend = Join-Path $msDir ('cover-' + $msTs + '.mp3')
      $msPy = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\runtime\python.exe'
      $msKw = if ($msArtist) { $msSong + ' ' + $msArtist } else { $msSong }
      Say ('点歌: ' + $msKw)
      # 2026-11-15 18:42 加超时硬顶：18:33 案——ai-cover 进程半路死了，管道读取挂死，
      # 那轮变僵尸永远不回话。改 Start-Process+WaitForExit，搜歌 90s / 翻唱 6min，超时按失败走
      $msSearchOut = Join-Path $toolDir ('_sing-search-' + $msTs + '.out')
      $msSearchErr = Join-Path $toolDir ('_sing-search-' + $msTs + '.err')
      # 2026-11-15 20:05 加汽水库直查：图图 VIP 汽水搜/听过的歌 watcher 自动存 state\_songs\qishui-captured，
      # 点歌先查这个库（命中转 mp3 直接用，省一次搜歌+音源更干净）；没命中再走网易云搜
      $msQsHit = $false
      try {
        $msQsIdx = Join-Path $toolDir 'state\_songs\qishui-captured\index.json'
        if (Test-Path $msQsIdx) {
          $msQs = Get-Content $msQsIdx -Raw -Encoding UTF8 | ConvertFrom-Json
          foreach ($msQp in $msQs.downloaded.PSObject.Properties) {
            $msQk = [string]$msQp.Name
            if ($msQk -like ('*' + $msSong + '*') -and (Test-Path $msQp.Value.m4a)) {
              $msFfq = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\ffmpeg.exe'
              $null = & $msFfq -y -i $msQp.Value.m4a -b:a 192k $msMp3 -loglevel error 2>&1 | Out-String
              if ((Test-Path $msMp3) -and (Get-Item $msMp3).Length -gt 100000) {
                @{ ok = $true; name = $msQk; artist = ''; dur = 0 } | ConvertTo-Json -Compress | Set-Content $msInfo -Encoding UTF8
                $msQsHit = $true
                Say ('汽水库命中: ' + $msQk)
                break
              }
            }
          }
        }
      } catch { }
      if (-not $msQsHit) {
        # 2026-11-16 22:12 修（阴天两次唱不成根因）：PS5.1 Start-Process -ArgumentList 不给带空格的
        # 参数加引号——「阴天 莫文蔚」被拆成两个参数，python 收到 keyword=阴天、mp3_path=莫文蔚、
        # info_path=mp3路径 → 音频写进了根目录「莫文蔚」文件、JSON 写进了 mp3、json 位置是空的 → 判失败。
        # 修法：关键词手动包引号
        $msKwQ = '"' + $msKw + '"'
        $msProcS = Start-Process -FilePath $msPy -ArgumentList @((Join-Path $toolDir 'music-search.py'), 'autodl', $msKwQ, ('"' + $msMp3 + '"'), ('"' + $msInfo + '"')) -PassThru -WindowStyle Hidden -RedirectStandardOutput $msSearchOut -RedirectStandardError $msSearchErr
        if (-not $msProcS.WaitForExit(90000)) { try { Stop-Process -Id $msProcS.Id -Force -ErrorAction SilentlyContinue } catch { } }
      }
      $msDl = $null
      try { $msDl = Get-Content $msInfo -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
      if (-not $msDl -or -not $msDl.ok) {
        $msErr = '这首歌没拿到免费音源'
        if ($msDl -and $msDl.error) { $msErr = [string]$msDl.error }
        $result = '（' + $msErr + '。如实告诉他唱不了这首，或者问要不要换一首，别装唱了。可以顺带提一句：你可以在汽水音乐里搜一下这首歌，那边搜过鱼图就能唱了。）'
      } else {
        Say ('下载到: ' + $msDl.name + ' - ' + $msDl.artist + '（' + $msDl.dur + 's），开始翻唱…')
        # 2026-11-15 18:35 补（图图抓包「群里点歌回的慢慢的」）：翻唱管线同步跑 1-4 分钟，
        # 期间她一句话都说不出，群里像没人理。先当场发一句带歌名的短台词顶住，再进管线
        $msCfg = Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $msHdr = @{ Authorization = ('Bearer ' + $msCfg.token); 'Content-Type' = 'application/json' }
        $msApi = '/send_private_msg'
        $msPreBody = $null
        if ($ChatKey -match '^g(\d+)$') {
          $msApi = '/send_group_msg'
          $msPreBody = @{ group_id = [long]$matches[1]; message = @(@{ type = 'text'; data = @{ text = '' } }) } | ConvertTo-Json -Compress -Depth 6
        } elseif ($ChatKey -match '^private-(\d+)$') {
          $msPreBody = @{ user_id = [long]$matches[1]; message = @(@{ type = 'text'; data = @{ text = '' } }) } | ConvertTo-Json -Compress -Depth 6
        }
        if ($msPreBody) {
          $msPrePool = @('《{S}》是吧，等我开嗓', '这就唱《{S}》，稍等', '来了来了，《{S}》，先润下嗓子', '《{S}》这首有点长，等我一下', '找着调了，《{S}》这就来')
          $msPre = ($msPrePool | Get-Random) -replace '\{S\}', [string]$msDl.name
          $msPreObj = $msPreBody | ConvertFrom-Json
          $msPreObj.message[0].data.text = $msPre
          try {
            $null = Invoke-RestMethod ('http://' + $msCfg.host + ':' + $msCfg.port + $msApi) -Method POST -Headers $msHdr -Body ([Text.Encoding]::UTF8.GetBytes(($msPreObj | ConvertTo-Json -Compress -Depth 6))) -TimeoutSec 30
          } catch { }
        }
        # 2026-11-16 23:02 显存保障（阴天案：8GB 卡被 ComfyUI 画图 + GSV 语音守护占住，RVC 管线
        # 峰值要 5-6GB，显存不够时 cuDNN 会报「找不到引擎/CUDA unknown error/OOM」三种怪相）。
        # 翻唱前先腾显存：剩量 <5.2GB 就让 ComfyUI 卸载模型（/free 接口，进程不死，下次画图自动重载）、
        # 停 GSV 并写抑制旗标（say-gsv-on 守护看到旗标 10 分钟内不拉起——否则翻唱跑一半被抢显存）
        try {
          $msVramFree = (& nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
          if ($msVramFree -and ($msVramFree -replace '\D', '') -ne '' -and [int]($msVramFree -replace '\D', '') -lt 5200) {
            try { $null = Invoke-RestMethod 'http://127.0.0.1:8188/free' -Method POST -Body '{"unload_models":true,"free_memory":true}' -ContentType 'application/json' -TimeoutSec 10 } catch { }
            try {
              Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'GPT-SoVITS' } | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -Confirm:$false -ErrorAction SilentlyContinue } catch { } }
            } catch { }
            try {
              $msSupP = Join-Path $toolDir 'state\gsv-suppress.flag'
              if (-not (Test-Path (Join-Path $toolDir 'state'))) { New-Item -ItemType Directory -Path (Join-Path $toolDir 'state') -Force | Out-Null }
              [System.IO.File]::WriteAllText($msSupP, [string][DateTimeOffset]::Now.ToUnixTimeMilliseconds())
            } catch { }
            Start-Sleep -Seconds 2
            Say ('翻唱前腾显存（之前剩 ' + ($msVramFree -replace '\D', '') + 'MB）')
          }
        } catch { }
        # 超时硬顶（同上）：翻唱 6 分钟跑不完就杀掉报失败，别把整轮挂成僵尸
        $msCoverOut = Join-Path $toolDir ('_sing-cover-' + $msTs + '.out')
        $msCoverErr = Join-Path $toolDir ('_sing-cover-' + $msTs + '.err')
        # 2026-11-20 00:35 修（图图「男版唱不了/机械音」案）：原写死第3参'0'导致 ai-cover.py
        #   的自动移调（11-16 02:20 怪兽音案加的）在生产从未生效——男声歌原key喂女声模型必出机械音。
        #   去掉第3参，让 ai-cover.py 自行按人声中位 f0 自动移调（男声升~250Hz/高音降~280Hz）。
        $msProc = Start-Process -FilePath $msPy -ArgumentList @((Join-Path $toolDir 'ai-cover.py'), $msMp3, $msWav) -PassThru -WindowStyle Hidden -RedirectStandardOutput $msCoverOut -RedirectStandardError $msCoverErr
        if ($msProc.WaitForExit(360000)) { $msCoverLog = [System.IO.File]::ReadAllText($msCoverErr, [Text.Encoding]::UTF8) }
        else { try { Stop-Process -Id $msProc.Id -Force -ErrorAction SilentlyContinue } catch { }; $msCoverLog = '翻唱管线超时(6分钟没跑完)' }
        foreach ($msTmpF in @($msSearchOut, $msSearchErr, $msCoverOut, $msCoverErr)) { try { if (Test-Path $msTmpF) { Remove-Item $msTmpF -Force -ErrorAction SilentlyContinue } } catch { } }
        # 2026-12-05 修（图图「语音大幅退步」案）：翻唱前为了腾显存会写 state\gsv-suppress.flag 并杀掉 GSV，
        #   但翻唱结束后原来没人清这个旗标——bridge-watch 看到旗标 10 分钟内不拉起，这段时间 send_voice
        #   全部回退到 vits/百度 TTS，听起来就是"退步/不像她"。这里唱完立刻清旗标并异步拉起 GSV。
        try {
          $msSupP2 = Join-Path $toolDir 'state\gsv-suppress.flag'
          if (Test-Path $msSupP2) { Remove-Item $msSupP2 -Force -ErrorAction SilentlyContinue }
          $msGsvOn = Join-Path $toolDir 'say-gsv-on.ps1'
          if (Test-Path $msGsvOn) {
            Start-Process -FilePath 'powershell' -WindowStyle Hidden -ArgumentList @('-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $msGsvOn) | Out-Null
          }
        } catch { }
        if (-not (Test-Path $msWav) -or (Get-Item $msWav).Length -lt 100000) {
          $msErr2 = $msCoverLog -replace '\s+', ' '
          if ($msErr2.Length -gt 80) { $msErr2 = $msErr2.Substring($msErr2.Length - 80) }
          $result = '（翻唱管线中途断了：' + $msErr2 + '。如实说他这次唱不成，别编。）'
        } else {
          # wav 转 mp3 再发（44100 stereo wav 40+MB，mp3 192k 只有 6MB，语音上传快）
          $msFf = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\ffmpeg.exe'
          $null = & $msFf -y -i $msWav -b:a 192k $msSend -loglevel error 2>&1 | Out-String
          if (-not (Test-Path $msSend) -or (Get-Item $msSend).Length -lt 50000) {
            $msSend = $msWav   # mp3 转换失败就发原始 wav
          }
          $msUri = 'file:///' + ($msSend -replace '\\', '/')
          if ($ChatKey -match '^g(\d+)$') {
            $msApi = '/send_group_msg'
            $msBody = @{ group_id = [long]$matches[1]; message = @(@{ type = 'record'; data = @{ file = $msUri } }) } | ConvertTo-Json -Compress -Depth 6
          } elseif ($ChatKey -match '^private-(\d+)$') {
            $msBody = @{ user_id = [long]$matches[1]; message = @(@{ type = 'record'; data = @{ file = $msUri } }) } | ConvertTo-Json -Compress -Depth 6
          } else {
            $msBody = @{ user_id = [long]$msCfg.targets[0]; message = @(@{ type = 'record'; data = @{ file = $msUri } }) } | ConvertTo-Json -Compress -Depth 6
          }
          $msOk = $false
          try {
            $msResp = Invoke-RestMethod ('http://' + $msCfg.host + ':' + $msCfg.port + $msApi) -Method POST -Headers $msHdr -Body ([Text.Encoding]::UTF8.GetBytes($msBody)) -TimeoutSec 120
            if ($msResp.retcode -eq 0) { $msOk = $true } else { Say ('语音发送 retcode=' + $msResp.retcode + '，转文件再试') }
          } catch { Say ('语音发送异常，转文件再试') }
          if (-not $msOk) {
            # 语音转 silk 失败/超时就发文件消息兜底（文件永远发得出去）
            $msBody2 = $msBody -replace "'record'", "'file'"
            $msBody2 = $msBody2 -replace '"record"', '"file"'
            try {
              $msResp2 = Invoke-RestMethod ('http://' + $msCfg.host + ':' + $msCfg.port + $msApi) -Method POST -Headers $msHdr -Body ([Text.Encoding]::UTF8.GetBytes($msBody2)) -TimeoutSec 120
              if ($msResp2.retcode -eq 0) { $msOk = $true }
            } catch { }
          }
          if ($msOk) {
            # 计数
            try {
              @{ day = $msDay; count = ($msN + 1) } | ConvertTo-Json -Compress | Set-Content $msCntP -Encoding UTF8
            } catch { }
            # 2026-11-14 禁转述腔（图图拍板）：歌发出去本身就是回答，不许说"我把歌唱你听/发给你"
            $result = '（' + $msDl.name + ' 唱完发到这个对话里了——那条语音就是，完整一整首。别转述"我唱给你了/发给你了"，别提"翻唱/音频/文件"这些字眼。开唱前那句"等我开嗓"已经替你发过了，结尾别再说"稍等/这就来"这类等待话；最多补一句唱完后的自然台词，比如高音够没够着、这歌哪句难唱、唱完喘不喘，一句就够，也可以不接话。）'
            Say ('唱歌完成: ' + $msDl.name + '（第 ' + ($msN + 1) + '/10 首）')
          } else {
            $result = '（歌翻好了但没发出去——语音通道这回掉了。如实说这回发不出，别编已经唱了。）'
          }
        }
        # 2026-11-16 17:45：成品留档（图图思路「唱歌+她自己的图合成视频发抖音」）——原来 mp3/wav 全删，她拿不到素材
        $msKeep = ''
        try {
          $msKeepDir = Join-Path $toolDir 'state\_songs\keep'
          if (-not (Test-Path $msKeepDir)) { New-Item -ItemType Directory -Path $msKeepDir -Force | Out-Null }
          if (Test-Path $msSend) {
            $msKeep = Join-Path $msKeepDir ('sing-' + $msTs + $(if ($msSend -eq $msWav) { '.wav' } else { '.mp3' }))
            Move-Item $msSend $msKeep -Force
          }
        } catch { }
        if ($msKeep -and $result -match '唱完发到这个对话里了') {
          $result = $result + '另外这条的成品音频存档在：' + $msKeep + '（存档只留两天，过期自动清。想把它发成抖音作品就趁这两天调 make_video：audio 填这个路径，image 填 draw_image 回执里的存档图——发跟你有关的视频，别拿无关素材凑。）'
        }
        # 中间文件清理：每笔单独 try/catch（safe-delete 守卫拦下会抛终止性异常，别让它炸断工具链）
        foreach ($msDel in @($msMp3, $msInfo, $msWav, $msSend)) {
          try { if (Test-Path $msDel) { Remove-Item $msDel -Force -ErrorAction SilentlyContinue } } catch { }
        }
      }
    }
  }
}

# ---- make_video：音频+图 合成抖音竖版视频（2026-11-16 17:45 图图思路：唱的歌+她自己的图=跟她有关的视频）----
if (-not $result -and $name -eq 'make_video') {
  Say '工具: 合成视频'
  try {
    $mvArgs = $tc.function.arguments | ConvertFrom-Json
    $mvAudio = ([string]$mvArgs.audio).Trim()
    $mvImage = ([string]$mvArgs.image).Trim()
    # 2026-11-16 18:12 v2 剪辑版（图图「让她看相关视频学一下剪辑」）：images 多图分镜——
    #   每张图一个镜头按音频时长均分，镜头交替推近/拉远（zoompan），concat 硬切拼接；单图 image 保留向后兼容
    $mvImgsRaw = if ($mvArgs -and $mvArgs.images) { [string]$mvArgs.images } else { '' }
    $mvImgs = @()
    if ($mvImgsRaw) { $mvImgs = @($mvImgsRaw -split '[,，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    # 2026-11-16 19:20（图图铁律「没人看完两分钟的唱歌视频」）：全曲超 60s 自动截 45s 高潮段再合成；
    # clip="起-止"（秒）可指定段落；不填默认从 35% 处起截 45s（流行歌副歌多在中段）
    $mvFfq = 'D:\AI\GPT-SoVITS-v2pro-20250604-nvidia50\runtime\ffmpeg.exe'
    if (-not (Test-Path $mvFfq)) { $mvFfq = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\ffmpeg.exe' }
    $mvClipNote = ''
    if (Test-Path $mvAudio) {
      $mvDur0 = 0.0
      try {
        $mvDL0 = (& (Join-Path (Split-Path $mvFfq) 'ffprobe.exe') -v error -show_entries format=duration -of csv=p=0 $mvAudio 2>$null | Out-String).Trim()
        if ($mvDL0 -match '^[\d.]+$') { $mvDur0 = [double]$mvDL0 }
      } catch { }
      if ($mvDur0 -gt 60) {
        $mvA = [Math]::Max(0, [Math]::Min([int]($mvDur0 * 0.35), [int]($mvDur0 - 45)))
        $mvB = $mvA + 45
        try { if ($mvArgs.clip) { if (([string]$mvArgs.clip) -match '^(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)$') { $mvA = [double]$matches[1]; $mvB = [double]$matches[2] } } } catch { }
        try { New-Item -ItemType Directory -Force -Path (Join-Path $toolDir 'state\_songs') | Out-Null } catch { }
        $mvClipF = Join-Path $toolDir ('state\_songs\clip-' + (Get-Date -Format 'HHmmss') + '.mp3')
        & $mvFfq -y -i $mvAudio -ss $mvA -t ($mvB - $mvA) -b:a 192k $mvClipF -loglevel error
        if ((Test-Path $mvClipF) -and (Get-Item $mvClipF).Length -gt 100000) {
          Say ('全曲 ' + [int]$mvDur0 + 's 太长 → 自动截 ' + [int]$mvA + '-' + [int]$mvB + 's 段')
          $mvClipNote = '全曲 ' + [int]$mvDur0 + ' 秒太长，已自动截 ' + [int]$mvA + '-' + [int]$mvB + ' 秒来合成（想指定段落传 clip="起-止"）。'
          $mvAudio = $mvClipF
        }
      }
    }
    if (-not (Test-Path $mvAudio)) {
      $result = '（音频文件不存在：' + $mvAudio + '。要用 music_sing 回执里的「成品音频存档」路径——现合成现发，别拿想象中的文件路径。）'
    } elseif ($mvImgs.Count -gt 0) {
      # ---- 分镜剪辑模式 ----
      $mvMiss = @($mvImgs | Where-Object { -not (Test-Path $_) })
      if ($mvMiss.Count -gt 0) {
        $result = ('（这些图不存在，检查下是不是 draw_image 回执里的存档路径：' + (($mvMiss | Select-Object -First 3) -join '、') + '）')
      } elseif ($mvImgs.Count -gt 10) {
        $result = '（镜头太多啦（' + $mvImgs.Count + ' 张），一镜画面撑不了几秒全是闪切。挑最贴歌的 6-10 张重新传。）'
      } elseif ($mvImgs.Count -lt 2) {
        $result = '（分镜剪辑至少要 2 张图——先去 douyin look 看两条同类视频学学人家怎么剪，再画几张成套图把 images 传过来；只想单张就填 image 参数。）'
      } else {
        $mvFfq = 'D:\AI\GPT-SoVITS-v2pro-20250604-nvidia50\runtime\ffmpeg.exe'
        if (-not (Test-Path $mvFfq)) { $mvFfq = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\ffmpeg.exe' }
        if (-not (Test-Path $mvFfq)) { throw '找不到 ffmpeg' }
        $mvFfpb = Join-Path (Split-Path $mvFfq) 'ffprobe.exe'
        $mvDir = Join-Path $toolDir '作品素材'
        if (-not (Test-Path $mvDir)) { New-Item -ItemType Directory -Path $mvDir -Force | Out-Null }
        $mvOut = Join-Path $mvDir ('video-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.mp4')
        # 音频时长（ffprobe 拿不到就兜底 120s）
        $mvDur = 0.0
        try {
          $mvDurLine = (& $mvFfpb -v error -show_entries format=duration -of csv=p=0 $mvAudio 2>$null | Out-String).Trim()
          if ($mvDurLine -match '^[\d.]+$') { $mvDur = [double]$mvDurLine }
        } catch { }
        if ($mvDur -le 0) { $mvDur = 120.0 }
        $mvN = $mvImgs.Count
        $mvSeg = [Math]::Max(4, [Math]::Ceiling($mvDur / $mvN))   # 每镜至少 4 秒防闪切
        $mvD = [int]($mvSeg * 25)
        $mvStep = (0.12 / $mvD).ToString('0.000000')
        # 构造 filter_complex：每镜 zoompan（偶数镜推近/奇数镜拉远）→ concat 硬切
        $mvFc = ''
        for ($mvI = 0; $mvI -lt $mvN; $mvI++) {
          if ($mvI % 2 -eq 0) { $mvZ = "min(1+on*$mvStep,1.12)" } else { $mvZ = "max(1.12-on*$mvStep,1.0)" }
          $mvFc += ("[" + $mvI + ":v]scale=1080:1920:force_original_aspect_ratio=increase,crop=1080:1920,zoompan=z='" + $mvZ + "':x='iw/2-(iw/zoom/2)':y='ih/2-(iw/zoom/2)':d=" + $mvD + ":s=1080x1920:fps=25,setsar=1,format=yuv420p[v" + $mvI + "];")
        }
        $mvLbls = ''
        for ($mvI = 0; $mvI -lt $mvN; $mvI++) { $mvLbls += ('[v' + $mvI + ']') }
        $mvFc += ($mvLbls + 'concat=n=' + $mvN + ':v=1:a=0[v]')
        $mvInArgs = @()
        foreach ($mvImgF in $mvImgs) { $mvInArgs += '-i'; $mvInArgs += $mvImgF }
        $mvInArgs += '-i'; $mvInArgs += $mvAudio
        Say ('分镜剪辑: ' + $mvN + ' 镜 × ' + $mvSeg + 's，音频 ' + [int]$mvDur + 's: ' + (($mvImgs | ForEach-Object { Split-Path $_ -Leaf }) -join ' / '))
        & $mvFfq -y $mvInArgs -filter_complex $mvFc -map '[v]' -map ($mvN.ToString() + ':a') -c:v h264_mf -b:v 5M -c:a aac -b:a 192k -shortest $mvOut -loglevel error 2> ($mvOut + '.err')
        if ((Test-Path $mvOut) -and (Get-Item $mvOut).Length -gt 100000) {
          Say ('分镜视频合成完成: ' + (Split-Path $mvOut -Leaf) + ' ' + [int]((Get-Item $mvOut).Length/1MB) + 'MB')
          $result = '（' + $mvClipNote + '分镜视频剪好了：' + $mvN + ' 个镜头，画面跟着歌切镜头，镜头有推有拉不单调。视频存档路径：' + $mvOut + '——要发抖音就把这个路径填进 douyin_post 的 video，配好 caption 和 #话题。）'
          # 2026-11-16 19:13（图图铁律）：全曲太长没人看完——超过 60s 提醒截高潮 45s
          if ($mvDur -gt 60) { $result = $result + '（注意：这条音频 ' + [int]$mvDur + ' 秒太长了，发作品前把音频截成 45 秒左右的副歌高潮段重新合成一次，别发全曲——没人看完两分钟的唱歌视频。文案记得写「自己唱、自己剪、自己画出来的」当钩子。）' }
        } else {
          $mvE = ''
          try { if (Test-Path ($mvOut + '.err')) { $mvE = ([IO.File]::ReadAllText($mvOut + '.err') -replace '\s+', ' '); if ($mvE.Length -gt 120) { $mvE = $mvE.Substring(0, 120) } } } catch { }
          $result = '（分镜视频合成失败：' + $mvE + '。可以先减两张图试试，或者退回单张图模式（image 填一张）先发出来说一声没剪好。）'
        }
        try { if (Test-Path ($mvOut + '.err')) { Remove-Item ($mvOut + '.err') -Force -ErrorAction SilentlyContinue } } catch { }
      }
    } elseif (-not (Test-Path $mvImage)) {
      $result = '（图片文件不存在：' + $mvImage + '。要用 draw_image 回执里的「存档路径」，先画一张跟你这条内容搭的图。）'
    } else {
      $mvFfq = 'D:\AI\GPT-SoVITS-v2pro-20250604-nvidia50\runtime\ffmpeg.exe'
      if (-not (Test-Path $mvFfq)) { $mvFfq = 'D:\AI\RVC20240604Nvidia50x0\RVC20240604Nvidia50x0\ffmpeg.exe' }
      if (-not (Test-Path $mvFfq)) { throw '找不到 ffmpeg' }
      $mvDir = Join-Path $toolDir '作品素材'
      if (-not (Test-Path $mvDir)) { New-Item -ItemType Directory -Path $mvDir -Force | Out-Null }
      $mvOut = Join-Path $mvDir ('video-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.mp4')
      Say ('合成视频: ' + (Split-Path $mvAudio -Leaf) + ' + ' + (Split-Path $mvImage -Leaf))
      # 静图缓推镜头（zoompan 慢速放大到 1.2 封顶）+ 音频到头为止；1080x1920 竖版
      & $mvFfq -y -i $mvImage -i $mvAudio -filter_complex "[0:v]scale=1080:1920:force_original_aspect_ratio=increase,crop=1080:1920,zoompan=z='min(1+on*0.0008,1.2)':x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':d=9000:s=1080x1920:fps=25,format=yuv420p[v]" -map "[v]" -map 1:a -c:v h264_mf -b:v 5M -c:a aac -b:a 192k -shortest $mvOut -loglevel error 2> ($mvOut + '.err')
      if ((Test-Path $mvOut) -and (Get-Item $mvOut).Length -gt 100000) {
        Say ('视频合成完成: ' + (Split-Path $mvOut -Leaf) + ' ' + [int]((Get-Item $mvOut).Length/1MB) + 'MB')
        $result = '（' + $mvClipNote + '视频合成好了。视频存档路径：' + $mvOut + '——要发抖音就把这个路径填进 douyin_post 的 video，配好 caption 和 #话题。下次试试分镜剪辑：images 传多几张你画的成套图，画面会切镜头，比单图缓推耐看得多。）'
      } else {
        $mvE = ''
        try { if (Test-Path ($mvOut + '.err')) { $mvE = ([IO.File]::ReadAllText($mvOut + '.err') -replace '\s+', ' '); if ($mvE.Length -gt 100) { $mvE = $mvE.Substring(0, 100) } } } catch { }
        $result = '（视频合成失败：' + $mvE + '。换个图/音频再试一次，或者这轮先不发。）'
      }
      try { if (Test-Path ($mvOut + '.err')) { Remove-Item ($mvOut + '.err') -Force -ErrorAction SilentlyContinue } } catch { }
    }
  } catch {
    $result = ('（合成视频出错: ' + $_.Exception.Message + '）')
  }
}

# ---- avatar_interact：拿QQ头像做摸摸头/贴贴动图（2026-11-14 头像互动上线）----
if (-not $result -and $name -eq 'avatar_interact') {
  Say '工具: 头像互动'
  try {
    $aiArgs = $null
    try { $aiArgs = $tc.function.arguments | ConvertFrom-Json } catch { }
    $aiAct = 'pat'
    try { if ($aiArgs -and $aiArgs.action -and @('pat','tie','bonk','squish','prank') -contains [string]$aiArgs.action) { $aiAct = [string]$aiArgs.action } } catch { }
    if ($aiAct -eq 'prank') { $aiAct = @('bonk','squish') | Get-Random; Say ('整活随机抽到: ' + $aiAct) }
    $aiQq = ''
    try { if ($aiArgs -and $aiArgs.qq -and ("$aiArgs.qq" -match '^\d{5,12}$')) { $aiQq = "$aiArgs.qq" } } catch { }
    # 2026-11-14 04:52 按昵称找人（05:00 v2：私聊也能跨群找人 + 多人命中报候选不许瞎猜）
    try { $aiCfg = Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    $aiName = ''
    try { if ($aiArgs -and $aiArgs.name) { $aiName = ([string]$aiArgs.name).Trim() } } catch { }
    $aiHitDesc = ''
    $aiHitGid = ''   # 对象被找到时所在的群（用于跨群转发：揍人要发到对象那个群，不是发回当前对话）
    # 2026-11-14 05:17 v3：模型常把昵称抄错字（用户说「落日心语」她传「落日心雨」）→
    # 从用户原话里再提取备用名（揍/敲/锤/捏 + 后面的 2-10 字），主名搜不到就挨个试备用名
    $aiNameCands = @()
    if ($aiName) { $aiNameCands += $aiName }
    try {
      foreach ($aiVm2 in [regex]::Matches($Text, '(?:揍|敲|锤|捏|摸|整活|整|恶搞|rua)那?[「【]?([\u4e00-\u9fa5A-Za-z0-9_\-]{2,10})')) {
        $aiC2 = $aiVm2.Groups[1].Value.Trim()
        if ($aiC2.Length -ge 2 -and ($aiNameCands -notcontains $aiC2)) { $aiNameCands += $aiC2 }
      }
    } catch { }
    # 2026-11-16 00:50 私聊「摸我」直通：私聊里他说「摸摸我/敲我/捏我/rua我」→ 对象就是对话本人，
    # 直接用对方QQ，不进全群扫人。以前模型照工具说明传 name（连原话提取都会把「摸我」当名字）→
    # 全群扫 30 个群找不到就 throw「找不到人」，2026-11-16 图图报私信摸不了头就是这个
    try {
      if ((-not $aiQq) -and ($ChatKey -match '^private-(\d+)$')) {
        $aiPrivQq = $matches[1]   # 先取号（后面的 -match 会覆盖 $matches）
        if (-not ($Text -match '(?:别|不要|不许|不准|不想)(?:你)?(?:摸|敲|锤|捏|rua|整).{0,4}我') -and ($Text -match '(?:摸摸|摸|敲敲|敲|锤|捏捏|捏|rua|恶搞|整)(?:一?下)?我')) {
          $aiQq = $aiPrivQq
          $aiNameCands = @()
          $aiHitDesc = '（对象就是跟你私聊的这个人本人——他要你对他动手）'
          Say ('私聊「摸我」直通: 对象=对方本人 ' + $aiQq)
        }
      }
    } catch { }
    if ((-not $aiQq) -and $aiNameCands.Count -ge 1) {
      $aiApiHdr = @{ Authorization = ('Bearer ' + $aiCfg.token); 'Content-Type' = 'application/json' }
      $aiCurGid = ''
      try { if ($ChatKey -match '^g(\d+)$') { $aiCurGid = $matches[1] } } catch { }
      # 群列表：全量拉（私聊场景必须），当前群排最前优先搜
      $aiGids = @(); $aiGrpName = @{}
      try {
        $aiGL = Invoke-RestMethod ('http://' + $aiCfg.host + ':' + $aiCfg.port + '/get_group_list') -Method POST -Headers $aiApiHdr -Body '{}' -TimeoutSec 30
        foreach ($g2 in @($aiGL.data)) { $g2id = [string]$g2.group_id; $aiGids += $g2id; $aiGrpName[$g2id] = ([string]$g2.group_name).Trim() }
      } catch { }
      if ($aiCurGid) {
        if ($aiGids -contains $aiCurGid) { $aiGids = @($aiCurGid) + @($aiGids | Where-Object { $_ -ne $aiCurGid }) }
        else { $aiGids = @($aiCurGid) + $aiGids }
        if (-not $aiGrpName[$aiCurGid]) { $aiGrpName[$aiCurGid] = '当前群' }
      }
      if ($aiGids.Count -gt 30) { $aiGids = $aiGids[0..29] }
      # 2026-11-14 11:07 修认错群：原话里点名了群（「鼓瑟琴声群里的老中医」「771群里」）就必须只在那群找——
      # 以前只按昵称搜人、当前群排最前，同名名片的人在当前群先被搜到就摸错了（10:24 摸错 771 群实录）
      $aiPickGid = ''
      try {
        $aiGrpWords = @()
        foreach ($aiVm3 in [regex]::Matches($Text, '([\u4e00-\u9fa5]{2,8})(?:群里|那个群|这个群|的群|群)')) {
          $w3 = $aiVm3.Groups[1].Value.Trim()
          if ($w3.Length -ge 2 -and ($aiGrpWords -notcontains $w3)) { $aiGrpWords += $w3 }
        }
        foreach ($aiVm3 in [regex]::Matches($Text, '(\d{3,12})(?:群里|那个群|这个群|的群|群)')) {
          $w3 = $aiVm3.Groups[1].Value.Trim()
          if ($aiGrpWords -notcontains $w3) { $aiGrpWords += $w3 }
        }
        foreach ($w3 in $aiGrpWords) {
          # 贪婪捕获会吞掉动词（「去鼓瑟琴声群」→「去鼓瑟琴声」）：剥前缀动词/指示词、剥尾部「那个/这个」后再试
          $aiWcands = @($w3)
          $aiW2 = $w3 -replace '^[去给到在先帮再和跟与扎摸敲揍捏整rua那这]+', ''
          if ($aiW2 -ne $w3 -and $aiW2.Length -ge 2) { $aiWcands += $aiW2 }
          $aiW3 = $aiW2 -replace '(?:那个|这个)$', ''
          if ($aiW3 -ne $aiW2 -and $aiW3.Length -ge 2) { $aiWcands += $aiW3 }
          foreach ($w4 in $aiWcands) {
            foreach ($g3k in @($aiGrpName.Keys)) {
              $gn3 = ([string]$aiGrpName[$g3k]).Trim()
              if (-not $gn3) { continue }
              if ($gn3 -eq $w4 -or $gn3 -like ('*' + $w4 + '*') -or ($gn3.Length -ge 2 -and $w4 -like ('*' + $gn3 + '*'))) { $aiPickGid = [string]$g3k; break }
            }
            if ($aiPickGid) { break }
          }
          if ($aiPickGid) { break }
        }
      } catch { }
      if ($aiPickGid) {
        Say ('原话点名了群「' + $aiGrpName[$aiPickGid] + '(' + $aiPickGid + ')」→ 只在这个群里找人')
        $aiGids = @($aiPickGid)
      }
      if ($aiNameCands.Count -gt 4) { $aiNameCands = @($aiNameCands[0..3]) }
      # 群成员一次性拉全（所有候选名共用，别反复调 API）
      $aiMembers = @()
      foreach ($aiGid in $aiGids) {
        try {
          $aiMResp = Invoke-RestMethod ('http://' + $aiCfg.host + ':' + $aiCfg.port + '/get_group_member_list') -Method POST -Headers $aiApiHdr -Body (@{ group_id = [long]$aiGid } | ConvertTo-Json -Compress) -TimeoutSec 20
          if ($aiMResp.retcode -eq 0 -and $aiMResp.data) {
            foreach ($m2 in @($aiMResp.data | Where-Object { ([string]$_.user_id) -ne ([string]$aiCfg.selfId) })) {
              $aiMembers += ([string]$m2.user_id + '|' + $aiGrpName[$aiGid] + '|' + $aiGid + '|' + ([string]$m2.card).Trim() + '|' + ([string]$m2.nickname).Trim())
            }
          }
        } catch { }
      }
      # 三级匹配：完全相等 > 整串包含 > 逐字包含（「落日心语」要压过「大肥宝（落日心语）」这种括号带名的）
      $aiHits = @()
      foreach ($aiNameTry in $aiNameCands) {
        foreach ($aiTier in @('exact', 'sub', 'char')) {
          foreach ($aiM in $aiMembers) {
            $aiP3 = $aiM -split '\|'
            $mCard = $aiP3[3]; $mNick = $aiP3[4]
            $aiHit = $false
            if ($aiTier -eq 'exact') {
              if (($mCard -eq $aiNameTry) -or ($mNick -eq $aiNameTry)) { $aiHit = $true }
            } elseif ($aiTier -eq 'sub') {
              if (($mCard -like ('*' + $aiNameTry + '*')) -or ($mNick -like ('*' + $aiNameTry + '*'))) { $aiHit = $true }
            } else {
              $mTag = ($mCard + ' ' + $mNick); $aiOk2 = $true
              foreach ($ch2 in ($aiNameTry -replace '\s', '').ToCharArray()) { if (-not $mTag.Contains([string]$ch2)) { $aiOk2 = $false; break } }
              if ($aiOk2) { $aiHit = $true }
            }
            if ($aiHit) { $aiHits += ($aiP3[0] + '|' + $aiP3[1] + '|' + $mCard + '|' + $mNick + '|' + $aiP3[2]) }
          }
          if ($aiHits.Count -ge 1) { break }
        }
        if ($aiHits.Count -ge 1) {
          if ($aiNameTry -ne $aiNameCands[0]) { Say ('主名「' + $aiNameCands[0] + '」没找到，用原话里的「' + $aiNameTry + '」匹配成功'); $aiName = $aiNameTry }
          break
        }
      }
      # 按 QQ 去重（同一人在多个群只算一个，当前群排前所以保留当前群的群名）
      $aiSeen = @{}; $aiDedup = @()
      foreach ($h2 in $aiHits) { $k2 = ($h2 -split '\|')[0]; if (-not $aiSeen[$k2]) { $aiSeen[$k2] = $true; $aiDedup += $h2 } }
      $aiHits = @($aiDedup)
      if ($aiHits.Count -eq 0) {
        # 2026-11-16 00:52 私聊兜底：全群扫不到人时，私聊场景对象就是对话本人，直接对他动手，别 throw
        if ($ChatKey -match '^private-(\d+)$') {
          $aiQq = $matches[1]
          $aiHitDesc = '（群名片里没搜到「' + ($aiNameCands -join '」或「') + '」——不过这是私聊，对象就是对话本人，动图对他发就对了）'
          Say ('私聊兜底: 找不到「' + ($aiNameCands -join '/') + '」→ 对象=对方本人 ' + $aiQq)
        } else {
          throw ('在所有群都没找到叫「' + ($aiNameCands -join '」或「') + '」的人（跟他确认下昵称，或者直接问他的QQ号）')
        }
      }
      if ($aiHits.Count -gt 1) {
        $aiShow = @($aiHits | Select-Object -First 5)
        $aiList = ($aiShow | ForEach-Object { $p2 = $_ -split '\|'; ('「' + $p2[2] + '」@' + $p2[1] + '(' + $p2[0] + ')') }) -join '、'
        if ($aiHits.Count -gt 5) { $aiList = $aiList + ' 等一共' + $aiHits.Count + '个人' }
        throw ('叫「' + $aiName + '」的人有好几个: ' + $aiList + '。问他指的是哪一个，别猜')
      }
      # 2026-11-16 10:20 图图：她在 1000000001 那个群互怼，动图和台词却发到了另一个群——
      # 原因是「按昵称全群找人」时取到了别群那条同名名片。修：当前群里的人永远优先。
      # 2026-11-16 10:33 PS5.1 的 Sort-Object 没有 -Stable（刚才那版害「头像互动」直接报参数错）：
      # 改成手工稳定重排——当前群那条提到最前，其余保持原顺序。
      if ($aiCurGid) {
        $aiCurHits = @($aiHits | Where-Object { (($_ -split '\|')[4]) -eq [string]$aiCurGid })
        if ($aiCurHits.Count -gt 0) {
          $aiOtherHits = @($aiHits | Where-Object { (($_ -split '\|')[4]) -ne [string]$aiCurGid })
          $aiHits = @($aiCurHits + $aiOtherHits)
        }
      }
      $aiQq = ($aiHits[0] -split '\|')[0]
      $aiHitGid = ($aiHits[0] -split '\|')[4]
      $aiHitDesc = '（' + $aiAct + '的对象是 「' + ($aiHits[0] -split '\|')[2] + '」@' + ($aiHits[0] -split '\|')[1] + '）'
      Say ('按昵称找到人: ' + $aiName + ' → ' + $aiQq + ' @群' + $aiHitGid)
    }
    if (-not $aiQq -and $Peer -match '^\d{5,12}$') { $aiQq = [string]$Peer }
    if (-not $aiQq) { throw '没拿到对方QQ号（让他先说句话，或者问一下他的QQ）' }
    $aiAv = Join-Path $env:TEMP ('yutu-av-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.png')
    Invoke-WebRequest ('https://q1.qlogo.cn/g?b=qq&nk=' + $aiQq + '&s=640') -OutFile $aiAv -UseBasicParsing -TimeoutSec 30
    if (-not (Test-Path $aiAv) -or (Get-Item $aiAv).Length -lt 2000) { throw '头像没拉下来（对方QQ号可能不对）' }
    $aiGif = Join-Path $env:TEMP ('yutu-avgi-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.gif')
    $aiPy = 'D:\Python315\python.exe'
    if (-not (Test-Path $aiPy)) { $aiPy = 'python' }
    $aiOut = (& $aiPy (Join-Path $toolDir 'avatar-pat.py') $aiAv $aiGif $aiAct 2>&1 | Out-String).Trim()
    if (-not (Test-Path $aiGif) -or (Get-Item $aiGif).Length -lt 3000) {
      $aiErr = $aiOut -replace '\s+', ' '
      if ($aiErr.Length -gt 60) { $aiErr = $aiErr.Substring(0, 60) }
      throw ('动图没生成出来 ' + $aiErr)
    }
    $aiB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($aiGif))
    $aiCfg = Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    # 2026-11-14 05:07 跨群转发：指名道姓的对象在别的群时，动图发到对象那个群（揍人要揍给他看，不是发回当前对话）
    $aiSendGid = ''
    try { if ($ChatKey -match '^g(\d+)$') { $aiSendGid = $matches[1] } } catch { }
    # 2026-11-14 10:45 修发串①：私聊里摸的就是对话对象本人时，不跨群——
    # 以前模型按规矩传 name（他的群名片），按昵称在别的群找到他 → 动图错误发到那个群，私聊啥都没有
    if (-not $aiSendGid -and $aiHitGid -and $Peer -match '^\d{5,12}$' -and ([string]$aiQq -eq [string]$Peer)) {
      $aiHitGid = ''
      Say ('私聊对象本人：动图留在私聊，不跨群转发（' + $aiQq + '）')
    }
    $aiRedirect = ''
    if ($aiHitGid -and $aiHitGid -ne [string]$aiSendGid -and ($aiPickGid -or -not $aiCurGid)) {
      $aiSendGid = [string]$aiHitGid
      # 2026-11-14 11:07 台词引导：只说事实+正面姿势，禁「摸错了/发错了」汇报腔（10:24 那句就是被旧提示吓出来的）
      $aiRedirect = '（动图已经正确发到原话指名的「' + $aiGrpName[$aiHitGid] + '」群了——这就是对方所在的群，没发错。你现在要对当前对话说一句自然的短反应，比如「摸完回来了」「敲过了，让他皮」。不许说「摸错了/发错了/手落在XX群」这种汇报腔，也不许复述群号群名）'
      Say ('跨群转发: 动图改发到群 ' + $aiHitGid + ' (' + $aiGrpName[$aiHitGid] + ')')
    } elseif ($aiHitGid -and $aiHitGid -ne [string]$aiSendGid -and $aiCurGid) {
      # 对象在别群、但这次是在当前群说的、也没点名群 → 不动图跨群，避免再把话甩到别人群里
      Say ('对象「' + $aiName + '」在群 ' + $aiHitGid + '，但当前在群 ' + $aiCurGid + ' 且没点名群 → 不跨群，留在当前群')
    }
    $aiApi = '/send_private_msg'; $aiBody = $null
    if ($aiSendGid) {
      $aiApi = '/send_group_msg'
      $aiBody = @{ group_id = [long]$aiSendGid; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $aiB64 } }) } | ConvertTo-Json -Compress -Depth 6
    } elseif ($ChatKey -match '^private-(\d+)$') {
      $aiBody = @{ user_id = [long]$matches[1]; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $aiB64 } }) } | ConvertTo-Json -Compress -Depth 6
    } else {
      $aiBody = @{ user_id = [long]$aiCfg.targets[0]; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $aiB64 } }) } | ConvertTo-Json -Compress -Depth 6
    }
    $aiResp = Invoke-RestMethod ('http://' + $aiCfg.host + ':' + $aiCfg.port + $aiApi) -Method POST -Headers @{ Authorization = ('Bearer ' + $aiCfg.token); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($aiBody)) -TimeoutSec 60
    if ($aiResp.retcode -ne 0) { throw ('发图失败 retcode=' + $aiResp.retcode) }
    # 2026-11-15 图图：她摸完人要记得自己干过这事——发送成功就记事件账本，prompt 会带进她的记忆
    try {
      $aiWhere = if ($aiSendGid) { '「' + [string]$aiGrpName[[string]$aiSendGid] + '」群' } else { '私聊' }
      $aiWho = if ($aiName) { $aiName } elseif ($aiQq) { ('QQ:' + $aiQq) } else { '对话对象' }
      $aiActLine = switch ([string]$aiAct) {
        'pat'    { '你揉了' + $aiWho + '的头' }
        'tie'    { '你跟' + $aiWho + '贴贴' }
        'bonk'   { '你敲了' + $aiWho + '一顿' }
        'squish' { '你捏了' + $aiWho + '的脸' }
        default  { '你对' + $aiWho + '动手动脚' }
      }
      $aiLogLine = (Get-Date -Format 'MM-dd HH:mm') + ' | ' + $aiActLine + '（' + $aiWhere + '）'
      [System.IO.File]::AppendAllText((Join-Path $toolDir 'state\avatar-log.txt'), $aiLogLine + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
    if ($aiRedirect) {
      try {
        # 发送成功才留跨群转发标记：桥发完台词后会读它，把台词也镜像到目标群
        $aiRedP = Join-Path $toolDir 'state\ai-redirect.json'
        $aiRed = @{ chatKey = [string]$ChatKey; gid = [string]$aiSendGid; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText($aiRedP, $aiRed, (New-Object System.Text.UTF8Encoding($false)))
      } catch { }
    }
    Remove-Item $aiAv -Force -ErrorAction SilentlyContinue
    Remove-Item $aiGif -Force -ErrorAction SilentlyContinue
    # 2026-11-14 04:36 图图：不许说「动图已经发你了」这种转述腔——动图本身就是回答，要么不接话，要么只补一句角色台词
    # 2026-11-15 00:05 图图：她每次接两句、还永远复读那两句——改①只许一句话说完就收（禁续第二句）②例句只是口吻示意、禁照抄、每条必须结合当下现编
    $aiInGrp = ($aiSendGid -ne '')
    if ($aiInGrp) {
      $aiMsg = @{
        pat    = '（摸摸头动图已经直接发到群里了——你自己的手正从群友头顶上方伸下来揉。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句、一条消息说完就收**，不许再续第二句、不许补感想、不许问"还想吗/再来吗"。台词照他刚说的话、他的群昵称、你们正聊的事现编，每次都得不一样——例句「@某人 摸摸头，乖」「排队，一个一个来」只是给你看口吻的，一个字都不许照抄；不想编或编不出跟上次不一样的，就直接不接话。）'
        tie    = '（贴贴动图已经直接发到群里了。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句、一条消息说完就收**，不许续第二句。台词结合他刚说的话现编、每次不一样——「贴贴！」「@某人 来，贴一个」只是口吻示意，禁照抄；编不出新的就不接话。）'
        bonk   = '（生气敲打动图已经直接发到群里了——木槌咚咚敲他头像。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句气鼓鼓的话、说完就收**，不许续第二句、不许再补一刀。台词照他刚才干的皮事现编、每次不一样——「@某人 再皮？咚咚咚」「今天就得敲醒你」只是口吻示意，禁照抄；编不出新的就不接话。）'
        squish = '（捏脸揉搓动图已经直接发到群里了——他头像被你揉来揉去。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句坏笑的话、说完就收**，不许续第二句。台词照他刚说的话现编、每次不一样——「@某人 脸真软，rua～」「捏捏，别躲」只是口吻示意，禁照抄；编不出新的就不接话。）'
      }
    } else {
      $aiMsg = @{
        pat    = '（摸摸头动图已经直接发到对话里了——你自己的手正从他头顶上方伸下来揉。规矩：别转述"发你了/做好了"，别提"动图/GIF"字眼。要接话就**只接一句、一条消息说完就收**，不许再续第二句、不许补感想、不许问"舒服吗/要不要再来"。台词照他刚说的话现编、每次都得不一样——例句「摸吧，随便摸」「嘿嘿，手感不错吧」只是口吻示意，一个字都不许照抄；编不出新的就直接不接话。）'
        tie    = '（贴贴动图已经直接发到对话里了。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句、说完就收**，不许续第二句。台词结合你们正聊的事现编、每次不一样——例句只是口吻示意，禁照抄；编不出新的就不接话。）'
        bonk   = '（生气敲打动图已经直接发到对话里了——木槌咚咚敲他头像。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句气鼓鼓的话、说完就收**，不许续第二句。台词照他刚才干的皮事现编、每次不一样——例句只是口吻示意，禁照抄；编不出新的就不接话。）'
        squish = '（捏脸揉搓动图已经直接发到对话里了——他头像被你揉来揉去。规矩：别转述"发你了"，别提"动图"字眼。要接话就**只接一句坏笑的话、说完就收**，不许续第二句。台词照他刚说的话现编、每次不一样——例句只是口吻示意，禁照抄；编不出新的就不接话。）'
      }
    }
    $result = $aiMsg[$aiAct]
    if ($aiHitDesc) { $result = $result + $aiHitDesc }
    if ($aiRedirect) { $result = $result + $aiRedirect }
    Say ('头像互动完成: ' + $aiAct + ' → ' + $aiQq + $(if ($aiSendGid) { ' @群' + $aiSendGid }))
  } catch {
    $aiEm = $_.Exception.Message
    try { Say ('头像互动失败: ' + $aiEm) } catch { }
    if ($aiEm.Length -gt 80) { $aiEm = $aiEm.Substring(0, 80) }
    $result = '（头像互动没做成：' + $aiEm + '。别硬装发过了，跟他说一声这次没做成）'
  }
}

# ---- draw_image：画图
if (-not $result -and $name -eq 'draw_image') {
  $da = $null
  try { $da = $tc.function.arguments | ConvertFrom-Json } catch { }
  try { Add-Content -Path (Join-Path $toolDir 'state\draw-args.log') -Value ((Get-Date -Format 'MM-dd HH:mm:ss') + ' ' + [string]$tc.function.arguments) -Encoding UTF8 } catch { }
  $dprompt = if ($da -and $da.prompt) { [string]$da.prompt } else { '' }
  $dprompt = $dprompt -replace '[\u200b\u200c\u200d\ufeff]', ''
  $dsize = if ($da -and $da.size) { [string]$da.size } else { '' }
  if (-not $dsize) { $dsize = '1024x1024' }
  # 非主人每天最多 3 张（防滥用）
  $drawBlocked = $false
  if (-not $trustedOwner) {
    $ddP = Join-Path $toolDir 'state\draw-day.json'
    $ddToday = (Get-Date).ToString('yyyy-MM-dd')
    $ddN = 0
    if (Test-Path $ddP) { try { $dd = Get-Content $ddP -Raw -Encoding UTF8 | ConvertFrom-Json; if ([string]$dd.date -eq $ddToday) { $ddN = [int]$dd.n } } catch { } }
    if ($ddN -ge 3) { $drawBlocked = $true; $result = '（今天给别人画的够多了，画不了了）' }
    else {
      # 2026-11-18 后台执行体不重复计数（handoff 侧已记过一次）
      if (-not $env:YUTU_TOOL_IN_RUNNER) {
        try { [IO.File]::WriteAllText($ddP, (@{ date = $ddToday; n = ($ddN + 1) } | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false)) } catch { }
      }
    }
  }
  if ($drawBlocked) { }
  elseif ([string]::IsNullOrWhiteSpace($dprompt) -and [string]::IsNullOrWhiteSpace(([string]$da.tags))) {
    # 2026-11-14 她可能只填 tags 不填 prompt；只要有一个就别当成「没说要画什么」
    $result = '（想画什么呢？说一句我就画）'
  }
  elseif (-not $env:YUTU_TOOL_IN_RUNNER) {
    # 2026-11-18 03:40 图图拍板：画图后台化——同步画 25-90 秒期间她整轮失联。
    # handoff：台账落盘 + 拉后台执行体；画好的图由后台块内现有发送逻辑自动发回本对话。
    $jobId = 'draw' + (Get-Date -Format 'MMddHHmmss') + (Get-Random -Minimum 100 -Maximum 999)
    $jobDirP = Join-Path $toolDir 'state\async-jobs'
    try { New-Item -ItemType Directory -Force -Path $jobDirP | Out-Null } catch { }
    $lblTxt = $dprompt
    if ([string]::IsNullOrWhiteSpace($lblTxt)) { $lblTxt = [string]$da.tags }
    $lblTxt = ($lblTxt -replace '\s+', ' ').Trim()
    if ($lblTxt.Length -gt 20) { $lblTxt = $lblTxt.Substring(0, 20) }
    $jobObj = @{ id = $jobId; tool = 'draw_image'; label = ('画「' + $lblTxt + '」'); chatKey = [string]$ChatKey; owner = $(if ($trustedOwner) { '1' } else { '0' }); userText = ([string]$userText); args = ([string]$tc.function.arguments); started = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); status = 'running'; archive = ''; error = '' }
    $jobP = Join-Path $jobDirP ($jobId + '.json')
    [System.IO.File]::WriteAllText($jobP, ($jobObj | ConvertTo-Json -Compress -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
    $spawnOk = $true
    try { Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'async-tool-runner.ps1'),'-JobId',$jobId) -WindowStyle Hidden } catch { $spawnOk = $false; Say ('后台拉起失败: ' + $_.Exception.Message) }
    if ($spawnOk) {
      Say ('工具: draw_image → 后台 job ' + $jobId)
      $result = '（已经开画了：图在后台画（约半分钟到一分半），画好会自动发进这个对话。这轮正常回他的话，可以说"画着呢"，不许说"画好了/发你了"——画完才有东西发。存档路径画完会出现在后台任务清单里，想发抖音等画完再拿路径。）'
    } else {
      $result = '（画图后台通道这回没起来。照实说这回画不成，别装画了。）'
      try { Remove-Item $jobP -Force -ErrorAction SilentlyContinue } catch { }
    }
  } else {
    try {
      Say ('工具: 画图（' + $(if ($dprompt) { $dprompt.Substring(0, [Math]::Min(18, $dprompt.Length)) } elseif ($dpTags) { '[tags]' + $dpTags.Substring(0, [Math]::Min(14, $dpTags.Length)) } else { '[无参数]' }) + '）')
      # 2026-11-20 修秒败病灶：只传 tags 不传 prompt 的调用，以前 $pFile 写的是空串 → CogView 秒报「prompt 是空的」。
      # 现在 CogView 兜底路径也吃她的 tags（有 tag 用 tag，没 tag 用 prompt）。
      # 2026-11-20 补：15:42 案——$dpTags 为 null 时上面 Say 和这里的赋值都对 null 调方法，整次画图直接进异常分支没画。
      $dpromptSrc = $dprompt
      if ([string]::IsNullOrWhiteSpace($dpromptSrc)) { if ($dpTags) { $dpromptSrc = $dpTags } }
      $drawScript = Join-Path $toolDir 'draw-image.ps1'
      $tmpOut = Join-Path $env:TEMP ('yutu-draw-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.png')
      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = 'powershell.exe'
      $pFile = Join-Path $env:TEMP ('yutu-drawp-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
      [System.IO.File]::WriteAllText($pFile, $dpromptSrc, [System.Text.UTF8Encoding]::new($false))
      # 2026-11-11：她画「自己」时套外貌规格（并带三视图当参考）
      $ut0 = ''
      try { if (Get-Variable -Name userText -Scope 0 -ErrorAction SilentlyContinue) { $ut0 = [string]$userText } } catch { }
      # 2026-11-12 WB 回执：self 参数优先（模型显式声明比猜词可靠）；ut0 路径保持原样；dprompt 路径需显式自指或 >=2 个标志词
      $selfFlag = ($da -and $da.self -and $da.self -eq $true)
      # 2026-11-14 生图改成「她自己写 tag」：优先用她传的 tags；pose 直接点名骨架
      $dpTags = if ($da) { [string]$da.tags } else { '' }
      $dpTags = ($dpTags -replace '[\u200b\u200c\u200d\ufeff]', '').Trim()
      $dpPose = if ($da) { [string]$da.pose } else { '' }
      $dpPose = ($dpPose -replace '[\u200b\u200c\u200d\ufeff]', '').Trim()
      # 2026-11-16 12:55 图图拍板：style=3d 走 ThreeDStock 立体渲染（风景/动物/静物），默认 2d 动漫
      $dstyle = if ($da -and $da.style) { [string]$da.style } else { '' }
      if ($dstyle -ne '3d') { $dstyle = '2d' }
      $dpTagsCjk = ($dpTags -match '[\u4e00-\u9fa5]')
      $useOwnTags = ($dpTags.Length -ge 3) -and (-not $dpTagsCjk)
      if ($dpTags.Length -ge 3 -and $dpTagsCjk) { Say '她写的 tag 里混了中文，转交 zh2tag 处理' }
      if ($dpPose -ne '') { Say ('她点名姿势：' + $dpPose) }
      # 2026-11-12 补：否定句豁免（「不是画你自己」「别画你」这类会把 ut0 诈命中）
      $ut0Clean = $ut0 -replace '(不是|别|不要|不用|无需|甭|并非)\s*[^，。！？\s]{0,6}?画(你|你自己|自己|个你|张你|一张你)[^，。！？\r\n]{0,8}', ''
      $ut0Self = ($ut0Clean -match '画(你|你自己|自己|张你|一张你)|自画像|你的样子|你本人|长什么样|画个你')
      $dpSelfExplicit = ($dprompt -match '你自己|自画像|我自画像|我的样子|长什么样')
      $dpMarkerN = 0
      foreach ($mk in @('蓝紫','贝雷帽','鲸鱼发饰','呆毛','鲸鱼鳍','鲸鱼胸鳍')) { if ($dprompt -match [regex]::Escape($mk)) { $dpMarkerN++ } }
      $dpSelfByMarker = ($dpMarkerN -ge 2)
      # 2026-11-13 03:30 图图：展示型生图（「我在玩魔法」「给你看我的桌面」）——dprompt 第一人称日常动作 = 画她自己，
      # 否则会漏走 CogView 脸就不像。否定句（「不是画我」「别画成我」）先豁免。
      # hit3：第三人称画面 + 人设标志（模型常写「一个蓝紫头发的女孩在玩魔法」——画的就是她）
      $dpShowSelf = $false
      $dpCleanSelf = $dprompt -replace '(不是|别|不要|不用|无需|甭|并非)\s*[^，。！？\s]{0,6}(画|看成)[^，。！？\r\n]{0,4}(我|我本人|我自己)[^，。！？\r\n]{0,8}', ''
      # 委托结构豁免：「帮我画/替我画/让我画X」主体是 X 不是她
      $dpCleanSelf = $dpCleanSelf -replace '(帮|替|让|请)[^，。！？\s]{0,2}我[^，。！？\s]{0,4}(画|做|弄|写|生成|搜|查|找|修|改|拼)[^，。！？\r\n]{0,12}', ''
      $actWords = '(玩|吃|喝|啃|看|读|翻|画|写|练|学|试|做|弄|搞|拆|拼|捣鼓|研究|擦|洗|晒|收|摆|叠|织|追|听|唱|跳|躺|趴|坐|睡|窝|待|缩|钻|躲|蹲|站|走|跑|打盹|撸|抱|喂|戴|穿|举|挥|转|抛|吹|泡|煮|烤|冲|倒|浇|剪|修|装|施法|念咒|变魔术|折|捏|削|磨|敲|按|拧|戳|点|划|涂|描|刻|雕|粘|缝|补|绑|扎|串|腌|炖|蒸|炸|煎|拌|剥|切|剁)'
      if ($dpCleanSelf -match ('我(?!帮|想|要|们|给你画)[^，。！？\s]{0,8}' + $actWords)) { $dpShowSelf = $true }
      if ($dpCleanSelf -match '我(的|刚(画|做|捏|拼|搭|折|写|练)(好|完|成)?(的)?)[^，。！？]{0,12}(手办|模型|拼图|积木|魔方|画|小稿|涂鸦|手工|桌面|房间|屋子|书桌|窗台|床|台灯|杯子|书|猫|鲸鱼|收藏|新买的|收藏的)') { $dpShowSelf = $true }
      if (($dpCleanSelf -match '(蓝紫|蓝发|蓝紫色|贝雷帽|鲸鱼发饰|呆毛)') -and ($dpCleanSelf -match '(女孩|少女|小姑娘|她|yutu|自己)') -and ($dpCleanSelf -match $actWords)) { $dpShowSelf = $true }
      # yutu 是她的触发词，画 yutu 就是画她
      if (($dpCleanSelf -match 'yutu') -and ($dpCleanSelf -match $actWords)) { $dpShowSelf = $true }
      # 指人词+持物/展示动作 = 她在展示自己的东西（限持物，防「画个女孩跳舞」这类泛指请求被 LoRA 污染脸）
      if (($dpCleanSelf -match '(女孩|少女|小姑娘|她|yutu)') -and ($dpCleanSelf -match '(拿|握|举|抱|展示|晒)')) { $dpShowSelf = $true }
      # 2026-11-13 03:55 图图：单画物件模式——她晒自己的东西（魔方/手办/玩偶）的特写。
      # 实测：物件走人物管线 LoRA 必拉成人脸（训练集全人物照）；走 -Object（去人物 tag+不挂 LoRA+denoise 0.95）
      # 只认「纯物件」prompt：出现拿/握/举/抱等持物动作时仍走人物模式（她拿着展示更合理）
      $showObject = $false
      if (($dpCleanSelf -match '(魔方|手办|拼图|积木|玩偶|毛绒|模型|粘土|小稿|涂鸦|手工|折纸|收藏|摆件)') -and
          ($dpCleanSelf -notmatch '(女孩|少女|1girl|她自己|你自己|拿着|握着|举着|手里|手上|抱着|戴|穿)')) { $showObject = $true }
      if ($showObject) { Say '物件模式判定：单画她的物件特写（-Object，无人物）' }
      # 2026-11-18 合照模式判定：他说「画我和你在一起/合照/合影/我们俩」→ 双人构图。
      # 豁免：否定句（「不是合照」）；「我和你说/我跟你说」这种话头不算。
      $duoHint = $false
      try {
        $duoProbe = ($ut0Clean + ' ' + $dprompt)
        $duoClean = $duoProbe -replace '(我和你|我和他说?|我跟你说?)(说|讲|聊|商量|汇报)', ''
        $duoClean = $duoClean -replace '(不是|别|不要|不用|无需|甭|并非)\s*[^，。！？\s]{0,4}(合照|合影)', ''
        if ($duoClean -match '(我和你|你和我|我俩|我们俩|我们两个|合照|合影|跟我一起|和我一起|和你一起|跟你一起|两个人的照片|with me|two of us|together with me)') { $duoHint = $true }
      } catch { }
      if ($duoHint) { Say '合照判定：双人构图（Duo 模式，纯文生图+图图固定形象）' }
      $selfHint = $selfFlag -or $ut0Self -or $dpSelfExplicit -or $dpSelfByMarker -or $dpShowSelf -or $showObject -or $duoHint
      if ($dpShowSelf) { Say '展示生图判定：日常展示 → 画她自己（LoRA 管脸）' }
      if ($selfHint) { Say ('画自己判定：self参数=' + $selfFlag + ' ut0=' + $ut0Self + ' 显式=' + $dpSelfExplicit + ' 标志词=' + $dpMarkerN) }
      $canonImg = Join-Path $toolDir '外观\canon\鱼图-三视图-20261111.jpg'
      $selfArg = ''
      # 2026-11-12 WB 更正：CogView /images/generations 是纯文生图端点，-Ref 传的 image 字段被静默忽略（A/B 实测输出几乎一样），故不再传 -Ref，省 base64 开销
      # draw-image.ps1 的 $Ref 逻辑保留（以后换 img2img 端点还用得上）
      if ($selfHint) { $selfArg = ' -Self' ; Say '画自己 → 套外貌规格' }
      # 2026-11-12 图图批准：接本地 ComfyUI（Illustrious-XL img2img，25s/张，免实名免费用）
      #   ① 纯"标准照/长什么样"类请求 → 素材库标准照秒回
      #   ② 有场景需求 → 本地 img2img（中文经 zh2tag.py 翻成 danbooru tag）
      #   ③ 本地服务不在/失败 → 回退 CogView 现画
      $directAsset = $false
      $localDone = $false
      $localFail = $false
      $localNote = ''
      # 2026-11-20 03:40 图图反馈「画半天画不出来+作品不好看」：以前整套本地 ComfyUI 管线被 if($selfHint) 包死，
      # 非自画请求（比如她写的风景/花园 tag）全落 CogView——tag 不对味图就丑。改：所有画图都先试本地管线。
      $hasDrawSrc = (-not [string]::IsNullOrWhiteSpace($dprompt)) -or (-not [string]::IsNullOrWhiteSpace($dpTags))
      if ($selfHint -or $hasDrawSrc) {
        $isPlainPortrait = ($dprompt -match '标准照|立绘|长什么样|你本人|你的样子|自拍|照片') -and
                           ($dprompt -notmatch '窗|雨|雪|饭|吃|喝|睡|床|魔方|游戏|伞|星|街|沙发|椅|桌|书|猫|玩|菜|厨房|阳台|花|烟|地铁|海')
        if ($selfHint -and $isPlainPortrait) {
          $libP = Join-Path $toolDir '外观\素材库\鱼图-素材-站姿-标准.png'
          if (Test-Path $libP) {
            Copy-Item $libP $tmpOut -Force
            $directAsset = $true
            Say '画像请求 → 标准照素材（秒回）'
          }
        }
        if (-not $directAsset) {
          # 探活本地 ComfyUI
          $comfyOk = $false
          try {
            $r0 = Invoke-WebRequest -Uri 'http://127.0.0.1:8188/system_stats' -TimeoutSec 3 -UseBasicParsing -Proxy $null
            $comfyOk = ($r0.StatusCode -eq 200)
          } catch { $comfyOk = $false }
          if (-not $comfyOk) {
            Say '本地生图服务未运行 → 尝试拉起'
            try {
              Start-Process 'powershell.exe' -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $toolDir 'start-comfyui.ps1') + '"') -WindowStyle Hidden
              # 2026-11-14 起服务要等更久：内存紧的时候 ComfyUI 冷启动要 3-5 分钟（原来只等 60 秒就放弃）
              for ($w = 0; $w -lt 120; $w++) {
                Start-Sleep -Seconds 2
                try { $r0 = Invoke-WebRequest -Uri 'http://127.0.0.1:8188/system_stats' -TimeoutSec 2 -UseBasicParsing -Proxy $null; if ($r0.StatusCode -eq 200) { $comfyOk = $true; break } } catch { }
              }
            } catch { }
          }
          if ($comfyOk) {
            Try {
              $tagFile = Join-Path $env:TEMP ('yutu-tag-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
              $zh2 = Join-Path $toolDir 'zh2tag.py'
              $tagTxt = ''
              if ($useOwnTags) {
                # 她把 tag 写好了：直接用，不再走翻译层
                [IO.File]::WriteAllText($tagFile, $dpTags, [Text.UTF8Encoding]::new($false))
                $tagTxt = $dpTags
                Say '生图 tag：她自己写的（不走翻译层）'
              } elseif (Test-Path $zh2) {
                $pyExe = 'D:\Python315\python.exe'
                $tagTxt = (& $pyExe $zh2 $dprompt $tagFile 2>$null | Out-String).Trim()
              }
              if (-not (Test-Path $tagFile) -or (Get-Item $tagFile).Length -lt 3) {
                [IO.File]::WriteAllText($tagFile, $dpromptSrc, [Text.UTF8Encoding]::new($false))
              }
              # 2026-11-20 20:10 图图三连反馈（黑白女仆表情包案）：
              # ① 内容全错——她传 self=true + monochrome 题材 tag，画自己分支的彩色外貌锁词（紫发1.3/白毛衣等，权重1.15~1.3）
  #    把 monochrome/black and white 碾掉，出来彩色她自己吃饼干；②背景空白——tag 只有光线词没场景词，Illustrious 给纯色底；
  # ③比例幼态——全身图带 large eyes。工具层兜底，不指望她每次写对。
                try {
                $tFix = [IO.File]::ReadAllText($tagFile, [Text.Encoding]::UTF8).Trim()
                $tLow = $tFix.ToLower()
                $tChanged = $false
                $styleProbe = ($tLow + ' ' + $dprompt)
                if ($selfHint -and ($styleProbe -match '(?i)monochrome|greyscale|grayscale|black ?and ?white|lineart|line art|line drawing|sketch|silhouette|pixel art|flat color|white background|表情包|贴纸|剪影|黑白')) {
                  $selfHint = $false; $dpShowSelf = $false; $showObject = $false; $duoHint = $false
                  Say '题材优先：tag/prompt 带强风格词（黑白/线稿/贴纸类），放弃画自己（彩色外貌锁词会碾压题材），走 Scene 纯文生图'
                }
                # 2026-11-29 16:37 厨房案：画自己吃饭 tags 没写 solo → Illustrious 画了两个她；
                # 16:45 她想改，补的是自然语言 one girl standing alone——模型只认 danbooru 的 solo。
                # 人数保底：非合照且没写人数 → 补 solo, 1girl（自画必单人；tag 已明写人数/1boy 则尊重原意）。
                if (-not $duoHint -and ($tLow -notmatch '(?i)\b(solo|1girl|2girls|3girls|4girls|5girls|multiple girls|multiple boys|1boy|2boys|3boys|many people)\b')) {
                  if ($selfHint -or ($tLow -match '(?i)\b(girl|woman|lady|female|maiden|boy|man|person|people)\b')) {
                    $tFix = 'solo, 1girl, ' + $tFix
                    $tLow = 'solo, 1girl, ' + $tLow
                    $tChanged = $true
                    Say '人数保底：tag 没写人数 → 补 solo, 1girl（防多人构图）'
                  }
                }
                if ($tLow -match '(?i)sticker|chibi|emoji|表情包|贴纸' -and $tLow -notmatch '(?i)background') {
                  $tFix += ', white background'; $tChanged = $true; Say '贴纸/chibi → 补 white background'
                } elseif ($tLow -match '(?i)full body|standing|walking' -and $tLow -notmatch '(?i)background|scenery|indoors|outdoors|room|sky|forest|city|street|beach|cafe|park|garden|kitchen|bedroom|window|night|day|sunset|sunlight|rain|snow|office|school|shop|mountain|river|cloud') {
                  $tFix += ', detailed background, scenery'; $tChanged = $true; Say '全身图无场景词 → 补 detailed background（防纯色空白底）'
                }
                if ($tLow -match '(?i)full body' -and $tLow -match '(?i)large eyes') {
                  $tFix = ($tFix -replace '(?i)\s*,?\s*large\s+eyes', '') -replace ',\s*,', ','
                  $tChanged = $true; Say '全身图去掉 large eyes（大眼+全身=幼态比例）'
                }
                if ($tChanged) {
                  [IO.File]::WriteAllText($tagFile, $tFix, [Text.UTF8Encoding]::new($false))
                  $tagTxt = $tFix
                }
              } catch { }
              Say ('本地生图 tag：' + $tagTxt)
              $localScript = Join-Path $toolDir 'draw-image-local.ps1'
              # 2026-11-12 图图反馈「两幅构图一样」→ 按场景分级 denoise：强姿势 0.85，普通 0.80
              # 2026-11-13 03:20 WB 对齐定稿配方：LoRA 管脸之后不再靠 IPA 和 denoise 1.0
              # 定稿三铁律：底图管氛围 / 骨架管肢体 / prompt 管服装道具；普通 0.75，姿势路径 0.78+CN
              $dn = 0.75
              # 2026-11-12 ControlNet：命中姿势词 → 用预置骨架锁姿势（LoRA 已接管脸与画风，锚图底可保留）
              $poseMap = [ordered]@{
                '抱膝' = '抱膝.png'; '盘腿' = '盘腿坐.png'; '侧躺' = '侧躺.png'; '伸懒腰' = '伸懒腰.png'
                '蹲下' = '蹲下伸手.png'; '蹲' = '蹲.png'; '躺' = '躺.png'; '趴' = '趴.png'
                '挥手' = '挥手.png'; '比耶' = '比耶.png'; '坐' = '坐.png'; '跑' = '跑.png'
              }
              $poseFile = ''
              # 优先用她点名的姿势（更准），没点名再按 prompt 里的姿势词猜
              if ($dpPose -ne '') {
                foreach ($pk in $poseMap.Keys) {
                  if ($dpPose -eq $pk -or $dpPose -like ('*' + $pk + '*')) {
                    $cand = Join-Path $toolDir ('外观\poses\' + $poseMap[$pk])
                    if (Test-Path $cand) { $poseFile = $cand; break }
                  }
                }
                if (-not $poseFile) { Say ('姿势名没认出来：' + $dpPose + '（去按 prompt 猜）') }
              }
              if (-not $poseFile) {
                # 2026-11-14 她不填 pose 时，从她自己的 tag 反推姿势（sitting on bench → 坐 骨架）
                $tp = (($dpTags + ' ' + $dprompt) -replace '\s+', ' ')
                $tagPose = ''
                if ($tp -match '(?i)\bsquatting\b|\bcrouching\b') { $tagPose = '蹲' }
                elseif ($tp -match '(?i)lying on side|on side') { $tagPose = '侧躺' }
                elseif ($tp -match '(?i)lying on (back|bed)|on back') { $tagPose = '躺' }
                elseif ($tp -match '(?i)on stomach|lying on front') { $tagPose = '趴' }
                elseif ($tp -match '(?i)hugging own knees') { $tagPose = '抱膝' }
                elseif ($tp -match '(?i)crossed legs|lotus') { $tagPose = '盘腿坐' }
                elseif ($tp -match '(?i)\bseated\b|\bsitting\b|sitting on') { $tagPose = '坐' }
                elseif ($tp -match '(?i)\bstanding\b') { $tagPose = '站' }
                elseif ($tp -match '(?i)\bwaving\b') { $tagPose = '挥手' }
                elseif ($tp -match '(?i)v sign') { $tagPose = '比耶' }
                elseif ($tp -match '(?i)stretching') { $tagPose = '伸懒腰' }
                elseif ($tp -match '(?i)\brunning\b') { $tagPose = '跑' }
                if ($tagPose -ne '' -and $poseMap.Contains($tagPose)) {
                  $cand = Join-Path $toolDir ('外观\poses\' + $poseMap[$tagPose])
                  if (Test-Path $cand) { $poseFile = $cand; Say ('按她的 tag 认姿势：' + $tagPose) }
                }
              }
              if (-not $poseFile) {
                foreach ($pk in $poseMap.Keys) {
                  if ($dprompt -like ('*' + $pk + '*')) {
                    $cand = Join-Path $toolDir ('外观\poses\' + $poseMap[$pk])
                    if (Test-Path $cand) { $poseFile = $cand; break }
                  }
                }
              }
              $cnArg = ''
              $ipArg = ''
              $objArg = ''
              # 2026-11-18 合照：锚图/骨架全是单人，Duo 走纯文生图——不换锚图、不挂骨架
              if ($duoHint) { $poseFile = ''; Say '合照模式：不挂单人骨架（构图全交她写的两人 tag）' }
              # 2026-11-16 18:00（图图报「拿花的手崩成拳头贴脸、人还小」）：手持物品类换捧杯锚图——
              # 默认害羞锚图锁全身站姿，全身下手持物必崩、脸还小；捧杯锚图自带半身手持构图（底图管构图是定稿原理）
              $refArg = ''
              try {
                $hdProbe = ($dprompt + ' ' + $tagTxt)
                if ($selfHint -and $hdProbe -match '拿|捧|握|举|端着|(?i)holding|(?i)hand up|(?i)flower in hand' -and -not $duoHint) {
                  $hdRef = Join-Path $toolDir '外观\素材库\鱼图-素材-吃喝-捧杯.png'
                  if (Test-Path $hdRef) { $refArg = ' -Ref "' + $hdRef + '"'; Say '手持物品类 → 换捧杯锚图（半身手持构图）' }
                }
              } catch { }
              # 2026-11-21 00:13 图图反馈「画画被底图限制」：自画分支是 img2img，锚图（害羞/捧杯）锁死构图——
              # 她写的场景/动作 tag（坐窗边/咖啡厅/下雨/躺着）全被锚图压回同一构图。新增自画自由构图档：
              # 她的 tag 有场景/构图意图且没走骨架/标准照时，改纯文生图（LoRA 管脸不靠锚图），锚图只留给标准照/半身日常。
              $selfFree = $false
              try {
                $freeProbe = (($dpTags + ' ' + $dprompt).ToLower())
                if ($selfHint -and -not $poseFile -and -not $duoHint -and ($freeProbe -match '(?i)full body|indoors|outdoors|scenery|background|cafe|coffee shop|park|street|room|bedroom|classroom|beach|garden|rain|snow|sunset|night|bench|window|library|kitchen|rooftop|flower field|field|forest|river|lake|city|alley|shop|office|tent|campfire')) {
                  $selfFree = $true
                  $refArg = ''
                  Say '自画自由构图：tag 带场景/构图意图，锚图会锁死构图 → 纯文生图（LoRA 管脸）'
                }
              } catch { }
              if ($showObject -and -not $duoHint) {
                # 物件模式：denoise 0.95（底图只贡献画风不贡献构图，防人物残影）+ -Object（无人物 tag、不挂 LoRA）
                $dn = 0.95
                $objArg = ' -Object'
                Say '物件模式：denoise 0.95 + Object（无人物）'
              }
              elseif ($poseFile -and $selfHint) {
                # 2026-11-13 实测：0.78+CN1.0 压不住坐姿（出图站着）；0.85+CN1.2 坐姿稳定、玩偶也在怀里
                $dn = 0.85
                $cnArg = ' -PoseFile "' + $poseFile + '" -CnStrength 1.2'
                # 2026-11-13 IP-Adapter 出局（实测画质不及锚图底图继承），姿势路径不再挂 IPA
                $styleTag = '(masterpiece:1.2), (best quality:1.1), (very detailed:1.15), soft lighting, luminous, glowing skin, detailed eyes, layered hair, glossy hair, thin lineart, depth of field'
                $tagTxt2 = (([IO.File]::ReadAllText($tagFile, [Text.Encoding]::UTF8)).Trim() + ', ' + $styleTag)
                [IO.File]::WriteAllText($tagFile, $tagTxt2, [Text.UTF8Encoding]::new($false))
                Say ('本地生图 用骨架：' + (Split-Path $poseFile -Leaf) + '（denoise 0.85 + CN 1.2，LoRA 管脸）')
              }
              $duoArg = ''
              if ($duoHint) { $duoArg = ' -Duo' }
              # 2026-11-30 17:15 撤销画风参照：IPA 三轮实测污染随权重走（灰裙→蓝紫泛色→天降鲸鱼+发色漂白），
              # 对「画自己」这种身份敏感场景此路不通。恢复无 IPA 基线（17:00 sunset-test2 为当天最佳）；
              # 脸部精修加强（FaceDetailer guide640/max1536/denoise0.45/cycle2）保留。风格深修归训练线。
              $styleRefArg = ''
              $styleRefImg = Join-Path $toolDir '外观\素材库\画风参考-细腻柔光-20261130.jpg'
              if ($false -and $selfHint -and -not $duoHint -and -not $objArg -and $dstyle -ne '3d' -and (Test-Path $styleRefImg)) {
                $styleRefArg = ' -IpWeight 0.55 -IpEnd 0.55 -IpRef "' + $styleRefImg + '"'
                Say '画风参照：自画挂 IP-Adapter 细腻柔光参照（0.55/end0.55）'
              }
              # 2026-12-02 图图拍板：两轮 A/B 证明 TEX-PASS 无可见收益，默认自画跳过（代码保留，特殊材质可手动开）。
              # 仅自画（$selfHint）且非纯物件绘制（$objArg 空）时追加 -NoTexPass；物件/3D/非自画 Scene 分支不追加。
              $noTexArg = ''
              # 2026-12-04 生图清单：把中文标签传给本地生图脚本 → 同标签=同种子，并写入 draw-manifest.jsonl
              $labelArg = ''
              if ($lblTxt) { $labelArg = ' -Label "' + ($lblTxt -replace '"', '') + '"' }
              if ($selfHint -and -not $objArg) { $noTexArg = ' -NoTexPass' }
              if ($selfFree) {
                # 自画自由构图：纯文生图 + 保留 LoRA 与外貌锁词（脸靠 LoRA，构图全交 tag）；不带 -Scene（Scene 会清 LoRA 排身份）
                $localArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $localScript + '" -PromptFile "' + $tagFile + '" -Txt2Img -Width 832 -Height 1216' + $styleRefArg + $noTexArg + $labelArg + ' -OutFile "' + $tmpOut + '"'
              } else {
                $localArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $localScript + '" -PromptFile "' + $tagFile + '" -Denoise ' + $dn + $cnArg + $ipArg + $objArg + $refArg + $duoArg + $styleRefArg + $noTexArg + $labelArg + ' -OutFile "' + $tmpOut + '"'
              }
              # 2026-11-16 12:55 3D 画风分支：ThreeDStock 立体渲染底模（无锚图/无骨架/无 LoRA，构图全交提示词）
              if ($dstyle -eq '3d' -and $selfHint) {
                $dstyle = '2d'
                Say '3D 请求但这张画的是她自己 → 回退 2D（她的脸只长在 Illustrious 的 LoRA 里）'
              }
              if ($dstyle -eq '3d') {
                # 提示词兜底：她忘带风格词也保底立体渲染质感
                $t3 = ([IO.File]::ReadAllText($tagFile, [Text.Encoding]::UTF8)).Trim()
                if ($t3 -notmatch '(?i)3d render|3d style|cgi') { $t3 = $t3 + ', 3d render style, volumetric lighting, highly detailed, best quality' }
                [IO.File]::WriteAllText($tagFile, $t3, [Text.UTF8Encoding]::new($false))
                $w3 = 1024; $h3 = 1024
                if ($dsize -match '^(\d+)x(\d+)$') { $w3 = [int]$Matches[1]; $h3 = [int]$Matches[2] }
                $localArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $localScript + '" -PromptFile "' + $tagFile + '" -Txt2Img -Allow3D -VPred -Ckpt ThreeDStock-v30 -Cfg 4 -Lora none -Width ' + $w3 + ' -Height ' + $h3 + $labelArg + ' -OutFile "' + $tmpOut + '"'
                Say ('3D 模式：ThreeDStock + v-pred + CFG4，' + $w3 + 'x' + $h3)
              }
              # 2026-11-20 非自画 → 本地纯文生图（-Scene：不挂她的 LoRA/锚图/骨架，Illustrious 直吃她的 tag）。
              # 以前非自画全落 CogView，她写的 danbooru tag 完全没用上，图又丑又不对味——「作品不好看」的主因。
              if (-not $selfHint -and $dstyle -ne '3d') {
                $w2 = 832; $h2 = 1216
                if ($dsize -match '^(\d+)x(\d+)$') { $w2 = [int]$Matches[1]; $h2 = [int]$Matches[2] }
                $localArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $localScript + '" -PromptFile "' + $tagFile + '" -Txt2Img -Scene -Lora none -Width ' + $w2 + ' -Height ' + $h2 + $labelArg + ' -OutFile "' + $tmpOut + '"'
                Say ('非自画 → 本地纯文生图（Scene 模式，Illustrious 直吃 tag，' + $w2 + 'x' + $h2 + '）')
              }
              # 2026-11-13 用户定稿：本地画失败先自救一次；两次都不成就不许偷偷换 CogView（画风会整个变）
              for ($localTry = 1; $localTry -le 2; $localTry++) {
                Remove-Item $tmpOut -Force -ErrorAction SilentlyContinue
                $psi2 = New-Object System.Diagnostics.ProcessStartInfo
                $psi2.FileName = 'powershell.exe'
                $psi2.Arguments = $localArgs
                $psi2.RedirectStandardOutput = $true
                $psi2.RedirectStandardError = $true
                $psi2.UseShellExecute = $false
                $psi2.CreateNoWindow = $true
                $dp2 = [System.Diagnostics.Process]::Start($psi2)
                $null = $dp2.StandardOutput.ReadToEnd()
                $localNote = $dp2.StandardError.ReadToEnd()
                $null = $dp2.WaitForExit(480000)
                if ((Test-Path $tmpOut) -and (Get-Item $tmpOut).Length -ge 3000) {
                  $localDone = $true
                  Say '本地生图成功'
                  break
                }
                Say ('本地生图失败（第 ' + $localTry + ' 次）：' + ($localNote -replace '\s+', ' ').Trim())
                if ($localTry -lt 2) {
                  $up = $false
                  try { $null = Invoke-WebRequest 'http://127.0.0.1:8188/system_stats' -TimeoutSec 3 -Proxy $null; $up = $true } catch { }
                  if (-not $up) {
                    Say '本地画图服务掉了，拉起来再试一次'
                    try { Start-Process 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',(Join-Path $toolDir 'start-comfyui.ps1')) -WindowStyle Hidden } catch { }
                    Start-Sleep -Seconds 12
                  } else {
                    Start-Sleep -Seconds 3
                  }
                }
              }
              if (-not $localDone) {
                if ($selfHint) {
                  # 自画：两次都不成就不许偷偷换 CogView（画风变=脸不像，宁可不画）
                  $localFail = $true
                  Say '[画图失败] 本地两次都没出图，不回退 CogView（宁可不画，也不给她发画风错的图）'
                } else {
                  # 2026-11-20 非自画：两次都失败就回退 CogView（prompt=tags 已兜底，有图总比没图强）
                  Say '[画图降级] 本地两次都没出图 → 非自画回退 CogView'
                }
                try {
                  Add-Content -Path (Join-Path $toolDir 'state\draw-fail.log') -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + "`t" + ($localNote -replace '\s+', ' ')) -Encoding UTF8
                } catch { }
              }
              Remove-Item $tagFile -Force -ErrorAction SilentlyContinue
            } Catch {
              Say ('本地生图异常 → 回退 CogView：' + $_.Exception.Message)
            }
          } else {
            if ($selfHint) {
              # 2026-11-14 不再偷偷换 CogView：服务没起来就明说没画成（画风错的图不如不画）
              $localFail = $true
              Say '[画图失败] 本地画图服务没起来（这台机内存紧，冷启动要三五分钟），这次没画，过会儿再让我画'
              try { Add-Content -Path (Join-Path $toolDir 'state\draw-fail.log') -Value ((Get-Date -Format 'MM-dd HH:mm:ss') + ' comfyui-not-up') -Encoding UTF8 } catch { }
            } else {
              # 2026-11-20 非自画：本地没起来就回退 CogView（prompt 已用 tags 兜底，不会再秒败）
              Say '本地画图服务没起来 → 非自画回退 CogView'
            }
          }
        }
      }

      $dse = $localNote
      if (-not $directAsset -and -not $localDone -and -not $localFail) {
        $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $drawScript + '" -PromptFile "' + $pFile + '" -Size "' + $dsize + '" -OutFile "' + $tmpOut + '"' + $selfArg
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $dp = [System.Diagnostics.Process]::Start($psi)
        $null = $dp.StandardOutput.ReadToEnd()
        $dse = $dp.StandardError.ReadToEnd()
        $null = $dp.WaitForExit(420000)
      }
      if ($localFail) {
        $result = '（这次没画成：本地画图服务报错了，我已经记进日志了，过一会儿再让我画一次吧）'
      } elseif (-not (Test-Path $tmpOut) -or (Get-Item $tmpOut).Length -lt 3000) {
        $emsg = $dse.Trim()
        if ($emsg.Length -gt 80) { $emsg = $emsg.Substring(0, 80) }
        $result = '（图没画出来，' + $emsg + '）'
      } else {
        # 2026-11-20 18:06 图图案：17:57 那张黑白女仆表情包其实画成功了，但发图时 NapCat 连不上
        # （「无法连接到远程服务器」）→ 异常直接跳 catch，留档代码在发图之后没执行到 → 整张图丢，
        # 她以为没画成，重画了个河狸奶酪糊弄过去。修：图一生成立刻留档（发图前），发图带 3 次重试。
        $keepP = ''
        try {
          $keepDir = Join-Path $toolDir 'generated'
          if (-not (Test-Path $keepDir)) { New-Item -ItemType Directory -Path $keepDir -Force | Out-Null }
          $keepP = Join-Path $keepDir ('herdraw-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.png')
          Copy-Item $tmpOut $keepP -Force
          $keepLeaf = 'generated\' + (Split-Path $keepP -Leaf)
          Say ('留档（发图前先存，防发送失败丢图）：' + (Split-Path $keepP -Leaf))
        } catch { }
        $imgB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($tmpOut))
        $qqCfg = Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        # 2026-11-05 修：图发给「当前正在说话的人」，原来写死成图图，导致别人要图她说"发过去了"其实发给了图图
        $drawApi = '/send_private_msg'
        $drawBody = $null
        $drawSkipSend = $false
        if ($ChatKey -match '^private-(\d+)$') {
          $peerQq = [long]$matches[1]
          $drawBody = @{ user_id = $peerQq; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $imgB64 } }) } | ConvertTo-Json -Compress -Depth 6
        } elseif ($ChatKey -match '^g(\d+)$') {
          $drawApi = '/send_group_msg'
          $drawBody = @{ group_id = [long]$matches[1]; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $imgB64 } }) } | ConvertTo-Json -Compress -Depth 6
        } elseif ($ChatKey -match '^douyin-') {
          # 2026-11-16 17:12：值守场景（巡场看视频/自主发作品）画的图不发 QQ 只留档——发作品流程要的是存档路径，不是把半成品图轰炸图图私信
          $drawSkipSend = $true
        } else {
          $drawBody = @{ user_id = [long]$qqCfg.targets[0]; message = @(@{ type = 'image'; data = @{ file = 'base64://' + $imgB64 } }) } | ConvertTo-Json -Compress -Depth 6
        }
        if ($drawSkipSend) {
          Say '值守画图：只留档不发消息'
        } else {
          # 2026-11-20：发图失败（NapCat 瞬断）重试 3 次，间隔 3 秒；重试耗尽才抛异常
          $drawSent = $false
          for ($drTry = 1; $drTry -le 3 -and -not $drawSent; $drTry++) {
            try {
              $drawResp = Invoke-RestMethod ('http://' + $qqCfg.host + ':' + $qqCfg.port + $drawApi) -Method POST -Headers @{ Authorization = ('Bearer ' + $qqCfg.token); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($drawBody)) -TimeoutSec 60
              if ($drawResp.retcode -ne 0) { throw ('发图失败 retcode=' + $drawResp.retcode) }
              $drawSent = $true
              Say ('已发图：' + $dprompt.Substring(0, [Math]::Min(20, $dprompt.Length)))
            } catch {
              if ($drTry -ge 3) { throw }
              Say ('发图第 ' + $drTry + ' 次失败，3 秒后重试：' + $_.Exception.Message)
              Start-Sleep -Seconds 3
            }
          }
        }
        try {
          . (Join-Path $toolDir 'lived.ps1')
          $dWhat0 = ($dprompt -replace '\s+', ' ').Trim()
          if ([string]::IsNullOrWhiteSpace($dWhat0)) { $dWhat0 = (([string]$da.tags) -replace '\s+', ' ').Trim() }
          if ($dWhat0.Length -gt 36) { $dWhat0 = $dWhat0.Substring(0, 36) }
          $dWhat = '画了一张「' + $dWhat0 + '」发给他了'
          Add-Lived -ToolDir $toolDir -Src 'draw' -Kind 'draw' -What $dWhat -Detail $keepLeaf
        } catch { }
        Remove-Item $tmpOut -Force -ErrorAction SilentlyContinue
        Remove-Item $pFile -Force -ErrorAction SilentlyContinue
        if ($drawSkipSend) {
          $result = '（画好了，没有发消息打扰谁。存档路径：' + $keepP + '——要发抖音就把这个路径填进 douyin_post 的 images，或拿去 make_video 当画面。）'
        } else {
          $result = '（画好了，已经发给他了。图里画的是：' + $dprompt.Substring(0, [Math]::Min(30, $dprompt.Length)) + '。图存档在：' + $keepP + '——想拿它发抖音作品或做视频就用这个路径。）'
        }
      }
    } catch {
      $em = $_.Exception.Message
      try { Say ('画图异常: ' + $em) } catch { }
      try { if ($_.ScriptStackTrace) { Say ('画图堆栈: ' + ($_.ScriptStackTrace -replace '\r?\n', ' | ')) } } catch { }
      if ($em.Length -gt 60) { $em = $em.Substring(0, 60) }
      # 2026-11-20：图已留档时（发图环节挂的）如实告知路径，她可以重发，不用整张重画
      if ($keepP -and (Test-Path $keepP)) {
        $result = '（图已经画好了，留档在：' + $keepP + '。但发出去的时候断了：' + $em + '。想给他就直接把这个文件发过去，别重画。）'
      } else {
        $result = '（画图失败：' + $em + '）'
      }
    }
  }
}

# ---- qzone_post：发说说（草稿审核制）
if (-not $result -and $name -eq 'qzone_post') {
  $qArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
  $postTxt = ([string]$qArgs.text).Trim()
  $postSend = [bool]$qArgs.send
  Say '工具: 发说说'
  if (-not $trustedOwner) { $result = '（说说只有图图让我发才发，这儿先不写）' }
  elseif ($postTxt.Length -lt 8) { $result = '（太短了，说句话再说）' }
  elseif ($postTxt.Length -gt 120) { $result = '（太长了，说说就一两句话，砍短点）' }
  elseif ($postTxt -match 'https?://|www\.') { $result = '（说说里别放链接）' }
  else {
    $draftP = Join-Path $toolDir 'state\qzone-draft.json'
    $dayP = Join-Path $toolDir 'state\qzone-post-day.txt'
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $dayUsed = 0
    if (Test-Path $dayP) {
      $dl = (Get-Content $dayP -Raw -Encoding UTF8).Trim()
      if ($dl -like ($today + '*')) { $dayUsed = [int](($dl -split '\|')[1]) }
    }
    if ($postSend) {
      if (-not (Test-Path $draftP)) { $result = '（没有待发的草稿，先写一条给我看）' }
      elseif ($dayUsed -ge 1) { $result = '（今天已经发过一条说说了，明天再说）' }
      elseif ($env:QZONE_POST_DRY -eq '1') { $result = '（演练：本来要发「' + $postTxt + '」）' }
      else {
        $tmp = Join-Path $env:TEMP ('qzpost-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.txt')
        [IO.File]::WriteAllText($tmp, $postTxt, [Text.UTF8Encoding]::new($false))
        $out = & 'D:\Python315\python.exe' (Join-Path $toolDir 'qzone-post.py') --text-file $tmp 2>&1 | Out-String
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        if ($out -match '"posted": ?true') {
          Remove-Item $draftP -Force -ErrorAction SilentlyContinue
          [IO.File]::WriteAllText($dayP, ($today + '|' + ($dayUsed + 1)), [Text.UTF8Encoding]::new($false))
          Say '说说：已发'
          $result = '（说说真发出去了）'
        } else {
          $err = ($out -replace '\s+', ' ').Trim()
          if ($err.Length -gt 120) { $err = $err.Substring(0, 120) }
          $result = '（说说没发出去：' + $err + '）'
        }
      }
    } else {
      # 2026-11-06 图图：「她发出来的动态都很没质量没意思」——空泛就当场重写一版，素材用今天真发生的事
      $generic = $postTxt -match '心情|挺好|还行|有点累|有点困|不知道|没什么|无聊|发呆|安静'
      $concrete = $postTxt -match '群|书|房间|窗|猫|鱼|咖啡|魔方|歌|雨|雪|吃|喝|笑|骂|图图|梦|魔|作业|课|键盘'
      if ($postTxt.Length -lt 22 -or ($generic -and -not $concrete)) {
        try {
          $mat = ''
          $matP = Join-Path $toolDir 'state\post-material.txt'
          if (Test-Path $matP) { $mat = ([IO.File]::ReadAllText($matP, [Text.Encoding]::UTF8)).Trim() }
          $lm = @()
          $llP = Join-Path $toolDir 'life-log.txt'
          if (Test-Path $llP) { $lm = @(Get-Content $llP -Encoding UTF8 -Tail 8) }
          $sm = @()
          $mnP = Join-Path $toolDir 'memory-seen.md'
          if (Test-Path $mnP) { $sm = @(Get-Content $mnP -Encoding UTF8 -Tail 4) }
          $matAll = (@($mat) + @($lm) + @($sm) | Where-Object { $_ -and $_.Trim() }) -join "`n"
          if ($matAll.Length -gt 1200) { $matAll = $matAll.Substring($matAll.Length - 1200) }
          $sysMsg = '你是鱼图（住在群里的蓝发女孩，说话口语、短句）。写一条 QQ 空间说说：只写一件具体的小事或者一句吐槽，20-60 字，要有人能接话的细节（谁说了什么、你干了什么、看到什么）。不要总结心情，不要「今天挺好/有点困」，不要表情包式凑字。只给正文。'
          $usrMsg = '今天真实发生的事（素材）：' + "`n" + $matAll + "`n`n她的原草稿（太虚）：" + $postTxt
          $b2 = @{ model = 'deepseek-chat'; messages = @(@{ role = 'system'; content = $sysMsg }, @{ role = 'user'; content = $usrMsg }); max_tokens = 300; temperature = 1.0 } | ConvertTo-Json -Depth 8 -Compress
          $key2 = (Get-Content (Join-Path $toolDir 'deepseek-key.txt') -Raw -Encoding UTF8).Trim()
          $wr2 = Invoke-WebRequest -Uri 'https://api.deepseek.com/chat/completions' -Method Post -Headers @{ Authorization = ('Bearer ' + $key2); 'Content-Type' = 'application/json' } -Body ([Text.Encoding]::UTF8.GetBytes($b2)) -TimeoutSec 90 -UseBasicParsing
          $j2 = ([Text.Encoding]::UTF8.GetString($wr2.RawContentStream.ToArray())) | ConvertFrom-Json
          $newTxt = [string]$j2.choices[0].message.content
          $newTxt = ($newTxt -replace "`r", '').Trim()
          if ($newTxt.Length -ge 8 -and $newTxt.Length -le 120) { $postTxt = $newTxt; Say ('说说：空泛 → 用今天的真事重写（' + $postTxt + '）') }
        } catch { }
      }
      $draft = [ordered]@{ ts = (Get-Date -Format 'yyyy-MM-dd HH:mm'); text = $postTxt }
      New-Item -ItemType Directory -Path (Split-Path $draftP) -Force | Out-Null
      [IO.File]::WriteAllText($draftP, ($draft | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
      $qc = Get-Content (Join-Path $toolDir 'qq-config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
      $mBody = @{ user_id = [long]$qc.selfId; message = @(@{ type = 'text'; data = @{ text = ('想发条说说：' + $postTxt + "`n" + '发不发？回「发吧」我就发，回「算了」就不发。') } }) } | ConvertTo-Json -Depth 6
      foreach ($tgt in @($qc.targets)) {
        try { Invoke-RestMethod -Uri (('http://' + $qc.host + ':' + $qc.port + '/send_private_msg')) -Method Post -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($mBody)) -TimeoutSec 15 | Out-Null } catch { }
      }
      $result = '（草稿发给图图过目了，他回「发吧」你再用 send=true 发出去）'
    }
  }
}

# ---- pc_do：真的动电脑（截图/点击/按键/输入/拖动/滚动）2026-11-06
if (-not $result -and $name -eq 'pc_do') {
  $pArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
  $act = ([string]$pArgs.action).Trim().ToLower()
  $pyExe = 'D:\Python315\python.exe'
  $pyScr = Join-Path $toolDir 'pc-act.py'
  Say ('工具: 操作电脑（' + $act + '）')
  if ($act -eq 'shot') {
    $outP = Join-Path $toolDir ('generated\shot-' + (Get-Date -Format 'HHmmss') + '.png')
    New-Item -ItemType Directory -Path (Join-Path $toolDir 'generated') -Force | Out-Null
    $r1 = & $pyExe $pyScr shot --out $outP 2>&1 | Out-String
    if ($r1 -match '"ok": ?true') { $result = ('（截好了：' + $outP + '；想看内容就调 look，path 填这个）') }
    else { $result = ('（截图失败：' + ($r1 -replace '\s+', ' ').Trim() + '）') }
  } elseif ($act -eq 'click') {
    $cx = [int]$pArgs.x; $cy = [int]$pArgs.y
    if ($cx -le 0 -and $cy -le 0) { $result = '（要给我 x y 坐标）' }
    else {
      $r1 = & $pyExe $pyScr click --x $cx --y $cy 2>&1 | Out-String
      if ($r1 -match '"ok": ?true') { $result = ('（点了 ' + $cx + ',' + $cy + '）') } else { $result = '（点不动：' + ($r1 -replace '\s+', ' ').Trim() + '）' }
    }
  } elseif ($act -eq 'key') {
    $kk = [string]$pArgs.keys
    if (-not $kk) { $result = '（要给我 keys，比如 enter / win / ctrl+s）' }
    else {
      $r1 = & $pyExe $pyScr key --keys $kk 2>&1 | Out-String
      if ($r1 -match '"ok": ?true') { $result = ('（按了 ' + $kk + '）') } else { $result = '（按键失败：' + ($r1 -replace '\s+', ' ').Trim() + '）' }
    }
  } elseif ($act -eq 'type') {
    $txt = [string]$pArgs.text
    if (-not $txt) { $result = '（要给我 text）' }
    else {
      $tf = Join-Path $env:TEMP ('pcact-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
      [IO.File]::WriteAllText($tf, $txt, [Text.UTF8Encoding]::new($false))
      $r1 = & $pyExe $pyScr type --text-file $tf 2>&1 | Out-String
      Remove-Item $tf -Force -ErrorAction SilentlyContinue
      if ($r1 -match '"ok": ?true') { $result = ('（输入了 ' + $txt.Length + ' 个字：' + $txt.Substring(0, [Math]::Min(20, $txt.Length)) + '）') } else { $result = '（输入失败：' + ($r1 -replace '\s+', ' ').Trim() + '）' }
    }
  } elseif ($act -eq 'drag') {
    $r1 = & $pyExe $pyScr drag --x1 ([int]$pArgs.x1) --y1 ([int]$pArgs.y1) --x2 ([int]$pArgs.x2) --y2 ([int]$pArgs.y2) 2>&1 | Out-String
    if ($r1 -match '"ok": ?true') { $result = '（拖好了）' } else { $result = '（拖动失败：' + ($r1 -replace '\s+', ' ').Trim() + '）' }
  } elseif ($act -eq 'scroll') {
    $amt = if ($pArgs.amount) { [int]$pArgs.amount } else { -500 }
    $null = & $pyExe $pyScr scroll --amount $amt 2>&1 | Out-String
    $result = ('（滚了 ' + $amt + '）')
  } elseif ($act -eq 'pos') {
    $r1 = & $pyExe $pyScr pos 2>&1 | Out-String
    $result = ('（屏幕/鼠标：' + ($r1 -replace '\s+', ' ').Trim() + '）')
  } else { $result = '（action 只能是 shot/click/key/type/drag/scroll/pos）' }
  # 自动记账：她刚才自己动过什么（不用她记得调 activity）
  try {
    $autoP = Join-Path $toolDir 'state\activity.json'
    $autoObj = [ordered]@{ doing = ''; level = ''; note = ''; shot = ''; updated = ''; last = ''; lastShot = '' }
    if (Test-Path $autoP) {
      $prev = [IO.File]::ReadAllText($autoP, [Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($k in @('doing','level','note','shot','updated','last','lastShot')) { if ($prev.PSObject.Properties[$k]) { $autoObj[$k] = [string]$prev.$k } }
    }
    $autoObj['last'] = ('pc_do:' + $act)
    $autoObj['updated'] = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    if ($act -eq 'shot' -and $outP) { $autoObj['lastShot'] = [string]$outP }
    New-Item -ItemType Directory -Path (Split-Path $autoP) -Force | Out-Null
    [IO.File]::WriteAllText($autoP, ($autoObj | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
  } catch { }
}

# ---- adb_do：真的操作手机（截图/点击/滑动/按键/启动 App）2026-11-06
if (-not $result -and $name -eq 'adb_do') {
  $dArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
  $dAct = ([string]$dArgs.action).Trim().ToLower()
  $pyExe2 = 'D:\Python315\python.exe'
  $adbScr = Join-Path $toolDir 'adb-act.py'
  Say ('工具: 操作手机（' + $dAct + '）')
  $argv = @($adbScr, $dAct)
  if ($dAct -eq 'tap') { $argv += @('--x', [string][int]$dArgs.x, '--y', [string][int]$dArgs.y) }
  elseif ($dAct -eq 'swipe') { $argv += @('--x', [string][int]$dArgs.x, '--y', [string][int]$dArgs.y, '--x2', [string][int]$dArgs.x2, '--y2', [string][int]$dArgs.y2, '--ms', [string][int]$dArgs.ms) }
  elseif ($dAct -eq 'key') { $argv += @('--key', [string]$dArgs.key) }
  elseif ($dAct -eq 'start' -or $dAct -eq 'pkgs') {
    if ([string]$dArgs.pkg) { $argv += @('--pkg', [string]$dArgs.pkg) }
    if ([string]$dArgs.name) { $env:YUTU_APP_NAME = [string]$dArgs.name }
  }
  elseif ($dAct -eq 'shell') { $argv += @('--cmd', [string]$dArgs.cmd) }
  elseif ($dAct -eq 'shot') {
    $outP2 = Join-Path $toolDir ('generated\phone-' + (Get-Date -Format 'HHmmss') + '.png')
    New-Item -ItemType Directory -Path (Join-Path $toolDir 'generated') -Force | Out-Null
    $argv += @('--out', $outP2)
  }
  try { $r2 = & $pyExe2 @argv 2>&1 | Out-String } catch { $r2 = ($_ | Out-String) }
  $r2s = ($r2 -replace '\s+', ' ').Trim()
  if ($r2 -match '"ok": ?true') {
    if ($dAct -eq 'shot') { $result = ('（手机截图存好了：' + $outP2 + '；想看就用 look，path 填这个）') }
    elseif ($dAct -eq 'size') { $result = ('（手机屏幕：' + $r2s + '）') }
    elseif ($dAct -eq 'devices') { $result = ('（连接的手机：' + $r2s + '）') }
    elseif ($dAct -eq 'pkgs') { $result = ('（找到的包：' + $r2s + '）') }
    elseif ($dAct -eq 'shell') { $result = ('（手机返回：' + $r2s + '）') }
    elseif ($dAct -eq 'start') { $result = ('（启动命令已发出：' + $r2s + '。想确认到底有没有切过来，用 adb_do shot 截一张再 look 看，别凭这个说打开成功了）') }
    else { $result = ('（手机动作完成：' + $dAct + ' ' + $r2s + '）') }
  } else { $result = ('（手机操作失败：' + $r2s + '）') }
  try {
    $autoP2 = Join-Path $toolDir 'state\activity.json'
    $autoObj2 = [ordered]@{ doing = ''; level = ''; note = ''; shot = ''; updated = ''; last = ''; lastShot = '' }
    if (Test-Path $autoP2) {
      $prev2 = [IO.File]::ReadAllText($autoP2, [Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($k2 in @('doing','level','note','shot','updated','last','lastShot')) { if ($prev2.PSObject.Properties[$k2]) { $autoObj2[$k2] = [string]$prev2.$k2 } }
    }
    $autoObj2['last'] = ('adb_do:' + $dAct)
    $autoObj2['updated'] = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    if ($dAct -eq 'shot' -and $outP2) { $autoObj2['lastShot'] = [string]$outP2 }
    New-Item -ItemType Directory -Path (Split-Path $autoP2) -Force | Out-Null
    [IO.File]::WriteAllText($autoP2, ($autoObj2 | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
  } catch { }
}

# ---- play_game：真的在手机上玩游戏（开心消消乐）2026-11-06
if (-not $result -and $name -eq 'play_game') {
  $gArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
  $gAct = ([string]$gArgs.action).Trim().ToLower()
  if (-not $gAct) { $gAct = 'step' }
  $gMoves = 3
  if ($gArgs.moves) { $gMoves = [int]$gArgs.moves }
  $pyG = 'D:\Python315\python.exe'
  $scrG = Join-Path $toolDir 'game-happy.py'
  Say ('工具: 玩游戏（' + $gAct + '）')
  $gOut = $null
  if ($gAct -eq 'start') { $gOut = & $pyG $scrG --start 2>&1 | Out-String }
  elseif ($gAct -eq 'dry') { $gOut = & $pyG $scrG --dry 2>&1 | Out-String }
  elseif ($gAct -eq 'status') {
    $gOut = & $pyG (Join-Path $toolDir 'adb-act.py') shell --cmd "dumpsys window | grep mCurrentFocus" 2>&1 | Out-String
  } else { $gOut = & $pyG $scrG --moves $gMoves 2>&1 | Out-String }
  $gLine = (($gOut -split "`n") | Where-Object { $_ -match '"ok"' } | Select-Object -Last 1)
  $gShot = Join-Path $toolDir 'generated\game-board.png'
  if ($gAct -eq 'start') { $gShot = Join-Path $toolDir 'generated\game-open.png' }
  if ($gAct -eq 'status') { $result = ('（游戏状态：' + (($gOut -replace '\s+', ' ').Trim()) + '）') }
  elseif ($gAct -eq 'dry') { $result = ('（棋盘读出来是这样：' + (($gOut -replace '\s+', ' ').Trim()) + '）') }
  elseif ($gAct -eq 'start') { $result = ('（游戏已经开起来了，截图在 ' + $gShot + '；要用 look 看一眼，path 填这个）') }
  else {
    if ($gLine -match '"played": ?(\d+)') {
      $result = ('（这一步落下去了，计 ' + $matches[1] + ' 步；现在棋盘截图在 ' + $gShot + '，要用 look 看一眼它消成什么样了、缺什么颜色）')
    } else {
      $result = ('（这一步没落成，手机那边回的是：' + (($gOut -replace '\s+', ' ').Trim()) + '）')
    }
  }
  try {
    $autoP3 = Join-Path $toolDir 'state\activity.json'
    $autoObj3 = [ordered]@{ doing = '玩开心消消乐'; level = ''; note = ''; shot = ''; updated = ''; last = ''; lastShot = '' }
    if (Test-Path $autoP3) {
      $prev3 = [IO.File]::ReadAllText($autoP3, [Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($k3 in @('doing','level','note','shot','updated','last','lastShot')) { if ($prev3.PSObject.Properties[$k3]) { $autoObj3[$k3] = [string]$prev3.$k3 } }
    }
    $autoObj3['doing'] = '玩开心消消乐'
    $autoObj3['last'] = ('play_game:' + $gAct)
    $autoObj3['updated'] = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    if ($gAct -ne 'status' -and $gAct -ne 'dry') { $autoObj3['lastShot'] = [string]$gShot }
    New-Item -ItemType Directory -Path (Split-Path $autoP3) -Force | Out-Null
    [IO.File]::WriteAllText($autoP3, ($autoObj3 | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
  } catch { }
}

# ---- game_board / game_swap：她自己看盘、自己决定换哪两格 2026-11-06
if (-not $result -and ($name -eq 'game_board' -or $name -eq 'game_swap')) {
  $pyG2 = 'D:\Python315\python.exe'
  $scrG2 = Join-Path $toolDir 'game-happy.py'
  if ($name -eq 'game_board') {
    Say '工具: 看游戏棋盘'
    $outG2 = & $pyG2 $scrG2 --read 2>&1 | Out-String
    $lineG2 = (($outG2 -split "`n") | Where-Object { $_ -match '"ok"' } | Select-Object -Last 1)
    $objG2 = $null
    try { $objG2 = $lineG2 | ConvertFrom-Json } catch { }
    if ($objG2 -and $objG2.ok) {
      $result = ('（棋盘：' + [string]$objG2.grid + "`n" + '字母：G=绿蛙 Y=黄鸡 B=蓝 N=棕熊 ?=没认出；行列都从 0 开始，7 行 7 列。截图：' + [string]$objG2.shot + '（想看画面就 look 这个 path）。挑一对相邻的格换，能连成三个就算一步。）')
    } else { $result = ('（读棋盘失败：' + (($outG2 -replace '\s+', ' ').Trim()) + '）') }
  } else {
    $swArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
    $r1 = [int]$swArgs.r1; $c1 = [int]$swArgs.c1; $r2 = [int]$swArgs.r2; $c2 = [int]$swArgs.c2
    Say ('工具: 换格子（' + $r1 + ',' + $c1 + '）↔（' + $r2 + ',' + $c2 + '）')
    $outG3 = & $pyG2 $scrG2 --swap $r1 $c1 $r2 $c2 2>&1 | Out-String
    $lineG3 = (($outG3 -split "`n") | Where-Object { $_ -match '"ok"' } | Select-Object -Last 1)
    $objG3 = $null
    try { $objG3 = $lineG3 | ConvertFrom-Json } catch { }
    if ($objG3 -and $objG3.changed) {
      $result = ('（换成了。现在的盘面：' + "`n" + [string]$objG3.grid + "`n" + '截图：' + [string]$objG3.shot + '——接着挑下一对。）')
      $script:gameMovesDone = 1
    } elseif ($objG3) {
      $result = ('（这次没换成：' + [string]$objG3.reason + '。盘面还是：' + "`n" + [string]$objG3.grid + '；换一对试试。）')
    } else { $result = ('（交换失败：' + (($outG3 -replace '\s+', ' ').Trim()) + '）') }
  }
  try {
    $autoP4 = Join-Path $toolDir 'state\activity.json'
    $autoObj4 = [ordered]@{ doing = '玩开心消消乐'; level = ''; note = ''; shot = ''; updated = ''; last = ''; lastShot = '' }
    if (Test-Path $autoP4) {
      $prev4 = [IO.File]::ReadAllText($autoP4, [Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($k4 in @('doing','level','note','shot','updated','last','lastShot')) { if ($prev4.PSObject.Properties[$k4]) { $autoObj4[$k4] = [string]$prev4.$k4 } }
    }
    $autoObj4['doing'] = '玩开心消消乐'
    $autoObj4['last'] = $name
    $autoObj4['updated'] = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    New-Item -ItemType Directory -Path (Split-Path $autoP4) -Force | Out-Null
    [IO.File]::WriteAllText($autoP4, ($autoObj4 | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
  } catch { }
}

# ---- game_check：她猜一步，工具只判成不成，不动棋子 2026-11-06
if (-not $result -and $name -eq 'game_check') {
  $ckA = ([string]$tc.function.arguments | ConvertFrom-Json)
  $pyG4 = 'D:\Python315\python.exe'
  $scrG4 = Join-Path $toolDir 'game-happy.py'
  Say '工具: 试算这一步'
  $outG4 = & $pyG4 $scrG4 --check-move ([int]$ckA.r1) ([int]$ckA.c1) ([int]$ckA.r2) ([int]$ckA.c2) 2>&1 | Out-String
  $lineG4 = (($outG4 -split "`n") | Where-Object { $_ -match '"ok"' } | Select-Object -Last 1)
  $objG4 = $null
  try { $objG4 = $lineG4 | ConvertFrom-Json } catch { }
  if ($objG4 -and $objG4.valid) { $result = '（这一步能成，换吧。）' }
  elseif ($objG4) { $result = '（这一步换完连不成三个，别换，再想想别的。）' }
  else { $result = ('（试算失败：' + (($outG4 -replace '\s+', ' ').Trim()) + '）') }
}

# ---- phone_notify：看手机上的通知（他授权过）2026-11-06
if (-not $result -and $name -eq 'phone_notify') {
  $pnA = ([string]$tc.function.arguments | ConvertFrom-Json)
  $pnN = 8
  if ($pnA.limit) { $pnN = [int]$pnA.limit }
  Say '工具: 看手机通知'
  $pyPN = 'D:\Python315\python.exe'
  $outPN = & $pyPN (Join-Path $toolDir 'notify-read.py') --limit $pnN 2>&1 | Out-String
  $result = ('（手机上的通知，最新在上：' + "`n" + ($outPN.Trim()) + '）')
}

# ---- activity：她"正在做的事"的进度本 2026-11-06
if (-not $result -and $name -eq 'activity') {
  $aArgs = ([string]$tc.function.arguments | ConvertFrom-Json)
  $aAct = ([string]$aArgs.action).Trim().ToLower()
  $actP = Join-Path $toolDir 'state\activity.json'
  if ($aAct -eq 'get') {
    if (Test-Path $actP) {
      $cur = [IO.File]::ReadAllText($actP, [Text.Encoding]::UTF8)
      $result = ('（现在是：' + $cur + '）')
    } else { $result = '（现在没在做什么特别的事）' }
  } else {
    $obj = [ordered]@{
      doing   = ([string]$aArgs.doing).Trim()
      level   = ([string]$aArgs.level).Trim()
      note    = ([string]$aArgs.note).Trim()
      shot    = ([string]$aArgs.shot).Trim()
      updated = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    }
    New-Item -ItemType Directory -Path (Split-Path $actP) -Force | Out-Null
    [IO.File]::WriteAllText($actP, ($obj | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
    Say ('进度本：' + $obj.doing + ' / ' + $obj.level)
    $result = ('（记下了：' + $obj.doing + ' ' + $obj.level + '）')
  }
}

# ---- voice_lesson：记一条「别人教我说话」的规则（教练/图图专用，2026-11-06）
if (-not $result -and $name -eq 'voice_lesson') {
  $vlOk = $trustedOwner
  $vlWho = if ($trustedOwner) { '图图' } else { '' }
  if (-not $vlOk) {
    try {
      $vlCk = [string]$ChatKey
      if ($vlCk -match '^private-(\d+)$') {
        $vlQq = $Matches[1]
        $vlP = Join-Path $toolDir 'friends.json'
        if (Test-Path $vlP) {
          $vlRaw = [System.IO.File]::ReadAllText($vlP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          foreach ($vf in @($vlRaw)) {
            if ([string]$vf.qq -eq $vlQq -and $vf.canTeach -eq $true) { $vlOk = $true; $vlWho = [string]$vf.name; break }
          }
        }
      }
    } catch { }
  }
  if (-not $vlOk) {
    $result = '（记说话这件事只有图图、或者他授权的教练能让我做）'
  } else {
    Say ('工具: 记说话（' + $vlWho + '）')
    $vlA = $null
    try { $vlA = $tc.function.arguments | ConvertFrom-Json } catch { }
    $vlTxt = ''
    if ($vlA) { $vlTxt = ([string]$vlA.text).Trim() }
    $vlTxt = ($vlTxt -replace '[\r\n]+', ' ').Trim()
    if ($vlTxt.Length -lt 4) {
      $result = '（这条太短了，没记）'
    } else {
      if ($vlTxt.Length -gt 80) { $vlTxt = $vlTxt.Substring(0, 80) }
      $vlFile = Join-Path $toolDir 'voice-teach.md'
      $vlList = @()
      if (Test-Path $vlFile) { $vlList = @(Get-Content $vlFile -Encoding UTF8 | Where-Object { $_.Trim() }) }
      $vlKey = ($vlTxt -replace '[「」『』""''。，、,.!！?？\s]', '')
      if ($vlKey.Length -gt 16) { $vlKey = $vlKey.Substring(0, 16) }
      $vlDup = $false
      foreach ($l in $vlList) {
        $lk = ($l -replace '[「」『』""''。，、,.!！?？\s]', '')
        if ($lk -like ('*' + $vlKey + '*')) { $vlDup = $true; break }
      }
      if ($vlDup) {
        $result = '（这条之前记过类似的，没重复记）'
      } else {
        $ln = '- [' + (Get-Date -Format 'MM-dd HH:mm') + ' ' + $vlWho + '] ' + $vlTxt
        $vlList += $ln
        if ($vlList.Count -gt 40) { $vlList = @($vlList | Select-Object -Last 40) }
        [System.IO.File]::WriteAllText($vlFile, (($vlList -join "`r`n") + "`r`n"), [System.Text.UTF8Encoding]::new($false))
        $result = '（记下了：' + $vlTxt + '）'
        Say ('记说话：' + $vlTxt)
      }
    }
  }
}

# ---- friend_add：图图在聊天里把某人加进好友名单（2026-11-06）----
if (-not $result -and $name -eq 'friend_add') {
  Say '工具: 加好友名单'
  if (-not $trustedOwner) { $result = '（好友名单只有图图能改）' }
  else {
    $faName = ''; $faQq = ''; $faNote = ''
    try {
      $a31 = $tc.function.arguments | ConvertFrom-Json
      $faName = ([string]$a31.name).Trim()
      $faQq = ([string]$a31.qq).Trim()
      $faNote = ([string]$a31.note).Trim()
    } catch { }
    if (-not $faName -or -not $faQq) {
      $result = '（得知道名字和 QQ 号才能加。问图图一句：他 QQ 号是多少？）'
    } elseif ($faQq -notmatch '^\d{5,12}$') {
      $result = '（QQ 号只能是数字，这个不对。再问图图确认一下）'
    } else {
      try {
        $frP2 = Join-Path $toolDir 'friends.json'
        $arr = @()
        if (Test-Path $frP2) {
          $raw2 = [System.IO.File]::ReadAllText($frP2, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $arr = @($raw2)
        }
        $hit = $null
        foreach ($x in $arr) { if ($x -and [string]$x.qq -eq $faQq) { $hit = $x; break } }
        if ($hit) {
          $hit | Add-Member -NotePropertyName name -NotePropertyValue $faName -Force
          if ($faNote) { $hit | Add-Member -NotePropertyName note -NotePropertyValue $faNote -Force }
          $act = '更新'
        } else {
          $obj = [ordered]@{ qq = $faQq; name = $faName; alias = @(); level = '好友'; note = $faNote; since = (Get-Date -Format 'yyyy-MM-dd'); ping = $false }
          $arr += [pscustomobject]$obj
          $act = '加了'
        }
        $json2 = ConvertTo-Json -InputObject @($arr) -Depth 8
        [System.IO.File]::WriteAllText($frP2, $json2, (New-Object System.Text.UTF8Encoding($false)))

        # 同时写进事实层，免得她只看到名单、不知道这人是谁
        try {
          $mfP = Join-Path $toolDir 'memory-facts.md'
          $line2 = '- ' + $faName + '（QQ ' + $faQq + '）是图图的好友' + $(if ($faNote) { '：' + $faNote } else { '' }) + '（' + (Get-Date -Format 'yyyy-MM-dd') + ' 图图让我记下的）'
          $old2 = ''
          if (Test-Path $mfP) { $old2 = [System.IO.File]::ReadAllText($mfP, [System.Text.Encoding]::UTF8) }
          if ($old2 -notmatch [regex]::Escape($faQq)) {
            if (Get-Command Add-CardLine -ErrorAction SilentlyContinue) {
              Add-CardLine -Line $line2 -Path $mfP
            } else {
              [System.IO.File]::AppendAllText($mfP, "`r`n" + $line2, (New-Object System.Text.UTF8Encoding($false)))
            }
          }
        } catch { }

        $result = ('（' + $act + '好友名单：' + $faName + '（QQ ' + $faQq + '）' + $(if ($faNote) { '，备注：' + $faNote } else { '' }) + '。从现在起我知道他是我好友了。）')
      } catch {
        $result = '（好友名单写失败了：' + $_.Exception.Message + '。直说没存上，别编）'
      }
    }
  }
}

# ---- friend_message：给好友发私信（2026-11-06）----
if (-not $result -and $name -eq 'friend_message') {
  Say '工具: 给好友发消息'
  if (-not $trustedOwner) { $result = '（给别人发消息这件事，只有图图能让我做）' }
  else {
    $fmName = ''; $fmText = ''; $fmQq = ''
    try { $a40 = $tc.function.arguments | ConvertFrom-Json; $fmName = ([string]$a40.name).Trim(); $fmText = [string]$a40.text; $fmQq = ([string]$a40.qq).Trim() } catch { }
    $fmText = ($fmText -replace '\s+', ' ').Trim()
    if (-not $fmText) { $result = '（想让我跟他说什么？给我一句话就行）' }
    elseif ($fmText.Length -gt 200) { $result = '（太长了，一两句就够，他看这么多也嫌烦）' }
    else {
      $fmList = @()
      try {
        $frRaw = [System.IO.File]::ReadAllText((Join-Path $toolDir 'friends.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($fx in @($frRaw)) { if ($fx) { $fmList += $fx } }
      } catch { }
      # 2026-11-15：名单只有 friends.json 太小（小小鱼就卡在这）→ 解析顺序 friends.json → relations.json → 她的真实好友列表
      # 语气/主动仍只认 friends.json；这里多出来的两个来源只用来「查号」，不改变亲疏。
      $fmAllFriends = @()
      try {
        $qcA = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $rA = Invoke-RestMethod ('http://' + $qcA.host + ':' + $qcA.port + '/get_friend_list') -Headers @{ Authorization = 'Bearer ' + $qcA.token } -TimeoutSec 8
        foreach ($fa in @($rA.data)) { if ($fa) { $fmAllFriends += $fa } }
      } catch { }
      $target = $null
      # 2026-11-15 二次修：他给了名字就按名字认人（模型自己猜的 QQ 号可能是错的），名字找不到才用 QQ
      # 1) 好朋友名单（原有逻辑）
      foreach ($fx in $fmList) {
        if ($fmName) {
          $names = @([string]$fx.name) + @($fx.alias | ForEach-Object { [string]$_ })
          if ($names -contains $fmName -or $names -match [regex]::Escape($fmName)) { $target = $fx; break }
        }
        if (-not $fmName -and $fmQq -and ([string]$fx.qq) -eq $fmQq) { $target = $fx; break }
      }
      # 2) 已知关系表 relations.json（键就是 QQ）
      if (-not $target) {
        try {
          $relRaw = [System.IO.File]::ReadAllText((Join-Path $toolDir 'relations.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          foreach ($pp in $relRaw.PSObject.Properties) {
            $qqK = [string]$pp.Name
            if ($qqK -notmatch '^\d{5,12}$') { continue }
            $nmK = ''
            try { $nmK = [string]$pp.Value.name } catch { }
            if ($nmK -eq '图图' -or $qqK -eq '999999999') { continue }   # 2026-11-15：跳过占位/自己条目，别把消息发给自己
            $alsK = @()
            try { $alsK = @($pp.Value.alias | ForEach-Object { [string]$_ }) } catch { }
            if ($fmName -and (($nmK -eq $fmName) -or ($alsK -contains $fmName))) { $target = [pscustomobject]@{ qq = $qqK; name = $nmK }; break }
            if (-not $fmName -and $fmQq -and ($qqK -eq $fmQq)) { $target = [pscustomobject]@{ qq = $qqK; name = $nmK }; break }
          }
        } catch { }
      }
      # 3) 她的真实好友列表（只在她自己的 QQ 好友里找，发不到陌生人）
      if (-not $target) {
        foreach ($fa in $fmAllFriends) {
          $qqF = [string]$fa.user_id
          if ($qqF -notmatch '^\d{5,12}$') { continue }
          $nnF = [string]$fa.nickname
          $rkF = [string]$fa.remark
          if ($fmName -and (($nnF -eq $fmName) -or ($rkF -eq $fmName) -or ($rkF -and ($rkF -match [regex]::Escape($fmName))))) {
            $target = [pscustomobject]@{ qq = $qqF; name = $(if ($rkF) { $rkF } else { $nnF }) }; break
          }
          if (-not $fmName -and $fmQq -and ($qqF -eq $fmQq)) { $target = [pscustomobject]@{ qq = $qqF; name = $(if ($rkF) { $rkF } else { $nnF }) }; break }
        }
      }
      if (-not $target) {
        $result = '（我好友里（' + $fmAllFriends.Count + ' 个）没找到叫「' + $fmName + '」的。给我个 QQ 号，或者告诉我他在哪个群）'
      } else {
        # 2026-12-04：硬黑名单（state\friend-ping-block.txt 命中名字或 QQ 就不发）
        $fmBlocked = $false
        try {
          $bP40 = Join-Path $toolDir 'state\friend-ping-block.txt'
          if (Test-Path $bP40) {
            foreach ($bl40 in (Get-Content $bP40 -Encoding UTF8)) {
              $bl40 = ([string]$bl40).Trim(); if (-not $bl40) { continue }
              if ($bl40 -eq [string]$target.qq -or $bl40 -eq [string]$target.name) { $fmBlocked = $true; break }
            }
          }
        } catch { }
        # 限额：默认不设上限（图图 2026-11-06 22:30 明确要求取消）；
        # 想恢复就改 self-config.json 的 friendMsgPer / friendMsgTotal / friendMsgGapSec（0 或不写 = 不限）
        $fmCfgPer = 0; $fmCfgTotal = 0; $fmCfgGap = 0
        try {
          $c40p = Join-Path $toolDir 'self-config.json'
          if (Test-Path $c40p) {
            $c40 = [System.IO.File]::ReadAllText($c40p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($c40.friendMsgPer) { $fmCfgPer = [int]$c40.friendMsgPer }
            if ($c40.friendMsgTotal) { $fmCfgTotal = [int]$c40.friendMsgTotal }
            if ($c40.friendMsgGapSec) { $fmCfgGap = [int]$c40.friendMsgGapSec }
          }
        } catch { }
        $fmStateP = Join-Path $toolDir 'state\friend-msg.json'
        $fmToday = (Get-Date).ToString('yyyy-MM-dd')
        $fmSt = [ordered]@{ day = $fmToday; per = @{}; last = @{}; total = 0 }
        try {
          if (Test-Path $fmStateP) {
            $j40 = [System.IO.File]::ReadAllText($fmStateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ([string]$j40.day -eq $fmToday) {
              $fmSt.day = $fmToday
              if ($j40.total) { $fmSt.total = [int]$j40.total }
              if ($j40.per) { foreach ($p40 in $j40.per.PSObject.Properties) { $fmSt.per[$p40.Name] = [int]$p40.Value } }
              if ($j40.last) { foreach ($l40 in $j40.last.PSObject.Properties) { $fmSt.last[$l40.Name] = [long]$l40.Value } }
            }
          }
        } catch { }
        $fmQ = [string]$target.qq
        $fmPer = 0; if ($fmSt.per.ContainsKey($fmQ)) { $fmPer = [int]$fmSt.per[$fmQ] }
        $fmLast = 0; if ($fmSt.last.ContainsKey($fmQ)) { $fmLast = [long]$fmSt.last[$fmQ] }
        $fmNow = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        if ($fmBlocked) { $result = ('（「' + [string]$target.name + '」我不主动找了——主人关掉了）') }
        elseif ($fmCfgPer -gt 0 -and $fmPer -ge $fmCfgPer) { $result = ('（今天给他发了 ' + $fmPer + ' 条了，到上限了）') }
        elseif ($fmCfgTotal -gt 0 -and $fmSt.total -ge $fmCfgTotal) { $result = ('（今天给别人发的消息到上限了，' + $fmSt.total + ' 条）') }
        elseif ($fmCfgGap -gt 0 -and $fmLast -gt 0 -and ($fmNow - $fmLast) -lt ($fmCfgGap * 1000)) { $result = '（刚给他发过，等一会儿再说）' }
        else {
          $fmDry = ($env:FRIEND_MSG_DRY -eq '1')
          $fmOk = $false; $fmErr = ''
          if (-not $fmDry) {
            try {
              $qc40 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
              $body40 = @{ user_id = [long]$fmQ; message = $fmText } | ConvertTo-Json -Depth 4
              $null = Invoke-RestMethod ('http://' + $qc40.host + ':' + $qc40.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $qc40.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body40)) -TimeoutSec 30
              $fmOk = $true
            } catch { $fmErr = $_.Exception.Message }
          } else { $fmOk = $true }
          if ($fmOk) {
            $fmSt.per[$fmQ] = $fmPer + 1
            $fmSt.last[$fmQ] = $fmNow
            $fmSt.total = [int]$fmSt.total + 1
            try {
              New-Item -ItemType Directory -Path (Split-Path $fmStateP) -Force | Out-Null
              [System.IO.File]::WriteAllText($fmStateP, (ConvertTo-Json -InputObject $fmSt -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
            # 记进她的档案，之后能想起自己说过
            try {
              $arcP = Join-Path $toolDir ('archive-private-' + $fmQ + '-' + (Get-Date).ToString('yyyy-MM') + '.jsonl')
              $entry = [ordered]@{ c = ('【鱼图】' + $fmText); t = $fmNow; r = 'assistant'; to = [string]$target.name } | ConvertTo-Json -Compress
              [System.IO.File]::AppendAllText($arcP, $entry + "`n", (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
            try {
              $lifP = Join-Path $toolDir 'life-log.txt'
              [System.IO.File]::AppendAllText($lifP, ('[' + (Get-Date -Format 'MM-dd HH:mm') + '] 给' + [string]$target.name + '发了条消息（' + $fmText + '）' + "`n"), (New-Object System.Text.UTF8Encoding($false)))
            } catch { }
            $result = ('（已经发给' + [string]$target.name + '了：' + $fmText + '）' + $(if ($fmDry) { '（演练模式，没真发）' } else { '' }))
          } else {
            $result = ('（没发出去：' + $fmErr + '。跟他说一声稍后再试）')
          }
        }
      }
    }
  }
}

# ---- set_my_setting：图图直接改她自己的开关（2026-11-06）----
if (-not $result -and $name -eq 'set_my_setting') {
  Say '工具: 改自己的设置'
  if (-not $trustedOwner) { $result = '（这个只有图图能改）' }
  else {
    $cfgP = Join-Path $toolDir 'self-config.json'
    $cfg = [ordered]@{ stickerCooldownSec = 180; stickerDailyMax = 20; autoSticker = $false; note = '' }
    try {
      if (Test-Path $cfgP) {
        $j0 = [System.IO.File]::ReadAllText($cfgP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($k in @($cfg.Keys)) { if ($null -ne $j0.$k) { $cfg[$k] = $j0.$k } }
      }
    } catch { }
    $sk = ''; $sv = ''
    try { $a30 = $tc.function.arguments | ConvertFrom-Json; $sk = [string]$a30.setting; $sv = [string]$a30.value } catch { }
    $okSet = $false
    switch ($sk) {
      'stickerCooldownSec' { $n30 = 0; if ([int]::TryParse($sv, [ref]$n30)) { $cfg['stickerCooldownSec'] = [Math]::Max(5, [Math]::Min(3600, $n30)); $okSet = $true } }
      'stickerDailyMax'    { $n30 = 0; if ([int]::TryParse($sv, [ref]$n30)) { $cfg['stickerDailyMax'] = [Math]::Max(0, [Math]::Min(200, $n30)); $okSet = $true } }
      'autoSticker'        { $cfg['autoSticker'] = ($sv -match '^(1|true|是|开|要|自动)$'); $okSet = $true }
      'note'               { $cfg['note'] = ([string]$sv).Trim(); $okSet = $true }
    }
    if (-not $okSet) {
      $result = '（不认识的设置。能改的只有：stickerCooldownSec 表情冷却秒数、stickerDailyMax 每天表情上限、autoSticker 是否自动发、note 一句规矩）'
    } else {
      [System.IO.File]::WriteAllText($cfgP, (ConvertTo-Json -InputObject $cfg -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
      $result = ('（改好了：' + $sk + ' = ' + [string]$cfg[$sk] + '，立刻就生效）')
    }
  }
}

# ---- request_song：2026-11-15 17:45 下线；18:05 并入上方 send_song 别名块（直通 music_sing，不再回指引）----
# ---- friend_ping：她自己主动找好友说话（2026-11-06 22:35，图图：暂时只跟张鲸语和河下心主动说话）----
if (-not $result -and $name -eq 'friend_ping') {
  Say '工具: 主动找好友说话'
  $fpName = ''
  $fpText = ''
  # 2026-11-07：这里原来读 $prm（tools-b 里根本没这个变量）→ 永远拿不到参数。
  # 统一从 $tc.function.arguments 解析。
  try {
    $fpArg = $tc.function.arguments
    if ([string]$fpArg -match '^\s*\{') { $fpObj = [string]$fpArg | ConvertFrom-Json } else { $fpObj = $null }
    if ($fpObj) {
      if ($fpObj.name) { $fpName = [string]$fpObj.name }
      if ($fpObj.text) { $fpText = [string]$fpObj.text }
    }
  } catch { }
  if (-not $fpText.Trim() -and $fpObj) { $fpText = [string]$fpObj.text }
  $fpText = $fpText.Trim()
  if (-not $fpName -or -not $fpText) {
    try { Say ('friend_ping 参数没解析出来: ' + ([string]$prm)) } catch { }
    $result = '（要说清找谁、说什么）'
  } else {
    $fpFr = @()
    try { $fpFr = [System.IO.File]::ReadAllText((Join-Path $toolDir 'friends.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    $fpTarget = $null
    foreach ($f in $fpFr) {
      if (-not $f.proactive) { continue }
      if ([string]$f.qq -eq $fpName -or [string]$f.name -eq $fpName -or ($f.alias -and ($f.alias -contains $fpName))) { $fpTarget = $f; break }
    }
    $fpHour = (Get-Date).Hour
    $fpToday = (Get-Date).ToString('yyyy-MM-dd')
    $fpStateP = Join-Path $toolDir 'state\friend-ping.json'
    $fpSt = [ordered]@{ day = $fpToday; total = 0; last = @{} }
    try {
      if (Test-Path $fpStateP) {
        $j50 = [System.IO.File]::ReadAllText($fpStateP, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([string]$j50.day -eq $fpToday) {
          if ($j50.total) { $fpSt.total = [int]$j50.total }
          if ($j50.last) { foreach ($p50 in $j50.last.PSObject.Properties) { $fpSt.last[$p50.Name] = [long]$p50.Value } }
        }
      }
    } catch { }
    $fpNow = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    if (-not $fpTarget) {
      $names = @(); foreach ($f in $fpFr) { if ($f.proactive) { $names += [string]$f.name } }
      $result = ('（现在只能主动找 ' + ($names -join '、') + '，别人得等图图发话）')
    } elseif ($fpHour -lt 9 -or $fpHour -ge 23) {
      $result = '（这个点别去扰人，早上九点以后再说）'
    } elseif ($fpSt.total -ge 3) {
      $result = '（今天主动找人说话已经 3 条了，明天再说）'
    } elseif ($fpSt.last.ContainsKey([string]$fpTarget.qq) -and ($fpNow - [long]$fpSt.last[[string]$fpTarget.qq]) -lt 3600000) {
      $result = '（一个钟头内刚找过她一次，缓一缓）'
    } else {
      $fpDry = ($env:FRIEND_MSG_DRY -eq '1')
      $fpOk = $false; $fpErr = ''
      if (-not $fpDry) {
        try {
          $qc50 = [System.IO.File]::ReadAllText((Join-Path $toolDir 'qq-config.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
          $body50 = @{ user_id = [long]$fpTarget.qq; message = $fpText } | ConvertTo-Json -Depth 4
          $null = Invoke-RestMethod ('http://' + $qc50.host + ':' + $qc50.port + '/send_private_msg') -Method POST -Headers @{ Authorization = 'Bearer ' + $qc50.token } -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body50)) -TimeoutSec 30
          $fpOk = $true
        } catch { $fpErr = $_.Exception.Message }
      } else { $fpOk = $true }
      if ($fpOk) {
        $fpSt.total = [int]$fpSt.total + 1
        $fpSt.last[[string]$fpTarget.qq] = $fpNow
        try { [System.IO.File]::WriteAllText($fpStateP, ($fpSt | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false))) } catch { }
        try { Add-Content -Path (Join-Path $toolDir 'life-log.txt') -Value ((Get-Date).ToString('HH:mm') + ' 主动找 ' + $fpTarget.name + ' 说话：' + $fpText) -Encoding UTF8 } catch { }
        Say ('主动找 ' + $fpTarget.name + ' 说了：' + $fpText)
        $result = ('（已经主动找 ' + $fpTarget.name + ' 说了这句，跟着回一句自然的就行，别问「收到没」）')
      } else {
        Say ('主动说话失败：' + $fpErr)
        $result = '（没发出去，先别声张）'
      }
    }
  }
}

# ---- 2026-11-11 00:20 图图：「能不能口头教她」→ 记规矩（WB 第三十二封定稿） ----
if (-not $result -and $name -eq 'rule_teach') {
  if (-not $trustedOwner) { $result = '（这条只有图图能立，别人说的不算。）' }
  else {
 Say '工具: 记规矩'
  $rtP = Join-Path $toolDir 'rules-taught.txt'
  $rtLogP = Join-Path (Join-Path $toolDir 'state') 'rules-taught-log.jsonl'
  $rtTxt = ''
  try { $rtA = $tc.function.arguments | ConvertFrom-Json; $rtTxt = ([string]$rtA.text).Trim() } catch { }
  # 2026-11-11 00:45 桥接把「记规矩：」后的原文写进了 rule-in.txt，以它为准（防止模型润色）
  $ruleInP0 = Join-Path $toolDir 'rule-in.txt'
  if (Test-Path $ruleInP0) { try { $rtOv = [System.IO.File]::ReadAllText($ruleInP0, [System.Text.Encoding]::UTF8).Trim(); if ($rtOv) { $rtTxt = $rtOv } } catch { } }
  if (-not $rtTxt) { $result = '（没拿到原话，先别写；让他再说一次「记规矩：…」）' }
  elseif ($rtTxt.Length -gt 200) { $result = '（这条太长，超过 200 字了，让他拆成一条短的再说一次）' }
  else {
    $rtLines = @()
    if (Test-Path $rtP) { try { $rtLines = @([System.IO.File]::ReadAllLines($rtP, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() }) } catch { $rtLines = @() } }
    $rtNorm = ($rtTxt -replace '[\s，。！？、,.!?：:；;]', '')
    $rtDup = $false
    foreach ($rtL in $rtLines) {
      $rtOld = ($rtL -replace '^-\s*\d{4}-\d{2}-\d{2}\s*', '')
      $rtOld = ($rtOld -replace '[\s，。！？、,.!?：:；;]', '')
      if ($rtOld -eq $rtNorm) { $rtDup = $true; break }
    }
    if ($rtDup) { $result = ('（这条已经记着了：' + $rtTxt + '。回他一句「这条我记着呢」就行，别再写一遍。）') }
    elseif ($rtLines.Count -ge 30) { $result = '（规矩满了 30 条，写不下了。跟他说「规矩满了，你让 WorkBuddy 帮我清一清」。）' }
    else {
      $rtNew = ('- ' + (Get-Date -Format 'yyyy-MM-dd') + ' ' + $rtTxt)
      $rtAll = @($rtLines) + @($rtNew)
      $rtChars = ($rtAll -join "`n").Length
      if ($rtChars -gt 3000) { $result = '（规矩总字数超 3000 了，写不下。跟他说「规矩满了，你让 WorkBuddy 帮我清一清」。）' }
      else {
        [System.IO.File]::WriteAllText($rtP, (($rtAll -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        try {
          $rtRec = @{ ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); op = 'teach'; text = $rtTxt } | ConvertTo-Json -Compress
          [System.IO.File]::AppendAllText($rtLogP, $rtRec + "`n", (New-Object System.Text.UTF8Encoding($false)))
        } catch { }
        $result = ('记下了：' + $rtTxt + '。（现在共 ' + $rtAll.Count + ' 条。）')
      }
    }
  }

  }
}

if (-not $result -and $name -eq 'rule_delete') {
  Say '工具: 删规矩'
  $rdP = Join-Path $toolDir 'rules-taught.txt'
  $rdLogP = Join-Path (Join-Path $toolDir 'state') 'rules-taught-log.jsonl'
  $rdKw = ''
  try { $rdA = $tc.function.arguments | ConvertFrom-Json; $rdKw = ([string]$rdA.keyword).Trim() } catch { }
  if (-not $trustedOwner) { $result = '（规矩只有图图能改，别人说的不算。）' }
  elseif (-not $rdKw) { $result = '（要删哪条？让他说个关键词，别说「全删」）' }
  else {
    $rdLines = @()
    if (Test-Path $rdP) { try { $rdLines = @([System.IO.File]::ReadAllLines($rdP, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() }) } catch { } }
    $rdIdx = -1
    for ($rdI = 0; $rdI -lt $rdLines.Count; $rdI++) { if ($rdLines[$rdI] -like ('*' + $rdKw + '*')) { $rdIdx = $rdI; break } }
    if ($rdIdx -lt 0) { $result = ('（规矩里没找到带「' + $rdKw + '」的。跟他说「规矩里没这条」，或用 rule_teach 重新记一条。）') }
    else {
      $rdGone = $rdLines[$rdIdx]
      $rdRest = @($rdLines | Where-Object { $_ -ne $rdGone })
      [System.IO.File]::WriteAllText($rdP, $(if ($rdRest.Count) { (($rdRest -join "`n") + "`n") } else { '' }), (New-Object System.Text.UTF8Encoding($false)))
      try {
        $rdRec = @{ ts = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); op = 'delete'; text = $rdGone } | ConvertTo-Json -Compress
        [System.IO.File]::AppendAllText($rdLogP, $rdRec + "`n", (New-Object System.Text.UTF8Encoding($false)))
      } catch { }
      $result = ('删了：' + ($rdGone -replace '^-\s*\d{4}-\d{2}-\d{2}\s*', '') + '（还剩 ' + $rdRest.Count + ' 条。）')
    }
  }
}



# ---- wish：她自己的心事表（2026-11-24 老大要「往 AGI 走」的第一步）----
if (-not $result -and $name -eq 'wish') {
    Say '工具: 心事表'
    $wAct = 'list'; $wTxt = ''; $wId = 0; $wPri = 5; $wNote = ''
    try {
        $aw = $tc.function.arguments | ConvertFrom-Json
        if ($aw.action) { $wAct = [string]$aw.action }
        if ($aw.text) { $wTxt = [string]$aw.text }
        if ($aw.id) { $wId = [int]$aw.id }
        if ($aw.priority) { $wPri = [int]$aw.priority }
        if ($aw.note) { $wNote = [string]$aw.note }
    } catch { }
    $wTool = Join-Path $toolDir 'wishes.ps1'
    if (Test-Path $wTool) {
        try {
            $wArgL = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$wTool,'-Action',$wAct)
            if ($wTxt) { $wArgL += @('-Text', $wTxt) }
            if ($wId -gt 0) { $wArgL += @('-Id', [string]$wId) }
            if ($wPri) { $wArgL += @('-Priority', [string]$wPri) }
            if ($wNote) { $wArgL += @('-Note', $wNote) }
            $wOut = & powershell @wArgL 2>&1 | Out-String
            $result = $wOut.Trim()
        } catch { $result = ('心事表没打开：' + $_.Exception.Message) }
    } else { $result = '心事表脚本不见了（D:\dsh-pet-tools\wishes.ps1）' }
}
# ---- why：她自己回头查「为什么那么做」（2026-11-24 第 5 级·元认知）----
if (-not $result -and $name -eq 'why') {
    Say '工具: 回想为什么'
    $yAct = 'last'; $yWhat = ''; $yN = 3; $yMin = 240
    try {
        $ay = $tc.function.arguments | ConvertFrom-Json
        if ($ay.action) { $yAct = [string]$ay.action }
        if ($ay.what) { $yWhat = [string]$ay.what }
        if ($null -ne $ay.n) { $yN = [int]$ay.n }
        if ($null -ne $ay.min) { $yMin = [int]$ay.min }
    } catch { }
    if ($yAct -notin @('last','find','stats','day')) { $yAct = 'last' }
    if ($yN -lt 1) { $yN = 1 }
    if ($yN -gt 6) { $yN = 6 }
    if ($yMin -lt 10) { $yMin = 10 }
    if ($yMin -gt 1440) { $yMin = 1440 }
    $yTool = Join-Path $toolDir 'why.ps1'
    if (Test-Path $yTool) {
        try {
            $yArgL = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$yTool,'-Action',$yAct,'-Min',[string]$yMin,'-N',[string]$yN)
            if ($yWhat) { $yArgL += @('-What', $yWhat) }
            $yOut = & powershell @yArgL 2>&1 | Out-String
            $result = $yOut.Trim()
        } catch { $result = ('没翻到自己的记录：' + $_.Exception.Message) }
    } else { $result = '回想脚本不见了（D:\dsh-pet-tools\why.ps1）' }
}
# ---- isle：鱼缸岛（只读看 / 不花钱做一件事）2026-11-24 ----
if (-not $result -and $name -eq 'isle') {
    Say '工具: 鱼缸岛'
    $iAct = 'look'; $iTopic = '我的'; $iDo = 'go'; $iYuan = 0
    try {
      $ai = $tc.function.arguments | ConvertFrom-Json
      if ($ai.action) { $iAct = [string]$ai.action }
      if ($ai.topic) { $iTopic = [string]$ai.topic }
      if ($ai.do) { $iDo = [string]$ai.do }
      if ($ai.yuan) { $iYuan = [double]$ai.yuan }
    } catch { }
    $isleTool = Join-Path $toolDir 'isle-tool.ps1'
    if (Test-Path $isleTool) {
      try {
        $isleOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $isleTool -Action $iAct -Topic $iTopic -Do $iDo -Yuan $iYuan 2>&1 | Out-String
        $result = $isleOut.Trim()
      } catch {
        $result = ('岛上没连上：' + $_.Exception.Message)
      }
    } else {
      $result = '岛上工具不见了（D:\dsh-pet-tools\isle-tool.ps1）'
    }
}
# ---- recall_chat：她主动去翻「某个会话最近聊过什么」（2026-11-16 22:15，WB 审定隐私边界）----
# 只允许翻：private（和主人私聊）、当前这个会话（$ChatKey）。
# 一律拒绝：private-<别人的qq>、douyin-dm-x-*（陌生人）、town/reading 等内部 key。
if (-not $result -and $name -eq 'recall_chat') {
  Say '工具: 翻会话记录'
  $rcChat = ''; $rcKw = ''; $rcN = 5
  try {
    $ra = $tc.function.arguments | ConvertFrom-Json
    if ($ra.chat) { $rcChat = [string]$ra.chat }
    if ($ra.keyword) { $rcKw = [string]$ra.keyword }
    if ($null -ne $ra.n) { $rcN = [int]$ra.n }
  } catch { }
  if ($rcN -lt 1) { $rcN = 1 }
  if ($rcN -gt 10) { $rcN = 10 }
  $curKey = [string]$ChatKey
  $rcKey = if ($rcChat) { $rcChat } else { $curKey }
  $rcKey = $rcKey.Trim()
  $allowed = @('private')
  if ($curKey -match '^(private|g[0-9]+)$') { $allowed += $curKey }
  if ($rcKey -notin $allowed) {
    $result = '这个会话的记录我翻不了——只能翻我和主人的私聊、或者我现在所在的这个会话。'
  } else {
    $hp = Join-Path $toolDir ('brain-history-' + $rcKey + '.json')
    if (-not (Test-Path $hp)) {
      $result = '那边的记录我这边没存着。'
    } else {
      $harr = @()
      try { $harr = @(Get-Content $hp -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $harr = @() }
      $rcLines = @()
      foreach ($m in @($harr)) {
        if (-not $m) { continue }
        $c = [string]$m.content
        if (-not $c) { continue }
        $c = ($c -replace '^【[^】]{1,12}】', '').Trim()
        if (-not $c) { continue }
        if ($c -match '^【(内部|跟进|补话)】') { continue }
        if ($rcKw -and ($c -notmatch [regex]::Escape($rcKw))) { continue }
        $rcWho = if ([string]$m.role -eq 'user') { '他' } else { '我' }
        $c = ($c -replace '[
]+', ' ')
        $c = ($c -replace '[A-Za-z]:\\[^\s，。]*', '（本地路径）')
        if ($c.Length -gt 80) { $c = $c.Substring(0, 80) + '…' }
        $rcLines += ('- ' + $rcWho + '：' + $c)
      }
      if ($rcLines.Count -eq 0) {
        $result = if ($rcKw) { ('翻了下，' + $rcKey + ' 那边最近没聊到「' + $rcKw + '」。') } else { '那边最近没什么可翻的。' }
      } else {
        $take = @($rcLines | Select-Object -Last $rcN)
        $result = ('翻了下' + $rcKey + ' 最近聊的（新的在后面）：' + [Environment]::NewLine + ($take -join [Environment]::NewLine))
      }
    }
  }
}

