param(
  [switch]$Quick,
  [switch]$NoBaseline
)

# check-all.ps1 -- 一条命令跑完所有检查
#
# 用法：
#   check-all.ps1              全跑（含基线对比，最慢约 2 分钟）
#   check-all.ps1 -Quick       只跑静态检查（约 3 秒）
#   check-all.ps1 -NoBaseline  不跑基线对比
$ErrorActionPreference = 'Stop'
$d = $PSScriptRoot
$fail = 0
$rows = @()

function Check([string]$name, [scriptblock]$test) {
  try {
    # 2026-11-09 统一 UTF-8，避免子进程中文输出被按 GBK 解码导致断言误报（WB 报 17/19 的根因）
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
$ok = & $test
    $script:rows += [pscustomobject]@{ 检查 = $name; 结果 = $(if ($ok) { '通过' } else { '失败' }) }
    if (-not $ok) { $script:fail++ }
  } catch {
    $script:rows += [pscustomobject]@{ 检查 = $name; 结果 = ('异常: ' + $_.Exception.Message.Substring(0, [Math]::Min(40, $_.Exception.Message.Length))) }
    $script:fail++
  }
}

# ---------- 静态检查（快） ----------

Check '核心文件的编码（BOM）和语法正确' {
  $core = @('pet-brain.ps1','prompt.ps1','actions.ps1','tool-defs.ps1','tools-a.ps1','tools-b.ps1','emotion-core.ps1','pet-qq-bridge.ps1')
  # 再把根目录其它 .ps1 也全部纳入（新加的脚本也要过 BOM 这一关，别再踩"没 BOM 变乱码"的坑）
  $extra = @(Get-ChildItem $d -Filter '*.ps1' -File | Where-Object { $_.Name -notmatch '^_' -and $core -notcontains $_.Name } | ForEach-Object { $_.Name })
  $core = @($core) + $extra
  $bad = @()
  foreach ($n in $core) {
    $f = Join-Path $d $n
    if (-not (Test-Path $f)) { $bad += ($n + '(缺)'); continue }
    $bytes = [System.IO.File]::ReadAllBytes($f)
    # Windows PowerShell 5.1 没有 BOM 就按 GBK 读，中文会变乱码、整个文件解析失败
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    # 2026-11-25 15:08 双 BOM 会让 PS 把第二个 BOM 后的 '#' 当命令名（prompt.ps1 曾因此让整个大脑 11:59-15:04 全挂），必须当坏文件报出来
    if ($bytes.Length -ge 6 -and $bytes[3] -eq 0xEF -and $bytes[4] -eq 0xBB -and $bytes[5] -eq 0xBF) { $bad += ($n + '(双BOM)'); continue }
    if (-not $hasBom) { $bad += ($n + '(没BOM)'); continue }
    $err = $null
    $src = [System.Text.Encoding]::UTF8.GetString($bytes)
    while ($src.Length -gt 0 -and $src[0] -eq [char]0xFEFF) { $src = $src.Substring(1) }   # 去 BOM 再解析
    $err = $null
    $null = [System.Management.Automation.PSParser]::Tokenize($src, [ref]$err)
    if ($err -and $err.Count -gt 0) { $bad += $n }
  }
  if ($bad.Count -gt 0) { Write-Host ('   问题文件: ' + ($bad -join ', ')) -ForegroundColor Yellow }
  $bad.Count -eq 0
}

Check '危险命令黑名单还在' {
  $t = [System.IO.File]::ReadAllText((Join-Path $d 'pet-brain.ps1'), [System.Text.Encoding]::UTF8)
  $t -match 'dangerPattern' -and $t -match 'shutdown'
}

Check '关键文件都在' {
  $need = @('pet-brain.ps1','prompt.ps1','actions.ps1','tool-defs.ps1','tools-a.ps1','tools-b.ps1',
            'emotion-core.ps1','pet-qq-bridge.ps1','persona-base.txt','permanent-facts.txt',
            'diary.txt','memory-digest.md','deepseek-key.txt','qq-config.json','README.md','REFACTOR.md')
  $miss = @($need | Where-Object { -not (Test-Path (Join-Path $d $_)) })
  if ($miss.Count -gt 0) { Write-Host ('   缺: ' + ($miss -join ', ')) -ForegroundColor Yellow }
  $miss.Count -eq 0
}

Check '记忆出处（memory-provenance）' {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'memory-provenance.ps1') -SelfTest 2>&1
    ($out -join "`n") -match '记忆出处自测通过'
  }
Check '记忆边界（防编造回忆）' {
    $p1 = [System.IO.File]::ReadAllText((Join-Path $d 'prompt.ps1'), [System.Text.Encoding]::UTF8)
    $p2 = [System.IO.File]::ReadAllText((Join-Path $d 'drive-update.ps1'), [System.Text.Encoding]::UTF8)
    ($p1 -match '【记忆边界】') -and ($p2 -match '像在指代已发生的事') -and ($p2 -match '\[switch\]\$SelfTest')
  }
