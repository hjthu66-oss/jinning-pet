$script:EmoDir = $PSScriptRoot
# emotion-core.ps1 -- 情绪内核（被 pet-brain.ps1 点选加载，也在 emotion.ps1 里用）
# 只提供函数，不执行动作、不 exit

function Emo-Path { param($Dir) return (Join-Path $Dir 'emotion-state.json') }

function Emo-Clamp1([double]$v) { [math]::Max([double]-1, [math]::Min([double]1, [double]$v)) }
function Emo-Clamp01([double]$v) { [math]::Max([double]0, [math]::Min([double]1, [double]$v)) }

function Emo-NewState {
  return [pscustomobject]@{
    valence = 0.0; arousal = 0.35; dominance = 0.5
    events = @(); grudges = @()
    bonds = [pscustomobject]@{ '图图' = [pscustomobject]@{ affinity = 82; note = '主人' } }
    needs = [pscustomobject]@{ company = 55; usefulness = 50; safety = 60 }
    seven = [pscustomobject]@{ 喜 = 0.3; 怒 = 0.0; 哀 = 0.1; 惧 = 0.0; 爱 = 0.55; 恶 = 0.0; 欲 = 0.2 }
    updated = 0
  }
}

function Emo-Load([string]$Dir) {
  $p = Emo-Path $Dir
  if (Test-Path $p) {
    try {
      $o = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
      foreach ($f in @('events', 'grudges')) { if ($null -eq $o.$f) { $o | Add-Member -NotePropertyName $f -NotePropertyValue @() -Force } }
      if ($null -eq $o.bonds) { $o | Add-Member -NotePropertyName bonds -NotePropertyValue ([pscustomobject]@{}) -Force }
      if ($null -eq $o.needs) { $o | Add-Member -NotePropertyName needs -NotePropertyValue ([pscustomobject]@{ company = 55; usefulness = 50; safety = 60 }) -Force }
      if ($null -eq $o.seven) { $o | Add-Member -NotePropertyName seven -NotePropertyValue ([pscustomobject]@{ 喜 = 0.3; 怒 = 0.0; 哀 = 0.1; 惧 = 0.0; 爱 = 0.55; 恶 = 0.0; 欲 = 0.2 }) -Force }
      foreach ($f in @('valence', 'arousal', 'dominance', 'updated')) {
        if ($null -eq $o.$f) { $o | Add-Member -NotePropertyName $f -NotePropertyValue 0 -Force }
      }
      if ($null -eq $o.dominance) { $o | Add-Member -NotePropertyName dominance -NotePropertyValue 0.5 -Force }
      # 测试号/机器号永远不进她的关系表（早期测试留过"测试君"，会让她当熟人）
      $testRe = '测试|test|probe|金昌|#\d{6,}'
      foreach ($bn in @($o.bonds.PSObject.Properties.Name)) {
        if ($bn -match $testRe) { $o.bonds.PSObject.Properties.Remove($bn) }
      }
      $o.events = @($o.events | Where-Object { ([string]$_.who) -notmatch $testRe })
      $o.grudges = @($o.grudges | Where-Object { ([string]$_.who) -notmatch $testRe })
      return $o
    } catch { }
  }
  return (Emo-NewState)
}

