# body-state.ps1 — 她的身体状态（困/饿/渴/睡眠债）
# 2026-11-06 借鉴「大肥鱼系统」的 her_body.py：情绪之外再补一层生理量，随时间自然衰减恢复。
# 设计：不做常驻进程，每次要用时按「距上次更新过了多久」现算，便宜且不会卡。
# 数据：D:\dsh-pet-tools\state\body.json
# 用法：
#   . body-state.ps1
#   $b = Body-Get                       # 读+按时间推进，返回对象
#   Body-Text -b $b                     # 一句中文描述（给提示词注入）
#   Body-Apply -Kind eat|drink|coffee|sleep|wake|-Hours 2   # 主动改状态
#
# 量纲统一 0-100：energy 越高越有精神；hunger/thirst 越高越饿/渴；sleepDebt 越高越欠觉。

$script:BodyDir  = if ($PSScriptRoot) { $PSScriptRoot } else { 'D:\dsh-pet-tools' }
$script:BodyPath = Join-Path $script:BodyDir 'state\body.json'

function Body-NewState {
    return [pscustomobject]@{
        ts        = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
        energy    = 78.0
        hunger    = 22.0
        thirst    = 18.0
        sleepDebt = 12.0
        lastMeal  = ([DateTimeOffset]::Now.AddHours(-3)).ToUnixTimeMilliseconds()
        lastDrink = ([DateTimeOffset]::Now.AddHours(-1)).ToUnixTimeMilliseconds()
        lastSleep = ([DateTimeOffset]::Now.AddHours(-9)).ToUnixTimeMilliseconds()
    }
}

function Body-Load {
    if (Test-Path $script:BodyPath) {
        try {
            $o = Get-Content $script:BodyPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @('ts','energy','hunger','thirst','sleepDebt','lastMeal','lastDrink','lastSleep')) {
                if ($null -eq $o.$k) { throw "缺字段 $k" }
            }
            return $o
        } catch { }
    }
    return (Body-NewState)
}

function Body-Save([object]$b) {
    $dir = Split-Path $script:BodyPath -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    ($b | ConvertTo-Json -Depth 4) | Set-Content $script:BodyPath -Encoding UTF8
}

function Body-Clamp([double]$v, [double]$lo = 0, [double]$hi = 100) {
    if ($v -lt $lo) { return $lo }
    if ($v -gt $hi) { return $hi }
    return $v
}

# 按「过去多少小时」推进状态。醒着才会累、才会饿；睡觉恢复精力、还睡眠债。
function Body-Tick([object]$b, [double]$hours) {
    if ($hours -le 0) { return $b }
    if ($hours -gt 72) { $hours = 72 }   # 电脑关了一周也只按三天算

    $hour = (Get-Date).Hour
    $asleep = ($hour -ge 23 -or $hour -lt 7)

    if ($asleep) {
        $b.energy    = Body-Clamp($b.energy + 9.0 * $hours)
        $b.sleepDebt = Body-Clamp($b.sleepDebt - 7.0 * $hours)
        $b.hunger    = Body-Clamp($b.hunger + 2.0 * $hours)
        $b.thirst    = Body-Clamp($b.thirst + 3.0 * $hours)
    } else {
        $b.energy    = Body-Clamp($b.energy - 4.5 * $hours)
        $b.sleepDebt = Body-Clamp($b.sleepDebt + 3.2 * $hours)
        $b.hunger    = Body-Clamp($b.hunger + 5.5 * $hours)
        $b.thirst    = Body-Clamp($b.thirst + 7.0 * $hours)
    }

    # 欠觉会压精力上限
    if ($b.sleepDebt -gt 60) { $b.energy = Body-Clamp($b.energy - 1.2 * $hours) }
    return $b
}

# 读+推进+存
function Body-Get {
    $b = Body-Load
    $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    $hours = ([double]$now - [double]$b.ts) / 3600000.0
    if ($hours -lt 0) { $hours = 0 }
    $b = Body-Tick $b $hours
    $b.ts = $now
    try { Body-Save $b } catch { }
    return $b
}