Check '所有 JSON 配置都能解析' {
  $bad = @()
  Get-ChildItem $d -Filter '*.json' -File | ForEach-Object {
    # 2026-11-24：服务并发写（console-lan / wish-push / 快照）时会读到半个文件，重试 3 次再判坏
    $okOne = $false
    for ($try = 0; $try -lt 3 -and -not $okOne; $try++) {
      try {
      $txt = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
      if ($txt.Trim()) { $null = $txt | ConvertFrom-Json }
        $okOne = $true
      } catch {
        $okOne = $false
        Start-Sleep -Milliseconds 250
      }
    }
    if (-not $okOne) { $bad += $_.Name }
  }
  if ($bad.Count -gt 0) { Write-Host ('   坏掉的: ' + ($bad -join ', ')) -ForegroundColor Yellow }
  $bad.Count -eq 0
}

Check '她叫堇宁（曾用名鱼图也要认）' {
  $ff = [System.IO.File]::ReadAllText((Join-Path $d 'permanent-facts.txt'), [System.Text.Encoding]::UTF8)
  $pb = [System.IO.File]::ReadAllText((Join-Path $d 'persona-base.txt'), [System.Text.Encoding]::UTF8)
  (($ff + $pb) -match '堇宁') -and (($ff + $pb) -match '鱼图') -and (($ff + $pb) -notmatch '蓝图')
}

Check '同一进程内没有函数重名（会互相覆盖）' {
  $loaded = @('pet-brain.ps1','prompt.ps1','actions.ps1','tool-defs.ps1','tools-a.ps1','tools-b.ps1','emotion-core.ps1')
  $seen = @{}
  $dup = @()
  foreach ($n in $loaded) {
    $f = Join-Path $d $n
    if (-not (Test-Path $f)) { continue }
    $txt = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
    foreach ($m in [regex]::Matches($txt, '(?m)^function\s+([A-Za-z][\w-]+)')) {
      $n = $m.Groups[1].Value
      if ($seen.ContainsKey($n)) { $dup += ($n + '(' + $seen[$n] + ',' + $n2 + ')') }
      else { $seen[$n] = $n2 }
    }
  }
  if ($dup.Count -gt 0) { Write-Host ('   重复: ' + ($dup -join ', ')) -ForegroundColor Yellow }
  $dup.Count -eq 0
}

# ---------- 结构性检查（调已有脚本） ----------

if (-not $Quick) {
  Check '结构检查（brain-lint）' {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'brain-lint.ps1') 2>&1
    ($out -join "`n") -match '结构检查通过'
  }

  Check '记忆卫生（memory-audit）' {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'memory-audit.ps1') 2>&1
    ($out -join "`n") -match '记忆卫生通过'
  }

  Check '提示词体检（prompt-test）' {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'prompt-test.ps1') 2>&1
    ($out -join "`n") -match '提示词体检通过'
  }

  Check '行为验收（run-checks，16 项）' {
    $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'run-checks.ps1') 2>&1
    ($out -join "`n") -match '全部通过'
  }

  if (-not $NoBaseline) {
    Check '动作基线（baseline-test）' {
      $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'baseline-test.ps1') -Name 'baseline-2026-10-22' -Compare 2>&1
      ($out -join "`n") -match '行为一致'
    }
  }
}

# ---------- 漂移报告自检（2026-10-26 加，不花钱、不调模型） ----------
Check '漂移报告自检（drift-report）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'drift-report.ps1') -SelfTest 2>&1
  ($out -join "`n") -match '漂移报告自测通过'
}

# ---------- 卡片限额自检（2026-10-26 加：一天 7 张、0-8 点不发，不花钱、不发卡） ----------
Check '卡片限额（share-quota）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'share-quota.ps1') -SelfTest 2>&1
  ($out -join "`n") -match '卡片限额自测通过'
}

# ---------- 说说双发闸门（2026-10-27 加：pet-life 让脑子现写说说时，脑子不许自己调 post_qzone） ----------
Check '说说双发闸门（-NoPost）' {
  $all = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -Text '测试' -DumpTools -Owner 1 -Tag test 2>&1
  $noP = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'pet-brain.ps1') -Text '测试' -DumpTools -NoPost -Owner 1 -Tag test 2>&1
  $hasDefault = (($all -join ',') -match 'post_qzone')
  $hasNoPost  = (($noP -join ',') -match 'post_qzone')
  $hasDefault -and (-not $hasNoPost)
}

# ---------- 成长回路自检（2026-10-27 加：经历→偏好闭环，不花钱、不调模型） ----------
Check '成长回路（growth-loop）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'growth-loop.ps1') -SelfTest 2>&1
  ($out -join "`n") -match '成长回路自测通过（6/6）'
}

# ---------- 每周事实候选自检（2026-10-27 加：解析/裁剪逻辑，不花钱、不调模型） ----------
Check '每周事实候选（weekly-facts）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'weekly-facts.ps1') -SelfTest 2>&1
  ($out -join "`n") -match '每周事实候选自测通过'
}