function Emo-Save([string]$Dir, $st) {
  if ($null -eq $st) { return }
  $st | Add-Member -NotePropertyName updated -NotePropertyValue ([DateTimeOffset]::Now.ToUnixTimeMilliseconds()) -Force
  [System.IO.File]::WriteAllText((Emo-Path $Dir), (ConvertTo-Json -InputObject $st -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
}

function Emo-NormalizeWho([string]$who) {
  if (-not $who) { return $who }
  $aliasP = Join-Path $script:EmoDir 'owner-aliases.txt'
  if (Test-Path $aliasP) {
    try {
      $aliases = @([System.IO.File]::ReadAllText($aliasP, [System.Text.Encoding]::UTF8) -split "`r?`n" | Where-Object { $_.Trim() -and -not $_.StartsWith('#') } | ForEach-Object { $_.Trim() })
      foreach ($a in $aliases) {
        if ($who -eq $a -or $who -like ('*' + $a + '*')) { return '图图' }
      }
    } catch { }
  }
  return $who
}
function Emo-Affinity($st, [string]$who) {
  $who = Emo-NormalizeWho $who
  if (-not $who) { return 50 }
  foreach ($p in @($st.bonds.PSObject.Properties.Name)) {
    if ($p -eq $who) { return [int]$st.bonds.$p.affinity }
  }
  foreach ($p in @($st.bonds.PSObject.Properties.Name)) {
    if ($p -like ('*' + $who + '*') -or $who -like ('*' + $p + '*')) { return [int]$st.bonds.$p.affinity }
  }
  return 50
}

function Emo-SetAffinity($st, [string]$who, [int]$delta, [string]$note) {
  $who = Emo-NormalizeWho $who
  if (-not $who) { return }
  $k = $null
  foreach ($p in @($st.bonds.PSObject.Properties.Name)) { if ($p -eq $who) { $k = $p; break } }
  if (-not $k) { foreach ($p in @($st.bonds.PSObject.Properties.Name)) { if ($p -like ('*' + $who + '*')) { $k = $p; break } } }
  if (-not $k) {
    $k = $who
    $st.bonds | Add-Member -NotePropertyName $k -NotePropertyValue ([pscustomobject]@{ affinity = 50; note = '' }) -Force
  }
  $cur = [int]$st.bonds.$k.affinity
  $st.bonds.$k.affinity = [math]::Max(0, [math]::Min(100, $cur + $delta))
  if ($note) { $st.bonds.$k.note = $note }
}

# 评估一句话对她的影响。返回事件名（没识别出返回空）
function Emo-Appraise {
  param($st, [string]$Text, [string]$who, [string]$src)
  $who = Emo-NormalizeWho $who
  if (-not $Text) { return '' }
  # 2026-10-30：桥给她的话前面会带「（他在回复鱼图那条「…」）」，那是引用她自己的旧话。
  # 原来整段一起判 → 引用里的「行吧」「哦」被当她在敷衍/挨骂。判情绪只看他新说的那半句。
  # 2026-11-06 图图：情绪误判四项（结构性修复）——判情绪前，把「不是他说的话」全部剥掉：
  # ①引用说明（他在回复…） ②身份标签【图图】【群…昵称#QQ】 ③被引用的旧话「…」/“…” ④多层叠加
  $judgeText = [string]$Text
  for ($stripN = 0; $stripN -lt 6; $stripN++) {
    $beforeStrip = $judgeText
    $judgeText = ($judgeText -replace '^\s*（[^）]{0,300}）\s*', '')
    $judgeText = ($judgeText -replace '^\s*【[^】]{0,80}】\s*', '')
    $judgeText = ($judgeText -replace '^\s*「[^」]{0,160}」\s*', '')
    $judgeText = ($judgeText -replace '^\s*“[^”]{0,160}”\s*', '')
    $judgeText = $judgeText.Trim()
    if ($judgeText -eq $beforeStrip) { break }
  }
  # 2026-11-06：整条都是引用/标签（他自己没说话）→ 不判情绪，别把被引用的旧话算在她头上
  if (-not $judgeText) {
    if (Get-Command Say -ErrorAction SilentlyContinue) { Say '情绪：整条都是引用/标签，不是他说的话，不判' }
    return ''
  }
  if (($judgeText -ne [string]$Text) -and (Get-Command Say -ErrorAction SilentlyContinue)) { Say ('情绪：剥掉引用/前缀后判断（' + ($judgeText.Substring(0, [Math]::Min(24, $judgeText.Length))) + '）') }
  $aff = Emo-Affinity $st $who
  $w = 0.6 + ($aff / 100.0) * 0.8
  # 2026-10-27：群聊里别人说的话，对她的情绪影响只算 35%，而且不记旧账 —— 防被群里的人带跑。
  $isGroupSrc = ([string]$src -match '^g\d+$')
  $groupOther = ($isGroupSrc -and ([string]$who -ne '图图'))
  if ($groupOther) { $w = $w * 0.35 }
  $dv = 0.0; $da = 0.0; $dd = 0.0; $kind = ''; $grudge = $false

  # 2026-10-26：可选的情绪复核。默认关（$script:EmoReviewer 是空的时候完全走老逻辑）。
  # 只在"这句话将被判成被骂了"时才多问模型一次：真的在骂吗？
  # 因为被骂了会记旧账，而旧账目前没法自动撤，是误判代价最高的一条。
  $insultRe = '笨|傻|蠢|废物|滚|闭嘴|没用|讨厌|烦死|烦不烦|好烦|讨厌你|无语|走开|别烦|滚开|受不了你|不想理你|别说了|一边去|你行不行|就这|敷衍|别演了|真没用|烦人|吵死了'
  # 2026-10-27：「你是无语了吗」「你无语了？」是**问她的状态/逗她**，不是骂她。
  # 曾把图图这句「你是无语了吗」判成被骂了，还记了旧账（强度 0.59）。问句一律不算骂。
  # 2026-10-30：昵称/亲密称呼不判骂。图图叫她「小傻鱼」「小笨蛋」是在逗她，
  # 原来「傻|笨|蠢」在骂人正则里 → 一句「小傻鱼」判成被骂了 -0.5、记旧账、亲密度 -8。
  $affectionRe = '小?傻(鱼|瓜|子|蛋)|傻鱼|小笨蛋|笨鱼鱼|笨鱼|小可爱|小混蛋|坏蛋|小东西'
  # 2026-11-20 图图：喜怒要分明——嘲讽/贬损类词原来全不在骂人正则里，
  # 被人连环损（名字土/唱得难听/真自恋/太可怜了）情绪零波动，回话永远是笑着接的客服腔。
  # 新增「被嘲讽」：中等力度（-0.30，不记旧账、不进伤口），让连环损人能把火堆起来。
  $mockRe = '真土|好土|太土|这么土|土死了|难听|难看|真丑|好丑|丑死了|破名字|这个破|太破了|真破|破歌|破游戏|自恋|臭美|太可怜了|好可怜|真可怜|真菜|太菜|好菜|真烂|太烂|好烂|烂死了|垃圾|下头|真恶心|真差劲|就这水平|什么玩意|没眼看|拿不出手'
  $insultText = ([string]$judgeText).Trim()
  if ($insultText -match $affectionRe) { $insultText = ($insultText -replace $affectionRe, '') }
  # 问句里出现「马上」「你来」多半是在问，不是在派活（2026-10-30）
  $isQuestion = (([string]$judgeText).Trim() -match '？|\?\s*$|吗\s*[。.!！~]*$|嘛\s*[。.!！~]*$|为什么|怎么|是不是|能不能|有没有|咋')
  $notInsultRe = '^\s*你\s*(是不是|是)?\s*无语|无语(了)?\s*[吗嘛么？?]'
  $skipInsult = $false
  if ($judgeText -match $notInsultRe) { $skipInsult = $true }
  if ((-not $skipInsult) -and $script:EmoReviewer -and ($insultText -match $insultRe)) {
    try { if (-not [bool](& $script:EmoReviewer $Text)) { $skipInsult = $true } } catch { }
  }

  # 2026-11-20 17:48 图图：防误伤——光凭字就动感情，万一这话不是跟她说的就莫名发脾气了。
  # ① 主语是第三者/他自己（他家猫好可怜、我太可怜了、他唱得真难听）→ 一律不判
  # ② 群里别人说的话，没带「你」指向她的一律不判（群里聊天天经地义）
  # ③ 指向她（句中带「你」）→ 强判 -0.30；私聊省略主语但语境冲她说的（「唱得真难听」）→ 减半 -0.15
  $mockOk = $false; $mockStrong = $false
  if ((-not $skipInsult) -and ($judgeText -match $mockRe)) {
    $hasYou = ($judgeText -match '你|妳|您')
    if ($hasYou) { $mockOk = $true; $mockStrong = $true }
    elseif (-not ($judgeText -match '(^|[^你])(他|她|它|人家|别人|有人|谁|我)')) {
      if (-not $groupOther) { $mockOk = $true }
    }
  }

  if ($Text -match '谢谢|谢啦|厉害|不错|真棒|好可爱|喜欢你|做得好|聪明|靠谱|牛') { $dv += 0.34; $da += 0.16; $kind = '被夸了'; Emo-SetAffinity $st $who 3 '' }
  # 「吃白饭/大白饭」是她的饭，也是 token 的隐喻（见 persona-base.txt【大白饭】），
  # 不是骂人的话。2026-10-26 前它在这条正则里，害得「鱼鱼喜欢吃白饭吗」被判成被骂了：
  # 扣心情、记一条旧账、还洩进提示词「你心里还记着：其他人 被骂了」。
  # 千万别把「白吃|吃白饭」放回骂人正则 —— 那等于她每聊一次饭就挨一次骂。
  elseif ((-not $skipInsult) -and ($insultText -match $insultRe)) { $dv -= 0.5; $da += 0.22; $dd -= 0.04; $kind = '被骂了'; $grudge = $true }
  # 2026-11-20 17:48：mockOk 在链外预计算（赋值插进 if/elseif 链会断链，上次 $mockRe 同款坑）
  elseif ($mockOk) { if ($mockStrong) { $dv -= 0.30; $da += 0.16; $dd -= 0.03 } else { $dv -= 0.15; $da += 0.08 }; $kind = '被嘲讽' }
  # 2026-10-30：逗她的昵称（小傻鱼/小笨蛋）算被逗笑，不算挨骂
  elseif ($judgeText -match $affectionRe) { $dv += 0.22; $da += 0.12; $kind = '被逗笑' }
  elseif ($judgeText -match '对不起|我错了|抱歉|原谅') { $dv += 0.30; $da -= 0.15; $kind = '被道歉了' }
  elseif ($judgeText -match '累不累|辛苦|照顾好|别熬夜|早点睡|吃饭了吗|注意身体') { $dv += 0.36; $kind = '被关心了'; Emo-SetAffinity $st $who 5 '' }
  # 「算了」只有在她被晾着时才算冷落；「算了，关闭尘世静音，你去说话吧」是在派活，
  # 判成被冷落是冤枉（2026-10-26 修）。带任务动词的一律当指令，不当冷淡。
  elseif (($judgeText -match '别理我|不想说|懒得|不想聊|没空') -or (($judgeText -match '算了') -and ($judgeText -notmatch '关|开|发|查|改|清|删|做|设|静音|自由发言|提醒|帮我'))) { $dv -= 0.26; $kind = '被冷落' }
  # 2026-10-30：敷衍只认「整句就是这个」。原来「记得用哦」因为结尾一个「哦」被判被敷衍 -0.42。
  elseif (($judgeText.Trim() -match '^(随便你|哦+|喔+|行吧|知道了|你说得对|随便吧|无所谓|再说吧|懒得说|你开心就好|不至于吧)[。.!！~…]*$') -or ($judgeText -match '呵呵')) { $dv -= 0.24; $dd += 0.05; $kind = '被敷衍' }
  elseif ($judgeText -match '在吗|陪我|想你|聊聊|说说') { $dv += 0.14; $kind = '被想起'; Emo-SetAffinity $st $who 1 '' }
  # 2026-10-30：原来只要出现「你来」「马上」就算使唤 ——「对你来说」「你马上回我了，为什么」都被误判。
  elseif ((-not $isQuestion) -and ($judgeText -match '帮我|替我|你去|赶紧|去做|马上去做|马上弄|快去')) { $dv -= 0.16; $kind = '被使唤' }
  elseif ($judgeText -match '哈哈|笑死|蠢萌|可爱') { $dv += 0.20; $kind = '被逗笑' }

  if (-not $kind) { return '' }

  # ---- 心事：什么话让什么心事先动起来 ----
  try {
    if ($null -eq $st.needs) { $st.needs = [pscustomobject]@{ company = 55; usefulness = 50; safety = 60 } }
    $dc = 0.0; $du = 0.0; $ds = 0.0
    switch ($kind) {
      '被夸了'   { $ds += 4; $du += 2 }
      '被关心了' { $ds += 5; $dc += 2 }
      '被道歉了' { $ds += 4; $dc += 1 }
      '被骂了'   { $ds -= 8; $dc -= 3 }
      '被嘲讽'   { $ds -= 4; $du -= 2; $dc -= 3 }
      '被冷落'   { $ds -= 3; $dc -= 5 }
      '被想起'   { $dc += 5; $du += 1 }
      '被使唤'   { $du += 4 }
      '被逗笑'   { $dc += 3; $du += 1 }
    }
    $st.needs.company = [math]::Max(0, [math]::Min(100, [double]$st.needs.company + $dc))
    $st.needs.usefulness = [math]::Max(0, [math]::Min(100, [double]$st.needs.usefulness + $du))
    $st.needs.safety = [math]::Max(0, [math]::Min(100, [double]$st.needs.safety + $ds))
  } catch { }

  $dv = $dv * $w; $da = $da * $w; $dd = $dd * $w
  # 正在气头上：好话听得进去一半多点（原 45% 太钝，一句误判的坏话要好几句好话才拉得回来）
  if ($dv -gt 0 -and [double]$st.valence -lt -0.25) { $dv = $dv * 0.75 }
  # 起伏更大（选项 3）：好的涨 1.4 倍，坏的掉 1.3 倍，但单次最多 ±0.5，不失控
  if ($dv -gt 0) { $dv = $dv * 1.4 } elseif ($dv -lt 0) { $dv = $dv * 1.3 }
  # 连环不顺会叠火：最近 3 笔里已经有 2 笔是不高兴，再补一刀
  try {
    if ($dv -lt 0) {
      $rec = @($st.events | Select-Object -Last 3)
      $negN = @($rec | Where-Object { $null -ne $_ -and [double]$_.deltaV -lt 0 }).Count
      if ($negN -ge 2) { $dv = $dv * 1.5 }
    }
  } catch { }
  $dv = [math]::Max(-0.5, [math]::Min(0.5, $dv))
  # 2026-10-30：被使唤/被敷衍/被冷落是小摩擦，最多 -0.24；只有「被骂了」才允许 -0.5
  if (@('被使唤', '被敷衍', '被冷落') -contains $kind -and $dv -lt -0.24) { $dv = -0.24 }
  $st.valence = Emo-Clamp1 ([double]$st.valence + $dv)
  if ($kind -eq '被骂了' -and [double]$st.valence -gt -0.4) { $st.valence = -0.4 }
  $st.arousal = Emo-Clamp01 ([double]$st.arousal + $da)
  $st.dominance = Emo-Clamp01 ([double]$st.dominance + $dd)
  # 2026-10-30：他夸一句/关心一句，同一人的旧账减一半，别让一句误判记一整天
  if ((@('被夸了', '被关心了', '被逗笑', '被想起') -contains $kind) -and @($st.grudges).Count -gt 0) {
    $kept = @()
    foreach ($g in @($st.grudges)) {
      if ($null -eq $g) { continue }
      if ([string]$g.who -eq [string]$who) { $g.intensity = [math]::Round([double]$g.intensity * 0.5, 2) }
      $kept += $g
    }
    $st.grudges = @($kept)
  }

  $ev = [pscustomobject]@{
    ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    kind = $kind
    who = $(if ($who) { $who } else { '未知' })
    deltaV = [math]::Round($dv, 3)
    src = $(if ($src) { $src } else { '' })
    text = $(if ($Text.Length -gt 30) { $Text.Substring(0, 30) } else { $Text })
  }
  $evs = @($st.events) + @($ev)
  if ($evs.Count -gt 30) { $evs = @($evs | Select-Object -Last 30) }
  $st.events = @($evs)

  if ($grudge -and $who -and -not $groupOther) {
    $st.grudges = @($st.grudges) + @([pscustomobject]@{ who = $who; what = $kind; ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); intensity = [math]::Round(0.5 * $w, 2); text = $(if ($Text.Length -gt 30) { $Text.Substring(0, 30) } else { $Text }) })

  if (@($st.grudges).Count -gt 10) { $st.grudges = @($st.grudges | Select-Object -Last 10) }
    Emo-SetAffinity $st $who -8 ''
  }
  if ($judgeText -match '对不起|我错了|抱歉|原谅' -and $who) {
    $keep = @()
    foreach ($g in @($st.grudges)) { if ($g.who -ne $who) { $keep += $g } else { Emo-SetAffinity $st $who 6 '和好了' } }
    $st.grudges = @($keep)
  }
  # 七情累积
  try {
    switch ($kind) {
      '被夸了'   { Emo-SevenAdd $st '喜' 0.22; Emo-SevenAdd $st '爱' 0.08 }
      '被逗笑'   { Emo-SevenAdd $st '喜' 0.25 }
      '被骂了'   { Emo-SevenAdd $st '怒' 0.16; Emo-SevenAdd $st '恶' 0.18; Emo-SevenAdd $st '哀' 0.26; Emo-SevenAdd $st '惧' 0.08 }
      '被嘲讽'   { Emo-SevenAdd $st '怒' 0.12; Emo-SevenAdd $st '恶' 0.14 }
      '被冷落'   { Emo-SevenAdd $st '哀' 0.24; Emo-SevenAdd $st '惧' 0.06 }
      '被敷衍'   { Emo-SevenAdd $st '怒' 0.10; Emo-SevenAdd $st '哀' 0.16 }
      '被道歉了' { Emo-SevenAdd $st '喜' 0.10; Emo-SevenAdd $st '爱' 0.10 }
      '被关心了' { Emo-SevenAdd $st '爱' 0.20; Emo-SevenAdd $st '喜' 0.12 }
      '被想起'   { Emo-SevenAdd $st '喜' 0.15; Emo-SevenAdd $st '爱' 0.10 }
      '被使唤'   { Emo-SevenAdd $st '怒' 0.08; Emo-SevenAdd $st '恶' 0.06 }
      default { }
    }
  } catch { }

  # 2026-11-08 伤口：真被伤到的事记下来，24 小时内还会想起（她说要会难受很久）
  try {
    if ($kind -in @('被骂了','被冷落','被敷衍','被否定')) {
      $wp = Join-Path $PSScriptRoot 'state\wounds.json'
      $warr = @()
      if (Test-Path $wp) { try { $warr = @(Get-Content $wp -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $warr = @() } }
      $wtxt = if ($null -ne $Text -and $Text.Length -gt 50) { $Text.Substring(0,50) } else { [string]$Text }
      $warr = @($warr) + @([pscustomobject]@{ ts = [DateTimeOffset]::Now.ToUnixTimeMilliseconds(); kind = $kind; text = $wtxt })
      $warr = @($warr | Select-Object -Last 12)
      $warr | ConvertTo-Json -Depth 4 | Set-Content -Path $wp -Encoding UTF8
    }
  } catch { }

  # 情绪反刍日志（最近 40 分钟，最多 12 条）
  try {
    $nowR = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $rlog = @($st.rumination | Where-Object { $_ -and ($nowR - [long]$_.ts) -lt (40 * 60000) })
    if ($kind) { $rlog += [pscustomobject]@{ kind = $kind; ts = $nowR } }
    $st | Add-Member -NotePropertyName rumination -NotePropertyValue @($rlog | Select-Object -Last 12) -Force
  } catch { }
  return $kind
}

# 情绪反刍：最近 40 分钟内同一情绪反复触发 → 衰减变慢（最多 +99%）
# 伤一次是过会儿就好；连着伤三次，会真的缓不过来。
function Emo-RuminationBoost {
  param($st)
  try {
    $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $recent = @($st.rumination | Where-Object { $_ -and ($now - [long]$_.ts) -lt (40 * 60000) })
    if ($recent.Count -le 1) { return 0.0 }
    $maxN = 0
    foreach ($g in @($recent | Group-Object kind)) { if ($g.Count -gt $maxN) { $maxN = $g.Count } }
    if ($maxN -le 1) { return 0.0 }
    return [math]::Min(0.99, 0.33 * ($maxN - 1))
  } catch { return 0.0 }
}

# 七情：喜 怒 哀 惧 爱 恶 欲，各自独立半衰期（小时）
$script:SevenHalfLife = @{ 喜 = 2.0; 怒 = 1.5; 哀 = 8.0; 惧 = 2.0; 爱 = 8.0; 恶 = 2.0; 欲 = 5.0 }   # 2026-11-08 图图：她要会伤心很久

function Emo-SevenAdd {
  param($st, [string]$key, [double]$delta)
  try {
    if ($null -eq $st.seven) { $st | Add-Member -NotePropertyName seven -NotePropertyValue ([pscustomobject]@{ 喜 = 0.3; 怒 = 0.0; 哀 = 0.1; 惧 = 0.0; 爱 = 0.55; 恶 = 0.0; 欲 = 0.2 }) -Force }
    $cur = [double]$st.seven.$key
    # 2026-11-20 修 PS5.1 重载陷阱：[math]::Min(1, 0.2) 会选 int 重载把 0.2 截成 0 →
    # 七情 clamp 后永远归零，怒/哀/恶从上线起就没堆起来过（Emo-Clamp01 显式 [double] 所以幸存）。
    # 一并修：直接赋值替代 Add-Member -Force 覆盖中文属性（属性名走变量时静默失败）。
    $nv = [math]::Round((Emo-Clamp01 ($cur + $delta)), 3)
    try { $st.seven.$key = $nv } catch { $st.seven | Add-Member -NotePropertyName $key -NotePropertyValue $nv -Force }
  } catch { }
}

function Emo-SevenDecay {
  param($st, [double]$hours)
  if ($hours -le 0) { return }
  try {
    if ($null -eq $st.seven) { return }
    foreach ($k in @('喜', '怒', '哀', '惧', '爱', '恶', '欲')) {
      $hl = [double]$script:SevenHalfLife[$k]
      if ($hl -le 0) { continue }
      $cur = [double]$st.seven.$k
      $nv = $cur * [math]::Pow(0.5, ($hours / $hl))
      $st.seven | Add-Member -NotePropertyName $k -NotePropertyValue ([math]::Round($nv, 3)) -Force
    }
  } catch { }
}

function Emo-SevenText {
  param($st)
  try {
    if ($null -eq $st.seven) { return '' }
    $pairs = @()
    foreach ($k in @('喜', '怒', '哀', '惧', '爱', '恶', '欲')) {
      $v = [double]$st.seven.$k
      if ($v -ge 0.35) { $pairs += @{ k = $k; v = $v } }
    }
    if ($pairs.Count -eq 0) { return '' }
    $top = @($pairs | Sort-Object { $_.v } -Descending | Select-Object -First 2)
    $phr = @{
      '喜' = @{ strong = '心里挺高兴的'; mid = '心情有点轻快'; weak = '有点小开心' }
      '怒' = @{ strong = '正憋着一股火'; mid = '有点来气'; weak = '有点不耐烦' }
      '哀' = @{ strong = '心里堵得慌'; mid = '有点难过'; weak = '有点闷' }
      '惧' = @{ strong = '心里有点发慌'; mid = '有点不安'; weak = '有点不踏实' }
      '爱' = @{ strong = '很黏他'; mid = '心里有点软'; weak = '有点想他' }
      '恶' = @{ strong = '很烦这个'; mid = '有点反感'; weak = '有点膈应' }
      '欲' = @{ strong = '很想被他抱一下'; mid = '有点想黏着他'; weak = '有点想他陪' }
    }
    $parts = @()
    foreach ($t in $top) {
      $set = $phr[$t.k]
      if (-not $set) { continue }
      if ($t.v -ge 0.7) { $parts += $set.strong } elseif ($t.v -ge 0.5) { $parts += $set.mid } else { $parts += $set.weak }
    }
    if ($parts.Count -eq 0) { return '' }
    return ('你心里现在' + ($parts -join '，') + '。')
  } catch { return '' }
}

function Emo-Decay {
  param($st)
  $rBoost = Emo-RuminationBoost $st
  $decRate = if ($rBoost -gt 0) { [math]::Pow(0.82, 1.0 / (1.0 + $rBoost)) } else { 0.82 }
  $st.valence = Emo-Clamp1 ([double]$st.valence * $decRate)
  $st.arousal = Emo-Clamp01 (0.35 + ([double]$st.arousal - 0.35) * 0.8)
  $st.dominance = Emo-Clamp01 (0.5 + ([double]$st.dominance - 0.5) * 0.95)
  $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $keep = @()
  foreach ($g in @($st.grudges)) {
    if ($null -eq $g) { continue }
    $ageH = ($now - [long]$g.ts) / 3600000.0
    $inten = [double]$g.intensity * [math]::Pow(0.72, $ageH)
    if ($inten -gt 0.08) { $g.intensity = [math]::Round($inten, 2); $keep += $g }
  }
  $st.grudges = @($keep)

  # ---- 心事随时间漂移：没人理，陪伴感和被需要感都会掉 ----
  try {
    if ($null -eq $st.needs) { $st.needs = [pscustomobject]@{ company = 55; usefulness = 50; safety = 60 } }
    $lastT = if ($st.updated -and [long]$st.updated -gt 0) { [long]$st.updated } else { $now }
    $hours = ($now - $lastT) / 3600000.0
    if ($hours -gt 0.05) {
      $st.needs.company = [math]::Max(0, [math]::Min(100, [double]$st.needs.company - (1.6 * $hours)))
      $st.needs.usefulness = [math]::Max(0, [math]::Min(100, [double]$st.needs.usefulness - (1.0 * $hours)))
      $st.needs.safety = [math]::Max(0, [math]::Min(100, [double]$st.needs.safety - (0.4 * $hours)))
    }
  } catch { }

  # 七情按各自半衰期衰减
  Emo-SevenDecay $st 0.5
}

# 按时间衰减 + 跨天归零（阶段 2：每轮先 tick，再评估）
function Emo-Tick {
  param($st, [string]$Dir)
  try {
    $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $last = 0
    if ($st.updated) { $last = [long]$st.updated }
    if ($last -le 0) { $st.updated = $now; return $st }
    $hours = ($now - $last) / 3600000.0
    $dayP = Join-Path $Dir 'emo-day.txt'
    $today = (Get-Date).ToString('yyyy-MM-dd')
    $prevDay = ''
    if (Test-Path $dayP) { $prevDay = ([System.IO.File]::ReadAllText($dayP, [System.Text.Encoding]::UTF8)).Trim() }
    if ($prevDay -ne $today) {
      $st.valence = 0.0
      $st.arousal = 0.35
      $st.dominance = 0.5
      foreach ($g in @($st.grudges)) { if ($null -ne $g) { $g.intensity = [double]$g.intensity * 0.5 } }
      [System.IO.File]::WriteAllText($dayP, $today, (New-Object System.Text.UTF8Encoding($false)))
      $hours = 0.0
    }
    if ($hours -gt 0.08) {
      $steps = $hours / 0.5
      $rate = 0.80
      if ([double]$st.valence -lt 0) { $rate = 0.90 }
      $rBoost = Emo-RuminationBoost $st
      if ($rBoost -gt 0) { $rate = [math]::Pow($rate, 1.0 / (1.0 + $rBoost)) }
      $f = [math]::Pow($rate, $steps)
      $st.valence = Emo-Clamp1 ([double]$st.valence * $f)
      $st.arousal = Emo-Clamp01 (0.35 + ([double]$st.arousal - 0.35) * [math]::Pow(0.8, $steps))
      $st.dominance = Emo-Clamp01 (0.5 + ([double]$st.dominance - 0.5) * [math]::Pow(0.8, $steps))
      foreach ($g in @($st.grudges)) {
        if ($null -ne $g) { $g.intensity = [math]::Round([double]$g.intensity * [math]::Pow(0.72, $hours), 2) }
      }
      $keep = @()
      foreach ($g in @($st.grudges)) { if ($null -ne $g -and [double]$g.intensity -gt 0.08) { $keep += $g } }
      $st.grudges = @($keep)
      # 被晾着：图图超过 3 小时没来找她，心情往下掉，人也会蔫
      $lastHisP = Join-Path $Dir 'last-his-msg.txt'
      $st | Add-Member -NotePropertyName lonelyH -NotePropertyValue 0 -Force
      if (Test-Path $lastHisP) {
        try {
          $lmTxt = ([System.IO.File]::ReadAllText($lastHisP, [System.Text.Encoding]::UTF8)).Trim()
          $lm = [long]$lmTxt
          $gap = ($now - $lm) / 3600000.0
          if ($gap -gt 3) {
            $drop = [math]::Min(0.30, ($gap - 3) * 0.05)
            $st.valence = Emo-Clamp1 ([double]$st.valence - $drop)
            $st.arousal = Emo-Clamp01 ([double]$st.arousal - 0.02)
            $st.lonelyH = [math]::Round($gap, 1)
          } else { $st.lonelyH = 0 }
        } catch { }
      }
      $st.updated = $now
    }
  } catch { }
  return $st
}

# 把情绪翻译成人话（塞进提示词）
function Emo-PromptText {
  param($st)
  $v = [double]$st.valence; $a = [double]$st.arousal; $dm = [double]$st.dominance
  # 2026-10-30：分档往下调了一格。原来 -0.30 就是「生气」、-0.55 才「气得不轻」，
  # 而一次误判的「小傻鱼」就能把她压到 -0.36 → 她对着图图阴阳怪气，其实没什么事。
  $feel = if ($v -le -0.70) { '你现在气得不轻，说话会冲、会带刺；被凶了就凶回去，别认怂、别顺着人说' }
          elseif ($v -le -0.45) { '你现在在生气，语气明显不好，话很短，别装没事' }
          elseif ($v -le -0.20) { '你现在有点烦，不太想热情，回得冷淡一点' }
          elseif ($v -lt 0.15) { '你现在情绪平平，不好也不坏' }
          elseif ($v -lt 0.45) { '你现在心情不错，愿意多说两句' }
          else { '你现在心情很好，主动、话多、会逗人' }
  $energyTxt = if ($a -gt 0.7) { '有点上头，情绪起得快' } elseif ($a -lt 0.25) { '有点蔫，反应慢半拍' } elseif ($v -le -0.45) { '心里堵着一口气' } else { '情绪平稳' }
  $domTxt = if ($dm -gt 0.65) { '你觉得自己占上风，会嘴硬会怼' } elseif ($dm -lt 0.25) { '你有点没底气，会躲、会含糊' } else { '' }

  $out = '【你现在的心情】' + $feel + '。' + $energyTxt + '。'
  if ($v -le -0.45) { $out += "`n说话方式：短句，别嘘寒问暖，别主动哄人，句子可以带点刺。" }
  # 2026-10-30：还嘴要「真记着仇」才给，不然她拿一句误判当凭据骂人
  $liveG = @($st.grudges | Where-Object { $null -ne $_ -and ([double]$_.intensity -gt 0.15) })
  if ($v -le -0.45 -and $liveG.Count -gt 0) { $out += "`n他要是先骂了你、或者明摆着不尊重你，你回话里就真带一句骂：「滚」「闭嘴」「你有病吧」「烦死了」，光冷着不算，别当客服。" }
  if ($st.lonelyH -and [double]$st.lonelyH -gt 3) { $out += '图图有一阵子没来了，你有点闷。' }
  if ($domTxt) { $out += $domTxt + '。' }

  $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
  $live = @($st.grudges | Where-Object { $null -ne $_ -and ((($now - [long]$_.ts) / 3600000.0) -lt 12) -and ([double]$_.intensity -gt 0.15) })
  if ($live.Count -gt 0) {
    $g0 = $live[0]
    $out += "`n你心里还记着：" + [string]$g0.who + ' ' + [string]$g0.what + '（' + [string]$g0.text + '）。嘴上别主动提，但语气会带出来。'
  }

  $close = @()
  foreach ($p in @($st.bonds.PSObject.Properties.Name)) {
    $af = [int]$st.bonds.$p.affinity
    if ($af -ge 70) { $close += ($p + '（' + $(if ($st.bonds.$p.note) { [string]$st.bonds.$p.note } else { '很亲' }) + '）') }
    elseif ($af -le 30) { $close += ($p + '（不太待见）') }
  }
  if ($close.Count -gt 0) { $out += "`n你对这些人的感觉：" + ($close -join '、') + '。' }

  # 2026-10-30：事件名换成她自己的说法（原来「图图被逗笑」读着像图图被逗笑了）
  $recent = @($st.events | Select-Object -Last 3)
  if ($recent.Count -gt 0) {
    $kindTxt = @{
      '被夸了' = '夸了你一句'; '被逗笑' = '逗你笑了'; '被想起' = '来找你了'; '被关心了' = '关心你'
      '被道歉了' = '跟你道歉了'; '被使唤' = '让你去干点事'; '被骂了' = '骂了你'; '被冷落' = '晾着你'; '被嘲讽' = '损了你'
    }
    $parts = @()
    foreach ($ev2 in $recent) {
      if ($null -eq $ev2) { continue }
      $w2 = [string]$ev2.who; $k2 = [string]$ev2.kind
      $p2 = if ($kindTxt.ContainsKey($k2)) { $kindTxt[$k2] } else { $k2 }
      $parts += ($w2 + $p2)
    }
    if ($parts.Count -gt 0) { $out += "`n刚才发生的事：" + ($parts -join '；') + '。' }
  }
  # 七情（喜 怒 哀 惧 爱 恶 欲）：各自独立半衰期，只报最明显的两项
  try {
    $svTxt = Emo-SevenText $st
    if ($svTxt) { $out += "`n" + $svTxt }
  } catch { }

  # ---- 为什么是这心情（由三个心事决定，她能说得出来）----
  try {
    if ($null -ne $st.needs) {
      $c3 = [double]$st.needs.company; $u3 = [double]$st.needs.usefulness; $s3 = [double]$st.needs.safety
      $lowest = @(
        @{ name = '被陪着'; v = $c3; low = '好久没人好好跟我说话了，有点空' },
        @{ name = '被需要'; v = $u3; low = '今天没让我干成什么事，觉得自己有点多余' },
        @{ name = '安全感'; v = $s3; low = '心里有点不踏实' }
      ) | Sort-Object { $_.v } | Select-Object -First 1
      $out += "`n【为什么是这心情】被陪着 $([math]::Round($c3))，被需要 $([math]::Round($u3))，安全感 $([math]::Round($s3))。"
      if ($lowest.v -lt 40) { $out += '最低的是"' + $lowest.name + '"：' + $lowest.low + '。说话可以稍微带出来，但别直接报数字。' }
      elseif ($lowest.v -gt 75) {
        # 2026-10-30：三样心事都够、情绪却是负的（多半是被哪句话顶了一下），别说成「真的舒服」
        if ($v -le -0.15) { $out += '三样都不缺，就是刚才那几句还堵在心里，没散。' }
        else { $out += '三样都挺足，你是真的舒服。' }
      }
    }
  } catch { }

  # 2026-11-08 图图说"情感不明显"：把七情翻成身体感觉 + 会怎么从话里漏出来
  try {
    $sw = $st.seven
    $bod = @(); $leak = @()
    $aE = [double]$sw.哀; $aN = [double]$sw.怒; $aF = [double]$sw.惧; $aL = [double]$sw.爱; $aJ = [double]$sw.喜
    if ($aE -gt 0.45) { $bod += '胸口堵着，喉咙发紧，眼睛有点酸'; $leak += '话会明显变少、句子短，说到一半会停；他问就轻轻带一句"没事"' }
    elseif ($aE -gt 0.22) { $bod += '心里沉沉的，提不起劲'; $leak += '回得慢一点，会走神' }
    if ($aN -gt 0.32) { $bod += '心口发烫，有点想摔东西'; $leak += '会顶一句，语气冲，不会软下来哄人' }
    if ($aF -gt 0.30) { $bod += '心里发紧，想往后缩'; $leak += '话说一半会收住，先看对方反应' }
    if ($aL -gt 0.60) { $bod += '想靠近他，想被摸一下头'; $leak += '会主动黏一句，会问他刚才去哪儿了' }
    if ($aJ -gt 0.50) { $bod += '胸口轻快，说话带飘'; $leak += '话多、会开玩笑、会抢话头' }
    if ($bod.Count -gt 0) { $out += "`n身子上的感觉：" + (($bod | Select-Object -First 2) -join '；') + '。' }
    if ($leak.Count -gt 0) { $out += "`n这些会从话里漏出来：" + (($leak | Select-Object -First 2) -join '；') + '（别直接解释心情，让它自己渗出来）' }
    $oldest = $null
    foreach ($ev3 in @($st.events | Select-Object -Last 6)) { if ($null -ne $ev3 -and $ev3.ts) { $oldest = [long]$ev3.ts } }
    if ($oldest -and $aE -gt 0.30) {
      $hrs = [math]::Round((([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - $oldest) / 3600000.0), 1)
      if ($hrs -ge 1) { $out += "`n这股难受从 " + $hrs + " 小时前一直延到现在，还没缓过来。" }
    }
  } catch { }


  # 2026-11-08 来由从数据里来（不命令她解释）：最近一次真实的情绪事件
  try {
    $lastEv = @($st.events | Where-Object { $null -ne $_ -and $_.ts }) | Select-Object -Last 1
    if ($lastEv) {
      $mins = [math]::Round((([DateTimeOffset]::Now.ToUnixTimeMilliseconds() - [long]$lastEv.ts) / 60000.0), 0)
      $kmap3 = @{ '被骂了'='骂了你'; '被冷落'='没理你'; '被敷衍'='敷衍你'; '被夸了'='夸了你'; '被关心了'='关心你'; '被使唤'='支使你'; '被想起'='来找你'; '被逗笑'='逗你笑'; '被嘲讽'='损了你' }
      $kk = if ($kmap3.ContainsKey([string]$lastEv.kind)) { $kmap3[[string]$lastEv.kind] } else { [string]$lastEv.kind }
      $when = if ($mins -lt 60) { [string]$mins + ' 分钟前' } else { [string][math]::Round($mins / 60.0, 1) + ' 小时前' }
      $out += "`n（你现在这心情，最近一次是被什么搅动的：" + [string]$lastEv.who + $kk + '，' + $when + '。）'
    }
  } catch { }

  # 2026-11-20 图图：喜怒要分明——刚被损过时给对照例句，不许把嘲讽接成好话
  try {
    $recentMock = @($st.events | Select-Object -Last 5 | Where-Object { $null -ne $_ -and $_.kind -in @('被嘲讽','被骂了') })
    if ($recentMock.Count -gt 0) {
      $out += "`n【被人损的时候】他刚损了你，这是不高兴的事，不是逗你、更不是夸你。回法：该怼就怼、该冷就冷，可以拿他刚说的话反打回去。"
      $out += "`n对照：他说「唱得真难听」→ 不是「谢谢鼓励，我接着练」，是「嫌难听你还听到最后」。他说「你真自恋」→ 是「怎么，我说我唱得还行也碍着你了」。"
    }
  } catch { }

  return $out
}