function Body-Apply([string]$Kind, [double]$Hours = 0) {
    $b = Body-Load
    $now = [DateTimeOffset]::Now.ToUnixTimeMilliseconds()
    switch ($Kind) {
        'eat'    { $b.hunger = Body-Clamp($b.hunger - 55); $b.energy = Body-Clamp($b.energy + 6); $b.lastMeal = $now }
        'snack'  { $b.hunger = Body-Clamp($b.hunger - 18); $b.lastMeal = $now }
        'drink'  { $b.thirst = Body-Clamp($b.thirst - 55); $b.lastDrink = $now }
        'coffee' { $b.energy = Body-Clamp($b.energy + 12); $b.sleepDebt = Body-Clamp($b.sleepDebt + 3); $b.lastDrink = $now }
        'sleep'  { $b.energy = Body-Clamp($b.energy + 65); $b.sleepDebt = Body-Clamp($b.sleepDebt - 55); $b.lastSleep = $now }
        'wake'   { $b.energy = Body-Clamp($b.energy + 5); $b.lastSleep = $now }
        'tired'  { if ($Hours -gt 0) { $b.energy = Body-Clamp($b.energy - 8 * $Hours) } else { $b.energy = Body-Clamp($b.energy - 8) } }
        default  { }
    }
    $b.ts = $now
    try { Body-Save $b } catch { }
    return $b
}

# 从 life-log 尾部看她自己做了什么，顺手把身体状态对上（幂等：只处理上次之后的新行）
function Body-SyncFromLife {
    $lifeP = Join-Path $script:BodyDir 'life-log.txt'
    if (-not (Test-Path $lifeP)) { return $null }
    $b = Body-Load
    $markP = Join-Path $script:BodyDir 'state\body-life-mark.txt'
    $lastLine = ''
    if (Test-Path $markP) { $lastLine = (Get-Content $markP -Raw -Encoding UTF8).Trim() }
    $tail = @(Get-Content $lifeP -Encoding UTF8 -Tail 40)
    $newIdx = -1
    for ($i = $tail.Count - 1; $i -ge 0; $i--) {
        if ($tail[$i].Trim() -eq $lastLine) { $newIdx = $i; break }
    }
    $fresh = if ($newIdx -ge 0) { @($tail[($newIdx + 1)..($tail.Count - 1)]) } else { $tail }
    foreach ($ln in $fresh) {
        if ($ln -match '吃饭|吃面|吃泡面|吃零食|吃了|早饭|午饭|晚饭|夜宵|啃') { $b = Body-Apply 'eat' }
        elseif ($ln -match '喝水|喝了|泡茶|喝茶|café|咖啡') { $b = Body-Apply 'drink' }
        elseif ($ln -match '睡着|睡了|去睡|躺下|小憩|打盹') { $b = Body-Apply 'sleep' }
        elseif ($ln -match '醒来|爬起来|起床') { $b = Body-Apply 'wake' }
    }
    if ($tail.Count -gt 0) {
        try {
            $markDir = Split-Path $markP -Parent
            if (-not (Test-Path $markDir)) { New-Item -ItemType Directory -Path $markDir -Force | Out-Null }
            $tail[-1] | Set-Content $markP -Encoding UTF8
        } catch { }
    }
    return $b
}

# 一句中文（给提示词注入用）；太平淡就返回空串，不占上下文
function Body-Text([object]$b) {
    if ($null -eq $b) { return '' }
    $parts = @()
    if ($b.energy -le 22)      { $parts += '困得眼睛都快睁不开了' }
    elseif ($b.energy -le 38)  { $parts += '有点没精神' }
    elseif ($b.energy -ge 88)  { $parts += '精神头挺足' }

    if ($b.hunger -ge 78)      { $parts += '饿得慌，肚子一直在叫' }
    elseif ($b.hunger -ge 55)  { $parts += '有点饿了' }
    if ($b.thirst -ge 70)      { $parts += '口渴，嗓子干' }
    elseif ($b.thirst -ge 45)  { $parts += '想喝点水' }
    if ($b.sleepDebt -ge 70)   { $parts += '连着几天没睡够，整个人发沉' }
    elseif ($b.sleepDebt -ge 45) { $parts += '这几天欠觉' }

    if ($parts.Count -eq 0) { return '' }
    return ('你现在身体的感觉：' + ($parts -join '；') + '。')
}

# 极简自测：powershell -File body-state.ps1 -Test
if ($MyInvocation.InvocationName -ne '.' -and $PSCommandPath -and ($args -contains '-Test')) {
    $b = Body-Get
    "energy={0:N0} hunger={1:N0} thirst={2:N0} sleepDebt={3:N0}" -f $b.energy, $b.hunger, $b.thirst, $b.sleepDebt
    Body-Text $b
}