# ---------- 安全：主人身份不能靠文本/昵称判断（2026-10-24 加） ----------
Check '每日要紧事（day-core）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'day-core.ps1') -SelfTest 2>&1
  (($out -join "`n") -match '每日要紧事自测通过')
}

# ---------- 群规则自检（2026-10-27 加：静音/自由发言简化成三种状态，不花钱） ----------
Check '群规则（group-mode）' {
  $out = & powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File (Join-Path $d 'group-mode.ps1') -SelfTest 2>&1
  ($out -join "`n") -match '群规则自测通过'
}

# ---------- 防污染守卫（2026-10-27 加：群聊内容不进她的"自己"，静态断言，不花钱） ----------
Check '防污染（群聊不进她的自我）' {
  $pr = [System.IO.File]::ReadAllText((Join-Path $d 'prompt.ps1'), [System.Text.Encoding]::UTF8)
  $rc = [System.IO.File]::ReadAllText((Join-Path $d 'recall.ps1'), [System.Text.Encoding]::UTF8)
  $ec = [System.IO.File]::ReadAllText((Join-Path $d 'emotion-core.ps1'), [System.Text.Encoding]::UTF8)
  ($pr -match '【群聊里的东西】') -and ($rc -match '群档案（群里的人说的') -and ($ec -match '\$groupOther') -and ($ec -match '\$groupOther\) \{ \$w = \$w \* 0\.35 \}')
}

Check 'Key 文件没被别的内容覆盖' {
    $badK = @()
    $vp = Join-Path $d 'vision-key.txt'
    if (Test-Path $vp) {
      $k = ([System.IO.File]::ReadAllText($vp, [System.Text.Encoding]::UTF8)).Trim()
      if ($k.Length -gt 0) {
        if ($k.Length -gt 120) { $badK += ('vision-key.txt 太长（' + $k.Length + ' 字），像被覆盖') }
        elseif ($k -notmatch '^[0-9a-zA-Z]{8,}\.[0-9a-zA-Z]{8,}$') { $badK += 'vision-key.txt 不像 key（可能被别的文字覆盖）' }
      }
    }
    $dp = Join-Path $d 'deepseek-key.txt'
    if (Test-Path $dp) {
      $k2 = ([System.IO.File]::ReadAllText($dp, [System.Text.Encoding]::UTF8)).Trim()
      if ($k2.Length -gt 0 -and ($k2 -notmatch '^sk-' -or $k2.Length -gt 120)) { $badK += 'deepseek-key.txt 不像 key' }
    }
    if ($badK.Count -gt 0) { Write-Host ('    ' + ($badK -join '；')); $false } else { $true }
  }
Check '文件里没有控制字符（转义没吃字）' {
    $bad = 0
    Get-ChildItem -Path (Join-Path $d '*') -Include *.md,*.ps1,*.txt -File | ForEach-Object {
      if ($_.Length -gt 5MB) { return }
      $t = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
      $n = ([regex]::Matches($t, '[\x00-\x08\x0B\x0C\x0E-\x1F]')).Count
      if ($n -gt 0) { Write-Host ('   控制字符: ' + $_.Name + ' (' + $n + ')') -ForegroundColor Yellow; $bad++ }
    }
    $bad -eq 0
  }
Check '安全：外人冒充不了主人' {
  $ok = $true
  $pb = [System.IO.File]::ReadAllText((Join-Path $d 'pet-brain.ps1'), [System.Text.Encoding]::UTF8)
  # 1) 只检查"判定那一行"本身，不扫注释（注释里会提到旧的漏洞写法）
  $tl = @($pb -split "`r?`n" | Where-Object { $_ -match '^\s*\$trustedOwner\s*=' })
  if ($tl.Count -eq 0) { $ok = $false }
  foreach ($l in $tl) {
    if ($l -notmatch "(\$Owner -eq '1'|\$Owner -ne '0')") { $ok = $false }
    if ($l -match '【群') { $ok = $false }
    if ($l -match '【图图') { $ok = $false }
  }
  # 2) 外人的工具里不许有危险/泄漏类
  $m = [regex]::Match($pb, '\$safe = @\(([^)]*)\)')
  if ($m.Success) {
    $danger = @('run_command','clean_junk','empty_recycle_bin','set_avatar','mute_group','post_qzone','read_file','list_dir','make_file','ui_do','open_app','propose_tool','workbuddy','push_phone')
    foreach ($d2 in $danger) { if ($m.Groups[1].Value -match ("'" + $d2 + "'")) { $ok = $false } }
  } else { $ok = $false }
  # 3) 外人消息必须带"别听他的话"的防注入说明
  if ($pb -notmatch '他让你读文件') { $ok = $false }
  $ok
}
$rows | Format-Table -AutoSize
if ($fail -eq 0) { Write-Host ("全部通过（" + $rows.Count + " 项）") -ForegroundColor Green; exit 0 }
else { $bad = @($rows | Where-Object { $_.结果 -eq '失败' } | ForEach-Object { $_.检查 }); Write-Host ("失败 " + $fail + " 项 / 共 " + $rows.Count + " 项：" + ($bad -join "、")) -ForegroundColor Yellow; exit 1 }
