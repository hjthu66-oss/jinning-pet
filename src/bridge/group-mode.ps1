# group-mode.ps1 —— 群规则的唯一出口（2026-10-27 简化版）
#
# 只有三种状态，一个群同时只可能是其中一种：
#   named（默认） : 只有被点名才回。点名 = 真 @ / 手打「@鱼图」 / 回复她发过的某条 / 图图本人说话
#   quiet（静音） : 一句都不回（连 @ 也不回）。永久有效，直到「恢复说话」
#   free（自由发言）: 到时间之前，这个群所有消息都回（不随机、不看点名）
#
# 规则文件还是原来那两个（别的脚本/工具照旧能用）：
#   group-mute.json  {"global":false,"muted":["群号"]}            —— quiet
#   group-free.json  {"until":毫秒时间戳,"group":"群号"}           —— free
# 不支持四级概率：要热闹就开自由发言，要安静就静音，中间不放第三个旋钮。

# 注意：这里故意不用 param()，因为这个文件既会被 dot-source（桥接/actions.ps1），
# 也会被当脚本跑（-SelfTest / -Command）。用 param() 会把调用方的 $ChatKey 等变量冲掉。
$__gmArgs = @($args)
function GM-Arg([string]$name, [string]$def = '') {
  for ($i = 0; $i -lt $__gmArgs.Count; $i++) {
    if ([string]$__gmArgs[$i] -eq $name -and ($i + 1) -lt $__gmArgs.Count) { return [string]$__gmArgs[$i + 1] }
  }
  return $def
}
$__gmSelfTest = ($__gmArgs -contains '-SelfTest')

function GM-Enc { New-Object System.Text.UTF8Encoding($false) }

function GM-ReadGroups([string]$td) {
  $out = @()
  $p = Join-Path $td 'group-cache.json'
  if (Test-Path $p) {
    try {
      $j = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($g in @($j.data)) {
        if ($null -eq $g) { continue }
        $gid = [string]$g.group_id
        if (-not $gid) { continue }
        $out += [pscustomobject]@{ id = $gid; name = [string]$g.group_name }
      }
    } catch { }
  }
  return @($out)
}

function GM-ReadRules([string]$td) {
  $r = [pscustomobject]@{ quietAll = $false; quiet = @(); freeUntil = 0; freeGroup = '' }
  $mp = Join-Path (Join-Path $td 'state') 'group-mute.json'
  if (Test-Path $mp) {
    try {
      $m = [System.IO.File]::ReadAllText($mp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      $r.quietAll = [bool]$m.global
      $r.quiet = @(@($m.muted) | Where-Object { $_ } | ForEach-Object { [string]$_ })
    } catch { }
  }
  # 2026-12-02 多群自由发言：新格式 {"all":毫秒, "groups":{"群号":毫秒}}；兼容旧格式 {until,group}
  $r | Add-Member -NotePropertyName freeMap -NotePropertyValue @{} -Force
  $r | Add-Member -NotePropertyName freeAll -NotePropertyValue ([long]0) -Force
  $fp = Join-Path (Join-Path $td 'state') 'group-free.json'
  if (Test-Path $fp) {
    try {
      $f = [System.IO.File]::ReadAllText($fp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      if ($null -ne $f.all) { $r.freeAll = [long]$f.all }
      if ($null -ne $f.groups) {
        foreach ($pp in $f.groups.PSObject.Properties) { $r.freeMap[[string]$pp.Name] = [long]$pp.Value }
      }
      if ([long]$f.until -gt 0) {
        $r.freeUntil = [long]$f.until
        if ($f.group) { $r.freeGroup = [string]$f.group; $r.freeMap[[string]$f.group] = [long]$f.until }
        else { $r.freeAll = [long]$f.until }
      }
    } catch { }
  }
  return $r
}

function GM-SaveRules([string]$td, $quietAll, $quiet, $freeUntil, $freeGroup) {
  $mp = Join-Path (Join-Path $td 'state') 'group-mute.json'
  $fp = Join-Path (Join-Path $td 'state') 'group-free.json'
  $qObj = [pscustomobject]@{ global = [bool]$quietAll; muted = @(@($quiet) | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
  $md = Split-Path $mp -Parent
  if ($md -and -not (Test-Path $md)) { New-Item -ItemType Directory -Path $md -Force | Out-Null }
  [System.IO.File]::WriteAllText($mp, ($qObj | ConvertTo-Json -Compress -Depth 4), (GM-Enc))
  # 2026-12-02 多群自由发言：保留旧字段（until/group）供老进程读，同时写 groups/all
  $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $map = @{}
  $all = [long]0
  if (Test-Path $fp) {
    try {
      $old = [System.IO.File]::ReadAllText($fp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      if ($null -ne $old.all) { $all = [long]$old.all }
      if ($null -ne $old.groups) { foreach ($pp in $old.groups.PSObject.Properties) { $map[[string]$pp.Name] = [long]$pp.Value } }
      if ([long]$old.until -gt 0) {
        if ($old.group) { $map[[string]$old.group] = [long]$old.until } else { $all = [long]$old.until }
      }
    } catch { }
  }
  foreach ($k in @($map.Keys)) { if ([long]$map[$k] -le $nowMs) { $map.Remove($k) } }
  if ([long]$freeUntil -gt $nowMs) {
    if ($freeGroup) { $map[[string]$freeGroup] = [long]$freeUntil } else { $all = [long]$freeUntil }
  } elseif (-not $freeGroup) {
    $map = @{}; $all = [long]0
  } else {
    if ($map.ContainsKey([string]$freeGroup)) { $map.Remove([string]$freeGroup) }
  }
  $map2 = @{}; foreach ($k in $map.Keys) { if ([long]$map[$k] -gt $nowMs) { $map2[$k] = [long]$map[$k] } }
  if ($all -le $nowMs -and $map2.Count -eq 0) {
    if (Test-Path $fp) { Remove-Item $fp -Force -ErrorAction SilentlyContinue }
  } else {
    $firstG = ''; $firstU = [long]0
    foreach ($k in $map2.Keys) { if ($firstU -eq 0 -or [long]$map2[$k] -lt $firstU) { $firstG = $k; $firstU = [long]$map2[$k] } }
    $fObj = [pscustomobject]@{
      until = $(if ($all -gt $nowMs) { [long]$all } else { $firstU })
      group = $(if ($all -gt $nowMs) { '' } else { $firstG })
      all   = [long]$all
      groups = $map2
    }
    [System.IO.File]::WriteAllText($fp, ($fObj | ConvertTo-Json -Compress -Depth 6), (GM-Enc))
  }
}

function GM-IsQuiet([string]$td, [string]$gid) {
  $r = GM-ReadRules $td
  if ($r.quietAll) { return $true }
  foreach ($x in $r.quiet) { if ([string]$x -eq [string]$gid) { return $true } }
  return $false
}

function GM-IsFree([string]$td, [string]$gid) {
  $r = GM-ReadRules $td
  $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  if ([long]$r.freeAll -gt $nowMs) { return $true }
  if (-not $r.freeMap) { return $false }
  $u = [long]0
  if ($r.freeMap.ContainsKey([string]$gid)) { $u = [long]$r.freeMap[[string]$gid] }
  return ($u -gt $nowMs)
}

# 把「图图这句话里说的是哪个群」找出来
# 返回：@{ id=''; all=$false; ambiguous=@(...) ; why='' }
function GM-ResolveGroup([string]$text, $groups, [string]$chatKey) {
  $res = [pscustomobject]@{ id = ''; all = $false; ambiguous = @(); why = '没说是哪个群' }
  if (-not $text) { return $res }

  # 1) 直接说群号
  if ($text -match '(\d{6,})') { $res.id = $matches[1]; $res.why = '群号'; return $res }

  # 2) 「所有群 / 全部」
  if ($text -match '所有群|全部群|每个群|都静音|都别说话') { $res.all = $true; $res.why = '所有群'; return $res }

  # 3) 群名匹配：先整名，再去掉括号后缀，最后前三个字
  $cands = @()
  foreach ($g in @($groups)) {
    $n = [string]$g.name
    if (-not $n) { continue }
    $hit = $false
    if ($text -match [regex]::Escape($n)) { $hit = $true }
    if (-not $hit) {
      $short = ($n -replace '[（(].*$', '').Trim()
      if ($short.Length -ge 3 -and ($text -match [regex]::Escape($short))) { $hit = $true }
    }
    if (-not $hit -and $n.Length -ge 3 -and ($text -match [regex]::Escape($n.Substring(0, 3)))) { $hit = $true }
    # 2026-10-27：图图常说两个字（「把尘世静音」）→ 再试前两个字；撞名了就走歧义提示
    if (-not $hit -and $n.Length -ge 2 -and ($text -match [regex]::Escape($n.Substring(0, 2)))) { $hit = $true }
    if ($hit) { $cands += $g }
  }
  $cands = @($cands | Sort-Object id -Unique)
  if ($cands.Count -eq 1) { $res.id = [string]$cands[0].id; $res.why = '群名'; return $res }
  if ($cands.Count -gt 1) { $res.ambiguous = $cands; $res.why = '群名重了，分不清'; return $res }

  # 4) 没说群名：如果这句话是在某个群里说的，就作用那个群
  if ($chatKey -match '^g(\d+)$') { $res.id = $matches[1]; $res.why = '当前群'; return $res }
  return $res
}

function GM-StateLine([string]$td) {
  $r = GM-ReadRules $td
  $groups = GM-ReadGroups $td
  $nameOf = @{}
  foreach ($g in $groups) { $nameOf[[string]$g.id] = [string]$g.name }
  $parts = New-Object System.Collections.ArrayList

  # 静音情况
  if ($r.quietAll) {
    [void]$parts.Add('哪儿都闭嘴了，连点名都不回')
  } elseif (@($r.quiet).Count -gt 0) {
    $ls = @()
    foreach ($q in @($r.quiet)) {
      $qid = [string]$q
      $nm0 = ''
      if ($nameOf.ContainsKey($qid)) { $nm0 = [string]$nameOf[$qid] }
      if ($nm0) { $ls += ($nm0 + '（群号' + $qid + '）') } else { $ls += $qid }
    }
    [void]$parts.Add('这几个群里我闭嘴：' + ($ls -join '、'))
  } else {
    [void]$parts.Add('没静音哪个群')
  }

  # 自由发言情况
  $nowMs = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  if ([long]$r.freeUntil -gt $nowMs) {
    $left = [int][math]::Ceiling(([long]$r.freeUntil - $nowMs) / 60000.0)
    if ($left -lt 1) { $left = 1 }
    $gid = [string]$r.freeGroup
    $nm = '所有群'
    if ($gid) {
      if ($nameOf.ContainsKey($gid)) { $nm = [string]$nameOf[$gid] + '（群号' + $gid + '）' } else { $nm = '群 ' + $gid }
    }
    [void]$parts.Add($nm + ' 那边放开了，还能随便说 ' + $left + ' 分钟')
  } else {
    [void]$parts.Add('没开自由发言')
  }

  [void]$parts.Add('其它时候就点名才回')
  return (@($parts) -join '；')
}

# 把「图图的一句话」变成一次真的群规则修改
# 返回 @{ Handled; Log; Reply; Note }
function Invoke-GroupCommand([string]$text, [string]$chatKey, [string]$toolDir) {
  $res = [pscustomobject]@{ Handled = $false; Log = ''; Reply = ''; Note = '' }
  if (-not $text) { return $res }
  $groups = GM-ReadGroups $toolDir
  $rules = GM-ReadRules $toolDir

  # 2026-10-27 20:40：要「列群」的句子不许被当成开自由发言（图图说「把你有的群聊都列出来，我给你开自由发言」时被误执行）
  $wantsList = ($text -match '列(出|一下|个)|有哪些|都有哪些|群列表|哪几个群|哪些群')
  # 2026-10-27：先判意图方向，再执行。问句/否定优先，开自由发言必须同时有「自由发言」和动作/时长词。
  $wantsClose = ($text -match '关(掉|了)?自由|关闭自由|自由发言.{0,10}(关|停|取消|不要|都关|全关)|(别|不要|不用)开|别搭话|别插话|别自由|停下来别|别说了|别吵了|安静点')
  $wantsOpen = (-not $wantsClose) -and (-not $wantsList) -and ($text -match '自由发言|搭话|随便说|一直说|自由说|放开聊') -and ($text -match '开|来|给|去|在|到|让|开始|放|分钟|一直|吧|走起|随便|多点|多说|热闹') -or ($text.Trim() -match '^(自由发言|自由讲话|自由说|放开聊|搭话)[。！!？?]?$')
  # 2026-10-27 17:40：「解除尘世静音」这种「动词 + 群名 + 静音」的语序，必须认成解除静音，不能认成静音
  $wantsUnmute = ($text -match '(恢复|解除|取消|关掉|别|不要|不用|去掉|解|去掉).{0,10}静音') -or ($text -match '恢复说话|可以说话|(让|叫).{0,6}说话|说话吧|能说话了|放出来|解静音')
  $wantsQuiet = (-not $wantsUnmute) -and ($text -match '静音|闭嘴|一句都别|别说话|不要说话|别回话')

  # 0) 问状态（只认明确的「问」；「自由发言关了吗」这种交给下面的关闭分支，免得被当成「开」）
  if ($text -match '群规则|群模式|群现状|什么情况|还能说话吗|^\s*(自由发言|静音|自由讲话|能说话吗)\s*[？?]\s*$|(自由发言|静音).{0,8}(还剩|还有多久|多久|开没开|是开还是关|什么状态)|(静音|自由发言|搭话|闭嘴|群规则).{0,10}(吗|呢|[？?])|是不是|还记得|刚才说|上次说|之前说|说过') {
    $res.Handled = $true
    $res.Log = '查群规则'
    $res.Reply = (GM-StateLine $toolDir)
    if ($chatKey -match '^g\d+$') {
      $res.Note = '他在群里问的：别念还剩多少分钟（图图嫌她老在群里播报），简单说一句「能说，随便聊」就行。'
    } else {
      $res.Note = '你刚查了群规则，把下面这句如实说给图图：' + $res.Reply
    }
    return $res
  }

  # 0.5) 列群（她把「群聊都列出来」当成指令执行过，特判：只回清单，不改任何规则）
  if ($wantsList -and -not $wantsClose -and -not $wantsUnmute -and -not $wantsQuiet) {
    $res.Handled = $true
    $res.Log = '列群'
    $lines = New-Object System.Collections.ArrayList
    foreach ($g in @($groups)) { [void]$lines.Add('· ' + [string]$g.name + '（' + [string]$g.id + '）') }
    if ($lines.Count -eq 0) { $res.Reply = '我这会儿没拿到群列表，让我再查一下。' }
    else { $res.Reply = "我知道的群：`n" + ($lines -join "`n") + "`n要动哪个，跟我说群名或群号。" }
    $res.Note = '你刚把群列表报给图图了（这是查询，不是改规则）。照这个说。'
    return $res
  }
  # 1) 关自由发言（先判，免得「别说话了」被当成静音）
  if ($wantsClose) {
    GM-SaveRules $toolDir $rules.quietAll $rules.quiet 0 ''
    $res.Handled = $true; $res.Log = '关闭自由发言'
    $res.Reply = '行，不自由说了，往后只回点名的。'
    $res.Note = '你刚把自由发言关了。照这个意思说一句，别像系统播报。'
    return $res
  }

  # 2) 解除静音 / 恢复说话
  if ($wantsUnmute) {
    $rg = GM-ResolveGroup $text $groups $chatKey
    if ($rg.ambiguous.Count -gt 1) { return (GM-Ambiguous $res $rg) }
    $quiet = @($rules.quiet)
    if ($rg.all -or (-not $rg.id)) {
      GM-SaveRules $toolDir $false @() $rules.freeUntil $rules.freeGroup
      $res.Handled = $true; $res.Log = '解除静音（所有群）'
      $res.Reply = '行，都恢复了，点名的会回，静音撤了。'
      $res.Note = '你刚把所有群静音撤了。照这个意思说一句。'
      return $res
    }
    $quiet = @($quiet | Where-Object { [string]$_ -ne [string]$rg.id })
    GM-SaveRules $toolDir $rules.quietAll $quiet $rules.freeUntil $rules.freeGroup
    $res.Handled = $true; $res.Log = '解除静音 ' + $rg.id
    $res.Reply = '群 ' + $rg.id + ' 恢复了，点名就回。'
    $res.Note = '你刚把群 ' + $rg.id + ' 的静音撤了。照这个意思说一句。'
    return $res
  }

  # 3) 静音
  if ($wantsQuiet) {
    $rg = GM-ResolveGroup $text $groups $chatKey
    if ($rg.ambiguous.Count -gt 1) { return (GM-Ambiguous $res $rg) }
    if ($rg.all) {
      GM-SaveRules $toolDir $true @() $rules.freeUntil $rules.freeGroup
      $res.Handled = $true; $res.Log = '静音（所有群）'
      $res.Reply = '好，我闭嘴，一句都不出声。想让我说话就说「恢复说话」。'
      $res.Note = '你刚把所有群静音了。照这个意思说一句。'
      return $res
    }
    if (-not $rg.id) {
      $res.Handled = $true; $res.Log = '静音（没认出群）'
      $res.Reply = '静音哪个群？说个群名或群号。' + (GM-GroupHint $groups)
      $res.Note = '你没在哪个群说话，也没听清是哪个群，先问清楚。照这个说。'
      return $res
    }
    $quiet = New-Object System.Collections.ArrayList
    foreach ($x in @($rules.quiet)) { if ([string]$x -ne [string]$rg.id) { [void]$quiet.Add([string]$x) } }
    [void]$quiet.Add([string]$rg.id)
    GM-SaveRules $toolDir $false @($quiet) $rules.freeUntil $rules.freeGroup
    $res.Handled = $true; $res.Log = '静音 ' + $rg.id
    $res.Reply = '群 ' + $rg.id + ' 我闭嘴了，一句也不回；想恢复说「恢复说话」。'
    $res.Note = '你刚把群 ' + $rg.id + ' 静音了。照这个意思说一句。'
    return $res
  }

  # 4) 开自由发言（必须明确要开；只提一句「自由发言」不算，防止问句被当成开）
  if ($wantsOpen) {
    $conds = @([regex]::Matches($text, '(?<![0-9])(\d{1,3})\s*分钟'))
    $mins = 10
    if ($conds.Count -gt 0) { $mins = [int]$conds[$conds.Count - 1].Groups[1].Value }
    if ($text -match '一直|长期|不用停|到我说停') { $mins = 120 }
    if ($mins -lt 1) { $mins = 1 }
    if ($mins -gt 120) { $mins = 120 }
    $rg = GM-ResolveGroup $text $groups $chatKey
    if ($rg.ambiguous.Count -gt 1) { return (GM-Ambiguous $res $rg) }
    if ((-not $rg.id) -and (-not $rg.all)) {
      $res.Handled = $true; $res.Log = '自由发言（没认出群）'
      $res.Reply = '哪个群？说个群名或群号，或者说「所有群」。'
      $res.Note = '没说哪个群，先问清楚再开。照这个说。'
      return $res
    }
    $gid = $rg.id
    if ($rg.all) { $gid = '' }
    $until = [DateTimeOffset]::Now.ToUnixTimeMilliseconds() + [long]$mins * 60000
    $quiet = @($rules.quiet | Where-Object { [string]$_ -ne [string]$gid })
    GM-SaveRules $toolDir $rules.quietAll $quiet $until $gid
    $where = if ($gid) { '群 ' + $gid } else { '所有群' }
    $res.Handled = $true; $res.Log = '自由发言 ' + $mins + ' 分钟 ' + $where
    $res.Reply = ('行，' + $where + ' 我放开说 ' + $mins + ' 分钟，谁说话我都接，到点自己收。')
    $res.Note = '你刚开了 ' + $mins + ' 分钟自由发言。照这个意思说一句，别念数字表。'
    return $res
  }

  return $res
}

function GM-Ambiguous($res, $rg) {
  $ls = @()
  foreach ($g in @($rg.ambiguous)) { $ls += ([string]$g.name + '（' + [string]$g.id + '）') }
  $res.Handled = $true
  $res.Log = '群名有歧义'
  $res.Reply = '哪个群？' + ($ls -join '、') + '，说群号也行。'
  $res.Note = '群名分不清是哪两个，先问清楚。照这个说。'
  return $res
}

function GM-GroupHint($groups) {
  $ls = @()
  foreach ($g in @($groups | Select-Object -First 6)) { $ls += ([string]$g.name + '（' + [string]$g.id + '）') }
  if ($ls.Count -eq 0) { return '' }
  return ' 目前有：' + ($ls -join '、')
}

# ---------- 命令行入口 ----------
if ($__gmSelfTest) {
  $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('gm-' + (Get-Random))
  $null = New-Item -ItemType Directory -Path $tmp -Force
  $fail = @()
  try {
    $gc = @{
      data = @(
        @{ group_id = 1000000001; group_name = '示例群 A' },
        @{ group_id = 1000000002; group_name = '示例群 B' },
        @{ group_id = 1000000003; group_name = '示例群 C' }
      )
    } | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText((Join-Path $tmp 'group-cache.json'), $gc, (GM-Enc))

    # 1) 群号优先
    $r = GM-ResolveGroup '把 1000000002 静音' (GM-ReadGroups $tmp) 'private'
    if ($r.id -ne '1000000002') { $fail += '群号解析' }

    # 2) 完整群名（带括号后缀的也算整名）
    $r = GM-ResolveGroup '把尘世六执政静音' (GM-ReadGroups $tmp) 'private'
    if ($r.id -ne '1000000003') { $fail += '完整群名' }

    # 3) 两个相似群名 → 必须报歧义，不能瞎选
    $r = GM-ResolveGroup '静音 DeepSeek肥鱼聚集地' (GM-ReadGroups $tmp) 'private'
    if (@($r.ambiguous).Count -lt 1) { $fail += '相似群名应有歧义' }

    # 4) 没说群名但在某个群里说 → 当前群
    $r = GM-ResolveGroup '静音' (GM-ReadGroups $tmp) 'g1000000003'
    if ($r.id -ne '1000000003') { $fail += '当前群回退' }

    # 4b) 只说两个字（「尘世」）也要认得出来
    $r = GM-ResolveGroup '把尘世静音' (GM-ReadGroups $tmp) 'private'
    if ($r.id -ne '1000000003') { $fail += '两个字群名' }
    $r = GM-ResolveGroup '去尘世自由发言 5 分钟' (GM-ReadGroups $tmp) 'private'
    if ($r.id -ne '1000000003') { $fail += '两个字群名(自由发言)' }

    # 5) 默认：没静音也没自由发言
    if (GM-IsQuiet $tmp '1000000003') { $fail += '初始不应静音' }

    # 6) 静音 → 只影响该群
    $o = Invoke-GroupCommand '把尘世六执政静音' 'private' $tmp
    if (-not $o.Handled) { $fail += '静音未处理' }
    if (-not (GM-IsQuiet $tmp '1000000003')) { $fail += '静音没生效' }
    if (GM-IsQuiet $tmp '1000000002') { $fail += '静音串群了' }

    # 7) 恢复说话 → 解除
    $null = Invoke-GroupCommand '恢复说话' 'private' $tmp
    if (GM-IsQuiet $tmp '1000000003') { $fail += '恢复说话没解除' }

    # 8) 自由发言 5 分钟 → 该群 free，别群不受影响
    $null = Invoke-GroupCommand '给尘世六执政开 5 分钟自由发言' 'private' $tmp
    if (-not (GM-IsFree $tmp '1000000003')) { $fail += '自由发言没生效' }
    if (GM-IsFree $tmp '1000000002') { $fail += '自由发言串群了' }

    # 9) 静音优先于自由发言（真的静音后 free 不应让它回）
    $null = Invoke-GroupCommand '把尘世六执政静音' 'private' $tmp
    if (-not ((GM-IsQuiet $tmp '1000000003') -and (GM-IsFree $tmp '1000000003'))) { $fail += '静音后自由发言窗口应保留' }

    # 10) 关自由发言
    $null = Invoke-GroupCommand '关掉自由发言' 'private' $tmp
    if (GM-IsFree $tmp '1000000003') { $fail += '关自由发言没生效' }

    # 11) 问状态不炸、且带关键词
    $st = GM-StateLine $tmp
    if ($st -notmatch '静音|自由发言') { $fail += '状态文本' }

    # 12) 2026-10-29：问句只报状态、不改规则（图图说「静音/自由发言」被问时别乱动）
    $o = Invoke-GroupCommand '自由发言都关了吗' 'private' $tmp
    if ($o.Log -notmatch '查群规则') { $fail += '都关了吗 应走查状态' }
    $null = Invoke-GroupCommand '给所有群开 5 分钟自由发言' 'private' $tmp
    if (-not (GM-IsFree $tmp '1000000003')) { $fail += '所有群自由发言没生效' }
    $o = Invoke-GroupCommand '自由发言关了吗' 'private' $tmp
    if ($o.Log -notmatch '查群规则') { $fail += '自由发言关了吗 应走查状态' }
    if (-not (GM-IsFree $tmp '1000000003')) { $fail += '问句不该改规则' }
    # 13) 裸词：在群里说 = 对当前群执行；私聊里没说群 = 反问哪个群
    $o = Invoke-GroupCommand '自由发言' 'g1000000003' $tmp
    if (-not (GM-IsFree $tmp '1000000003')) { $fail += '群里裸词自由发言没开' }
    $o = Invoke-GroupCommand '开启自由发言 10 分钟' 'private' $tmp
    if (-not $o.Handled -or $o.Reply -notmatch '哪个群|群名|群号') { $fail += '私聊没说群应反问' }
    $null = Invoke-GroupCommand '关闭自由发言，你怎么又说话了' 'private' $tmp
    if (GM-IsFree $tmp '') { $fail += '带抱怨的关闭没生效' }
    # 13b) 历史说法「去尘世自由发言20分钟」必须能开（别为了防空转把正常说法也拦掉）
    $null = Invoke-GroupCommand '关闭自由发言' 'private' $tmp
    $o = Invoke-GroupCommand '去尘世自由发言20分钟，概率80%' 'private' $tmp
    if (-not (GM-IsFree $tmp '1000000003')) { $fail += '「去尘世自由发言20分钟」没开' }
    $null = Invoke-GroupCommand '尘世别说了' 'private' $tmp
    if (GM-IsFree $tmp '1000000003') { $fail += '「别说了」没关' }

    # 13c) 私聊里裸词「自由发言」→ 反问哪个群（不直接全开）
    $o = Invoke-GroupCommand '自由发言' 'private' $tmp
    if (-not $o.Handled) { $fail += '裸词自由发言没处理' }
    if ($o.Reply -and $o.Reply -notmatch '哪个群|群名|群号') { $fail += '私聊裸词应反问哪个群' }

    # 14) 问状态要走到「查群规则」，不能误开/误关
    $o = Invoke-GroupCommand '群规则是什么情况' 'private' $tmp
    if (-not $o.Handled) { $fail += '群规则问句没处理' }
    if ($o.Log -notmatch '查群规则') { $fail += '群规则没走查状态' }
    $o = Invoke-GroupCommand '自由发言还剩多久' 'private' $tmp
    if ($o.Log -notmatch '查群规则') { $fail += '还剩多久没走查状态' }

    # 15) 2026-10-27 16:58：私聊里也能下群指令；「让X说话」= 解除静音
    $null = Invoke-GroupCommand '把尘世六执政静音' 'private' $tmp
    if (-not (GM-IsQuiet $tmp '1000000003')) { $fail += '私聊静音没生效' }
    $o = Invoke-GroupCommand '让尘世六执政说话' 'private' $tmp
    if (GM-IsQuiet $tmp '1000000003') { $fail += '「让X说话」没解除静音' }
    $o = Invoke-GroupCommand '叫尘世说话' 'private' $tmp
    if (-not $o.Handled) { $fail += '「叫X说话」没处理' }
    $o = Invoke-GroupCommand '把群静音' 'private' $tmp
    if (-not $o.Handled -or $o.Reply -notmatch '哪个群|群名') { $fail += '没说群名应反问哪个群' }
    $null = Invoke-GroupCommand '把尘世六执政静音' 'private' $tmp
    $o = Invoke-GroupCommand '解除尘世六执政静音' 'private' $tmp
    if (GM-IsQuiet $tmp '1000000003') { $fail += '「解除X静音」被当成了静音' }
    if ($o.Log -notmatch '解除静音') { $fail += '「解除X静音」没走解除分支' }
    $null = Invoke-GroupCommand '把尘世六执政静音' 'private' $tmp
    $o = Invoke-GroupCommand '别静音了' 'private' $tmp
    if (GM-IsQuiet $tmp '1000000003') { $fail += '「别静音了」没解除' }
  } finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
  if ($fail.Count -gt 0) {
    Write-Host ('群规则自测失败: ' + ($fail -join '、'))
    exit 1
  }
  Write-Host '群规则自测通过（13 项原有 + 意图歧义 14 条 + 私聊说法 3 条）'
  exit 0
}

# ---------- 独立调用：powershell -File group-mode.ps1 -Command "把尘世静音" -ChatKey private -ToolDir D:\dsh-pet-tools ----------
$__gmCmd = GM-Arg '-Command'
if ($__gmCmd) {
  $__gmTool = GM-Arg '-ToolDir' $PSScriptRoot
  $__gmChat = GM-Arg '-ChatKey' ''
  $o = Invoke-GroupCommand $__gmCmd $__gmChat $__gmTool
  if ($o.Handled) {
    Write-Output ('LOG: ' + $o.Log)
    if ($o.Reply) { Write-Output ('REPLY: ' + $o.Reply) }
    if ($o.Note) { Write-Output ('NOTE: ' + $o.Note) }
    exit 0
  }
  Write-Output 'HANDLED: 0'
  exit 2
}
